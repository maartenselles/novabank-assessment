#!/usr/bin/env bash
# Permanently remove the DEV environment, including its database and logs. Prod is refused.
# Usage: ARM_SUBSCRIPTION_ID=<id> ./scripts/destroy.sh dev [--local-state]   (remote state: TFSTATE_STORAGE_ACCOUNT)
set -euo pipefail

die() { echo "!! $*" >&2; exit 1; }
USAGE="usage: ARM_SUBSCRIPTION_ID=<id> ./scripts/destroy.sh dev [--local-state]"

ENV="${1:-}"
[[ "$ENV" == prod ]] && die "destroy.sh never removes prod (see the header of this script)"
[[ "$ENV" == dev ]] || die "$USAGE"
LOCAL_STATE=0
case "${2:-}" in
  "") ;;
  --local-state) LOCAL_STATE=1 ;;
  *) die "unknown option: $2. $USAGE" ;;
esac

command -v az >/dev/null 2>&1 || die "Azure CLI (az) is required"
command -v terraform >/dev/null 2>&1 || die "Terraform is required"
: "${ARM_SUBSCRIPTION_ID:?set ARM_SUBSCRIPTION_ID to the target subscription. $USAGE}"
export ARM_SUBSCRIPTION_ID
[[ "$LOCAL_STATE" == 1 ]] || : "${TFSTATE_STORAGE_ACCOUNT:?set TFSTATE_STORAGE_ACCOUNT, or use --local-state}"
az account show >/dev/null 2>&1 || die "not signed in to Azure: run 'az login'"
NAME="$(az account show --subscription "$ARM_SUBSCRIPTION_ID" --query name -o tsv 2>/dev/null)" \
  || die "subscription $ARM_SUBSCRIPTION_ID is not available to the signed-in account"

cd "$(cd "$(dirname "$0")/.." && pwd)/iac"
if [[ "$LOCAL_STATE" == 1 ]]; then
  printf 'terraform {\n  backend "local" {\n    path = "%s.tfstate"\n  }\n}\n' "$ENV" > backend_override.tf
  terraform init -input=false -reconfigure
else
  rm -f backend_override.tf
  terraform init -input=false -reconfigure -backend-config="env/$ENV.backend.hcl" \
    -backend-config="storage_account_name=$TFSTATE_STORAGE_ACCOUNT"
fi

RG="$(terraform output -raw resource_group_name 2>/dev/null || true)"
[[ -n "$RG" ]] || die "no resource group in this state: nothing to destroy (or wrong state)"
[[ "$RG" == *-dev ]] || die "state points at resource group '$RG', which is not a dev environment; refusing"

VARS=(-var-file="env/$ENV.tfvars")
[[ -f sandbox.tfvars ]] && VARS+=(-var-file=sandbox.tfvars)

read -r -p ">> PERMANENTLY delete resource group '$RG' in '$NAME'? Type the resource group name to confirm: " ok
[[ "$ok" == "$RG" ]] || die "aborted"

# Child objects go with the server; deleting them one by one can time out.
while IFS= read -r r; do
  terraform state rm "$r" </dev/null
done < <(terraform state list | tr -d '\r' | grep -E '^azurerm_postgresql_flexible_server_(configuration|active_directory_administrator|database)\.' || true)

terraform destroy -input=false -auto-approve "${VARS[@]}"
echo ">> Destroyed $RG. The state storage (rg-novabank-tfstate) is kept."
