# PROD: configured and tested offline, not deployed.
environment       = "prod"
location          = "westeurope"
allowed_locations = ["westeurope", "northeurope"] # primary + paired region (geo-restore target)
address_space     = "10.20.0.0/16"

app_service_sku    = "P0v3"
app_worker_count   = 2
app_zone_redundant = true

pg_sku                   = "GP_Standard_D2ds_v5"
pg_backup_retention_days = 35
pg_geo_redundant_backup  = true # creation-time only
pg_high_availability     = true

log_retention_days = 365
log_daily_cap_gb   = -1 # never drop audit logs in prod

monthly_budget_eur  = 600
enable_delete_locks = true

# Passed by the pipeline (GitHub Environment variables), never committed:
# pg_admin_group_object_id, pg_admin_group_name, log_reader_group_object_ids
# alert_email              = "oncall@example.com"
