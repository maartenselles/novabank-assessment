# Recovery options and their limits: docs/architecture-summary.md, section 3.

resource "azurerm_postgresql_flexible_server" "main" {
  name                = "psql-${local.name}-${local.suffix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  version             = var.pg_version
  sku_name            = var.pg_sku
  storage_mb          = var.pg_storage_mb
  auto_grow_enabled   = true
  zone                = "1"

  backup_retention_days        = var.pg_backup_retention_days
  geo_redundant_backup_enabled = var.pg_geo_redundant_backup

  delegated_subnet_id           = azurerm_subnet.db.id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = false

  authentication {
    active_directory_auth_enabled = true
    password_auth_enabled         = false
    tenant_id                     = data.azurerm_client_config.current.tenant_id
  }

  dynamic "high_availability" {
    for_each = var.pg_high_availability ? [1] : []
    content {
      mode                      = "ZoneRedundant"
      standby_availability_zone = "2"
    }
  }

  maintenance_window {
    day_of_week  = 0 # Sunday
    start_hour   = 2
    start_minute = 0
  }

  tags = local.tags

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres]

  lifecycle {
    # Azure may swap zones after an HA failover; don't fight it.
    ignore_changes = [zone, high_availability[0].standby_availability_zone]

    precondition {
      condition     = !var.pg_high_availability || length(data.azurerm_location.main.zone_mappings) >= 2
      error_message = "pg_high_availability (zone-redundant) needs a region with availability zones; ${var.location} has none."
    }

    precondition {
      condition     = !var.pg_geo_redundant_backup || (local.paired_region != null && contains(var.allowed_locations, coalesce(local.paired_region, "-")))
      error_message = "Geo-redundant backup goes to the Azure paired region of ${var.location}. Add that region to allowed_locations so a geo-restore there is allowed by policy."
    }
  }
}

resource "azurerm_postgresql_flexible_server_database" "portal" {
  name      = "portal"
  server_id = azurerm_postgresql_flexible_server.main.id
  charset   = "UTF8"
  collation = "en_US.utf8"
}

# Entra admin: the group if set (target); else the app identity in dev only; else none (prod fails closed).
locals {
  pg_admin_is_group = var.pg_admin_group_object_id != ""
  app_is_db_admin   = !local.pg_admin_is_group && var.environment != "prod"
}

resource "azurerm_postgresql_flexible_server_active_directory_administrator" "admin" {
  count = local.pg_admin_is_group || local.app_is_db_admin ? 1 : 0

  server_name         = azurerm_postgresql_flexible_server.main.name
  resource_group_name = azurerm_resource_group.main.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = local.pg_admin_is_group ? var.pg_admin_group_object_id : azurerm_linux_web_app.api.identity[0].principal_id
  principal_name      = local.pg_admin_is_group ? var.pg_admin_group_name : azurerm_linux_web_app.api.name
  principal_type      = local.pg_admin_is_group ? "Group" : "ServicePrincipal"
}

moved {
  from = azurerm_postgresql_flexible_server_active_directory_administrator.api
  to   = azurerm_postgresql_flexible_server_active_directory_administrator.admin[0]
}

check "prod_database_admin_group" {
  assert {
    condition     = var.environment != "prod" || local.pg_admin_is_group
    error_message = "prod has no PostgreSQL Entra admin: set pg_admin_group_object_id and pg_admin_group_name (an Entra group), then run scripts/db/app-role.sql. Until then the API cannot reach the database."
  }
}

resource "azurerm_postgresql_flexible_server_configuration" "audit" {
  for_each = {
    log_connections    = "on"
    log_disconnections = "on"
    log_checkpoints    = "on"
  }

  name      = each.key
  server_id = azurerm_postgresql_flexible_server.main.id
  value     = each.value
}

resource "azurerm_management_lock" "postgres" {
  count = var.enable_delete_locks ? 1 : 0

  name       = "lock-cannot-delete"
  scope      = azurerm_postgresql_flexible_server.main.id
  lock_level = "CanNotDelete"
  notes      = "Production customer data."
}
