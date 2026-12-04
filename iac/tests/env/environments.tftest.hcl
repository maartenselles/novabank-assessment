# Checks the real environment files with a mock provider. Commands: .github/workflows/infra.yml.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000000"
      tenant_id       = "00000000-0000-0000-0000-000000000000"
    }
  }

  # West Europe and North Europe both have 3 availability zones.
  mock_data "azurerm_location" {
    defaults = {
      zone_mappings = [
        { logical_zone = "1", physical_zone = "zone-1" },
        { logical_zone = "2", physical_zone = "zone-2" },
        { logical_zone = "3", physical_zone = "zone-3" },
      ]
    }
  }
}

run "environment_plan" {
  command = plan

  # Region allowlist: Terraform and Azure Policy use the same list, without a blanket 'global'.
  assert {
    condition     = tolist(jsondecode(azurerm_resource_group_policy_assignment.allowed_locations.parameters).listOfAllowedLocations.value) == var.allowed_locations
    error_message = "Azure Policy must receive exactly var.allowed_locations."
  }
  assert {
    condition     = !contains(jsondecode(azurerm_resource_group_policy_assignment.allowed_locations.parameters).listOfAllowedLocations.value, "global")
    error_message = "'global' must not be in the allowed-locations list."
  }
  assert {
    condition     = contains(var.allowed_locations, azurerm_resource_group.main.location)
    error_message = "The resource group must be in an allowed region."
  }

  # App Service: zone redundancy is explicit.
  assert {
    condition     = azurerm_service_plan.main.zone_balancing_enabled == (var.environment == "prod")
    error_message = "Zone balancing must be on in prod and off in dev."
  }
  assert {
    condition     = var.environment != "prod" || azurerm_service_plan.main.worker_count >= 2
    error_message = "Prod needs at least 2 instances."
  }

  # PostgreSQL resilience.
  assert {
    condition     = length(azurerm_postgresql_flexible_server.main.high_availability) == (var.environment == "prod" ? 1 : 0)
    error_message = "HA must be on in prod only."
  }
  assert {
    condition     = alltrue([for h in azurerm_postgresql_flexible_server.main.high_availability : h.mode == "ZoneRedundant"])
    error_message = "Prod HA must be zone-redundant."
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.main.geo_redundant_backup_enabled == (var.environment == "prod")
    error_message = "Geo-redundant backup must be on in prod and off in dev."
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.main.backup_retention_days == (var.environment == "prod" ? 35 : 7)
    error_message = "Backup retention must be 35 days in prod and 7 in dev."
  }
  assert {
    condition     = azurerm_postgresql_flexible_server.main.public_network_access_enabled == false
    error_message = "The database must never have public access."
  }
}

run "security_boundaries" {
  command = plan

  # Ingress: HTTPS only, TLS 1.2 minimum on the app and deployment endpoints.
  assert {
    condition     = azurerm_linux_web_app.api.https_only && azurerm_linux_web_app.api.site_config[0].minimum_tls_version == "1.2" && azurerm_linux_web_app.api.site_config[0].scm_minimum_tls_version == "1.2"
    error_message = "The API must be HTTPS-only with TLS 1.2 minimum."
  }

  # The app identity is never the prod database admin.
  assert {
    condition = var.environment != "prod" || alltrue([
      for a in azurerm_postgresql_flexible_server_active_directory_administrator.admin : a.principal_type == "Group"
    ])
    error_message = "In prod the PostgreSQL admin may only be an Entra group."
  }
  assert {
    condition     = var.environment != "prod" || azurerm_linux_web_app.api.app_settings["DB_MIGRATE_ON_START"] == "false"
    error_message = "In prod the app must not create tables itself."
  }
}

run "observability_and_audit" {
  command = plan

  # Retention: workspace default, and every pinned table, meets the environment's target.
  assert {
    condition     = azurerm_log_analytics_workspace.main.retention_in_days == (var.environment == "prod" ? 365 : 30)
    error_message = "Workspace retention must be 365 days in prod and 30 in dev."
  }
  assert {
    condition = var.environment != "prod" || alltrue([
      for t in ["AppRequests", "AppExceptions", "AppServiceHTTPLogs", "AppServiceAuditLogs", "PGSQLServerLogs", "AzureActivity", "LAQueryLogs"] :
      try(azurerm_log_analytics_workspace_table.audit[t].retention_in_days == 365 && azurerm_log_analytics_workspace_table.audit[t].total_retention_in_days == 365, false)
    ])
    error_message = "Prod audit tables must keep 365 days of interactive and total retention."
  }

  # Access: workspace permissions only, no shared keys, readers are groups with a read-only role.
  assert {
    condition     = azurerm_log_analytics_workspace.main.allow_resource_only_permissions == false && azurerm_log_analytics_workspace.main.local_authentication_enabled == false
    error_message = "The workspace must require workspace permissions and Entra ID auth."
  }
  assert {
    condition     = alltrue([for r in azurerm_role_assignment.log_readers : r.role_definition_name == "Log Analytics Reader" && r.principal_type == "Group"])
    error_message = "Log access must be Log Analytics Reader for Entra groups only."
  }
  assert {
    condition     = var.environment != "prod" || length(azurerm_role_assignment.log_readers) > 0
    error_message = "Prod needs at least one log reader group."
  }

  # Sources: all diagnostic categories of the app and database, query audit, full Activity Log.
  assert {
    condition = (
      one(azurerm_monitor_diagnostic_setting.web_app.enabled_log).category_group == "allLogs" &&
      one(azurerm_monitor_diagnostic_setting.postgres.enabled_log).category_group == "allLogs" &&
      one(azurerm_monitor_diagnostic_setting.workspace.enabled_log).category_group == "audit"
    )
    error_message = "App Service and PostgreSQL send allLogs; the workspace audits its own queries."
  }
  assert {
    condition     = length(azurerm_monitor_diagnostic_setting.activity_log) == 0 || length(one(azurerm_monitor_diagnostic_setting.activity_log).enabled_log) == 8
    error_message = "All eight Activity Log categories must be exported."
  }
  assert {
    condition     = length(azurerm_monitor_activity_log_alert.audit_change) == 4
    error_message = "Changes to the audit trail must raise an alert."
  }

  # Deletion protection in prod (not immutability: see docs/assumptions.md).
  assert {
    condition     = length(azurerm_management_lock.workspace) == (var.environment == "prod" ? 1 : 0)
    error_message = "The prod workspace must have a CanNotDelete lock."
  }
}
