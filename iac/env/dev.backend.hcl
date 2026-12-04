# Remote state for dev. Created by scripts/bootstrap-state.sh.
# The storage account name is not stored here: pass it at init time, e.g.
#   terraform init -backend-config=env/dev.backend.hcl -backend-config="storage_account_name=$TFSTATE_STORAGE_ACCOUNT"
# (scripts/deploy.sh and the workflows do this from TFSTATE_STORAGE_ACCOUNT).
# Access needs Storage Blob Data Contributor on this container (Entra ID auth, no keys).
resource_group_name = "rg-novabank-tfstate"
container_name      = "tfstate-dev"
key                 = "novabank-dev.tfstate"
use_azuread_auth    = true
