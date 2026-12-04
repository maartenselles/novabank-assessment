# Remote state for prod. Own container: only the prod pipeline identity gets data access
# (scripts/bootstrap-state.sh). Storage account name passed at init time, as for dev.
# Production recommendation: prod state in its own storage account in the prod subscription,
# with a private endpoint and only the prod identity (and break-glass) as data readers.
resource_group_name = "rg-novabank-tfstate"
container_name      = "tfstate-prod"
key                 = "novabank-prod.tfstate"
use_azuread_auth    = true
