# Remote state for prod. Own container: only the prod pipeline identity gets data access
# (scripts/bootstrap-state.sh). Storage account name passed at init time, as for dev.
resource_group_name = "rg-novabank-tfstate"
container_name      = "tfstate-prod"
key                 = "novabank-prod.tfstate"
use_azuread_auth    = true
