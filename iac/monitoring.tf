############################################
# Central logging
############################################

resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  daily_quota_gb      = var.log_daily_cap_gb

  local_authentication_enabled = false

  # Otherwise Reader on the app or database also grants read access to its logs here.
  allow_resource_only_permissions = false

  tags = local.tags
}

# Workload tables are pinned to the audit retention so drift on a single table shows up in the
# plan. AzureDiagnostics is absent on purpose: it does not exist until data arrives there.
locals {
  long_retention_tables = toset([
    "AppRequests", "AppDependencies", "AppExceptions", "AppTraces", "AppMetrics", "AppEvents",
    "AppServiceHTTPLogs", "AppServiceConsoleLogs", "AppServiceAppLogs", "AppServicePlatformLogs",
    "AppServiceAuditLogs", "AppServiceIPSecAuditLogs",
    "PGSQLServerLogs", "PGSQLPgStatActivitySessions",
    "AzureActivity", "LAQueryLogs",
  ])
}

resource "azurerm_log_analytics_workspace_table" "audit" {
  for_each = var.log_retention_days > 90 ? local.long_retention_tables : toset([])

  workspace_id            = azurerm_log_analytics_workspace.main.id
  name                    = each.key
  retention_in_days       = var.log_retention_days
  total_retention_in_days = var.log_retention_days
}

resource "azurerm_application_insights" "main" {
  name                = "appi-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
  retention_in_days   = var.log_retention_days
  tags                = local.tags
}

# Inherited Owner/Contributor/Reader also grant read access; see docs/assumptions.md.
resource "azurerm_role_assignment" "log_readers" {
  for_each = toset(var.log_reader_group_object_ids)

  scope                = azurerm_log_analytics_workspace.main.id
  role_definition_name = "Log Analytics Reader"
  principal_id         = each.key
  principal_type       = "Group"
}

check "prod_log_reader_groups" {
  assert {
    condition     = var.environment != "prod" || length(var.log_reader_group_object_ids) > 0
    error_message = "prod has no log reader group: set log_reader_group_object_ids (GitHub Environment variable LOG_READER_GROUP_OBJECT_IDS). A plan still works; scripts/prod_apply_guard.py refuses a prod apply until it is set."
  }
}

resource "azurerm_management_lock" "workspace" {
  count = var.enable_delete_locks ? 1 : 0

  name       = "lock-cannot-delete"
  scope      = azurerm_log_analytics_workspace.main.id
  lock_level = "CanNotDelete"
  notes      = "Audit logs must be retained for at least 12 months."
}

############################################
# Diagnostic settings -> workspace
############################################

resource "azurerm_monitor_diagnostic_setting" "web_app" {
  name                       = "diag-to-log"
  target_resource_id         = azurerm_linux_web_app.api.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log {
    category_group = "allLogs"
  }

  enabled_metric {
    category = "AllMetrics"
  }
}

resource "azurerm_monitor_diagnostic_setting" "postgres" {
  name                       = "diag-to-log"
  target_resource_id         = azurerm_postgresql_flexible_server.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category_group = "allLogs"
  }

  enabled_metric {
    category = "AllMetrics"
  }
}

resource "azurerm_monitor_diagnostic_setting" "workspace" {
  name                       = "diag-audit"
  target_resource_id         = azurerm_log_analytics_workspace.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log {
    category_group = "audit"
  }
}

resource "azurerm_monitor_diagnostic_setting" "activity_log" {
  count = var.enable_subscription_activity_log ? 1 : 0

  name                       = "diag-${local.name}-activity"
  target_resource_id         = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  dynamic "enabled_log" {
    for_each = ["Administrative", "Security", "Policy", "Alert", "ServiceHealth", "ResourceHealth", "Recommendation", "Autoscale"]
    content {
      category = enabled_log.value
    }
  }
}

############################################
# Audit-tampering alerts (Activity Log)
############################################

# Evaluated on the Activity Log itself, so they still fire if the diagnostic setting is removed.
locals {
  audit_change_operations = {
    diagnostic-setting-deleted = "Microsoft.Insights/diagnosticSettings/delete"
    lock-deleted               = "Microsoft.Authorization/locks/delete"
    workspace-changed          = "Microsoft.OperationalInsights/workspaces/write"
    table-retention-changed    = "Microsoft.OperationalInsights/workspaces/tables/write"
  }
}

resource "azurerm_monitor_activity_log_alert" "audit_change" {
  for_each = local.audit_change_operations

  name                = "alert-${local.name}-${each.key}"
  resource_group_name = azurerm_resource_group.main.name
  location            = "global"
  scopes              = [var.enable_subscription_activity_log ? "/subscriptions/${data.azurerm_client_config.current.subscription_id}" : azurerm_resource_group.main.id]
  description         = "Audit trail changed: ${each.value}"
  tags                = local.tags

  criteria {
    category       = "Administrative"
    operation_name = each.value
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }

  # The policy must allow 'global' for this type first.
  depends_on = [azurerm_resource_group_policy_assignment.allowed_global_types]
}

############################################
# Alerts (minimal, actionable)
############################################

resource "azurerm_monitor_action_group" "main" {
  name                = "ag-${local.name}"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = substr("nb${var.environment}", 0, 12)
  tags                = local.tags

  dynamic "email_receiver" {
    for_each = var.alert_email == "" ? [] : [var.alert_email]
    content {
      name                    = "on-call"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }
}

resource "azurerm_monitor_metric_alert" "api_5xx" {
  name                = "alert-${local.name}-api-5xx"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_linux_web_app.api.id]
  description         = "API returns server errors."
  severity            = 2
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

  criteria {
    metric_namespace = "Microsoft.Web/sites"
    metric_name      = "Http5xx"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 5
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }
}

resource "azurerm_monitor_metric_alert" "db_cpu" {
  name                = "alert-${local.name}-db-cpu"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_postgresql_flexible_server.main.id]
  description         = "Database CPU is high - consider scaling up."
  severity            = 3
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = local.tags

  criteria {
    metric_namespace = "Microsoft.DBforPostgreSQL/flexibleServers"
    metric_name      = "cpu_percent"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 80
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }
}
