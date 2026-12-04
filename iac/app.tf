# Zone redundancy is explicit: two instances without zone balancing can share a zone.
# After the first prod deploy, check: az appservice plan show ... --query properties.maximumNumberOfZones (> 1)

resource "azurerm_service_plan" "main" {
  name                = "asp-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  os_type             = "Linux"
  sku_name            = var.app_service_sku
  worker_count        = var.app_worker_count

  zone_balancing_enabled = var.app_zone_redundant

  tags = local.tags

  lifecycle {
    precondition {
      condition     = !var.app_zone_redundant || length(data.azurerm_location.main.zone_mappings) >= 2
      error_message = "app_zone_redundant is true, but region ${var.location} has no availability zones for this subscription."
    }
  }
}

resource "azurerm_linux_web_app" "api" {
  name                = "app-${local.name}-${local.suffix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  service_plan_id     = azurerm_service_plan.main.id

  # Public PoC endpoint; target is Front Door + WAF with this endpoint private (docs/roadmap.md).
  https_only                    = true
  public_network_access_enabled = true
  client_certificate_enabled    = false
  virtual_network_subnet_id     = azurerm_subnet.app.id

  ftp_publish_basic_authentication_enabled       = false
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type = "SystemAssigned"
  }

  site_config {
    always_on                         = true
    minimum_tls_version               = "1.2"
    scm_minimum_tls_version           = "1.2" # deployment (Kudu) endpoint too
    ftps_state                        = "Disabled"
    http2_enabled                     = true
    health_check_path                 = "/health"
    health_check_eviction_time_in_min = 5
    vnet_route_all_enabled            = true
    # No custom start command: one crash-looped while the build was still running.

    application_stack {
      python_version = "3.12"
    }
  }

  app_settings = {
    APP_ENV                               = var.environment
    APPLICATIONINSIGHTS_CONNECTION_STRING = azurerm_application_insights.main.connection_string
    OTEL_SERVICE_NAME                     = "novabank-portal-api"
    SCM_DO_BUILD_DURING_DEPLOYMENT        = "true"

    PGHOST     = azurerm_postgresql_flexible_server.main.fqdn
    PGDATABASE = azurerm_postgresql_flexible_server_database.portal.name
    PGUSER     = "app-${local.name}-${local.suffix}" # = database role name of the managed identity
    PGPORT     = "5432"
    PGSSLMODE  = "require"

    DB_MIGRATE_ON_START = local.app_is_db_admin ? "true" : "false"
  }

  tags = local.tags

  lifecycle {
    # Set by Azure to link Application Insights.
    ignore_changes = [tags["hidden-link: /app-insights-resource-id"]]
  }
}
