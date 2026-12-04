# DEV: cheapest viable footprint, same code as prod.
environment       = "dev"
location          = "westeurope"
allowed_locations = ["westeurope", "northeurope"]

app_service_sku    = "B1"
app_worker_count   = 1
app_zone_redundant = false # B1 has no zone support; one instance is enough for dev

pg_sku                   = "B_Standard_B1ms"
pg_backup_retention_days = 7
pg_geo_redundant_backup  = false
pg_high_availability     = false # Burstable tier: no HA (cost)

log_retention_days = 30
log_daily_cap_gb   = 1

monthly_budget_eur  = 75
enable_delete_locks = false

# Not committed:
# alert_email = "team@example.com"
