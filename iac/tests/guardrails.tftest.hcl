# Negative tests: configurations Terraform must refuse. Mock provider, plan only.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000000"
      tenant_id       = "00000000-0000-0000-0000-000000000000"
    }
  }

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

# Valid prod baseline with dummy group IDs; each run below breaks one thing.
variables {
  pg_admin_group_object_id    = "11111111-1111-1111-1111-111111111111"
  pg_admin_group_name         = "NovaBank-DB-Admins"
  log_reader_group_object_ids = ["22222222-2222-2222-2222-222222222222"]
  environment                 = "prod"
  location                    = "westeurope"
  allowed_locations           = ["westeurope", "northeurope"]
  app_service_sku             = "P0v3"
  app_worker_count            = 2
  app_zone_redundant          = true
  pg_sku                      = "GP_Standard_D2ds_v5"
  pg_high_availability        = true
  pg_geo_redundant_backup     = true
  log_retention_days          = 365
}

run "prod_baseline_is_valid" {
  command = plan
}

run "sandbox_override_is_valid" {
  command = plan
  variables {
    environment             = "dev"
    location                = "swedencentral"
    allowed_locations       = ["swedencentral", "northeurope"]
    app_service_sku         = "B1"
    app_worker_count        = 1
    app_zone_redundant      = false
    pg_sku                  = "B_Standard_B1ms"
    pg_high_availability    = false
    pg_geo_redundant_backup = false
    log_retention_days      = 30
  }
}

run "prod_without_app_zone_redundancy" {
  command = plan
  variables {
    app_zone_redundant = false
  }
  expect_failures = [var.app_zone_redundant]
}

run "zone_redundancy_on_basic_sku" {
  command = plan
  variables {
    environment      = "dev"
    app_service_sku  = "B1"
    app_worker_count = 2
  }
  expect_failures = [var.app_zone_redundant]
}

run "zone_redundancy_with_one_instance" {
  command = plan
  variables {
    app_worker_count = 1
  }
  expect_failures = [var.app_zone_redundant]
}

run "location_outside_allowlist" {
  command = plan
  variables {
    location = "francecentral"
  }
  expect_failures = [var.location]
}

run "global_is_not_a_region" {
  command = plan
  variables {
    allowed_locations = ["westeurope", "northeurope", "global"]
  }
  expect_failures = [var.allowed_locations]
}

run "non_eu_region_in_allowlist" {
  command = plan
  variables {
    allowed_locations = ["westeurope", "northeurope", "eastus"]
  }
  expect_failures = [var.allowed_locations]
}

run "ha_on_burstable_database" {
  command = plan
  variables {
    pg_sku = "B_Standard_B1ms"
  }
  expect_failures = [var.pg_high_availability]
}

run "prod_without_geo_backup" {
  command = plan
  variables {
    pg_geo_redundant_backup = false
  }
  expect_failures = [var.pg_geo_redundant_backup]
}

run "geo_backup_pair_not_allowed" {
  # Sweden Central's pair is Sweden South, which is not in this allowlist.
  command = plan
  variables {
    location          = "swedencentral"
    allowed_locations = ["swedencentral", "northeurope"]
  }
  expect_failures = [azurerm_postgresql_flexible_server.main]
}

run "region_without_zones" {
  command = plan
  override_data {
    target = data.azurerm_location.main
    values = {
      zone_mappings = []
    }
  }
  expect_failures = [azurerm_service_plan.main, azurerm_postgresql_flexible_server.main]
}

run "prod_without_db_admin_group_warns_and_has_no_admin" {
  # In a real plan this check is a warning, so prod planning still works without the group.
  command = plan
  variables {
    pg_admin_group_object_id = ""
    pg_admin_group_name      = ""
  }
  expect_failures = [check.prod_database_admin_group]

  assert {
    condition     = length(azurerm_postgresql_flexible_server_active_directory_administrator.admin) == 0
    error_message = "Without an admin group, prod must get no database admin at all."
  }
}

run "prod_with_db_admin_group" {
  command = plan

  assert {
    condition     = azurerm_postgresql_flexible_server_active_directory_administrator.admin[0].principal_type == "Group" && azurerm_postgresql_flexible_server_active_directory_administrator.admin[0].principal_name == "NovaBank-DB-Admins"
    error_message = "The admin group must become the PostgreSQL admin."
  }
  assert {
    condition     = azurerm_linux_web_app.api.app_settings["DB_MIGRATE_ON_START"] == "false"
    error_message = "With an admin group the app must not create tables."
  }
}

run "dev_demo_shortcut_app_identity_is_admin" {
  command = plan
  variables {
    pg_admin_group_object_id = ""
    pg_admin_group_name      = ""
    environment              = "dev"
    app_service_sku          = "B1"
    app_worker_count         = 1
    app_zone_redundant       = false
    pg_sku                   = "B_Standard_B1ms"
    pg_high_availability     = false
    pg_geo_redundant_backup  = false
    log_retention_days       = 30
  }

  assert {
    condition     = azurerm_postgresql_flexible_server_active_directory_administrator.admin[0].principal_type == "ServicePrincipal" && azurerm_linux_web_app.api.app_settings["DB_MIGRATE_ON_START"] == "true"
    error_message = "Dev without a group keeps the documented demo shortcut."
  }
}

run "db_admin_group_needs_both_values" {
  command = plan
  variables {
    pg_admin_group_name = ""
  }
  expect_failures = [var.pg_admin_group_name]
}

run "db_admin_group_id_must_be_a_guid" {
  command = plan
  variables {
    pg_admin_group_object_id = "not-a-guid"
    pg_admin_group_name      = "NovaBank-DB-Admins"
  }
  expect_failures = [var.pg_admin_group_object_id]
}

# --- Observability and audit ---

run "prod_without_log_reader_group_warns" {
  command = plan
  variables {
    log_reader_group_object_ids = []
  }
  expect_failures = [check.prod_log_reader_groups]
}

run "log_reader_id_must_be_a_guid" {
  command = plan
  variables {
    log_reader_group_object_ids = ["NovaBank-Log-Readers"]
  }
  expect_failures = [var.log_reader_group_object_ids]
}

run "prod_retention_below_a_year" {
  command = plan
  variables {
    log_retention_days = 180
  }
  expect_failures = [var.log_retention_days]
}

run "retention_above_supported_maximum" {
  command = plan
  variables {
    log_retention_days = 1000
  }
  expect_failures = [var.log_retention_days]
}

# --- Naming ---

run "workload_name_must_be_valid" {
  command = plan
  variables {
    workload = "Nova_Bank"
  }
  expect_failures = [var.workload]
}

# --- Prod log access: reader role for the supplied group (the scope is unknown at plan time; it is
# checked against the configuration in scripts/tests and against the real plan by prod_apply_guard.py) ---

run "prod_log_reader_assignment_role" {
  command = plan

  assert {
    condition     = azurerm_role_assignment.log_readers["22222222-2222-2222-2222-222222222222"].role_definition_name == "Log Analytics Reader"
    error_message = "Log readers must get Log Analytics Reader, not Owner or Contributor."
  }
  assert {
    condition     = azurerm_role_assignment.log_readers["22222222-2222-2222-2222-222222222222"].principal_type == "Group"
    error_message = "Log access goes to Entra groups."
  }
}
