#!/usr/bin/env bash
# One-off: Terraform state storage (Entra ID only, versioned, GZRS, one container per environment).
# Usage: ARM_SUBSCRIPTION_ID=<id> ./scripts/bootstrap-state.sh <storage-account-name> [location]
# Optional: DEV_PRINCIPAL_ID / PROD_PRINCIPAL_ID (pipeline identities), GRANT_ME=0, AUTO_APPROVE=1
# Needs Contributor + User Access Administrator (or Owner) on the subscription.
set -euo pipefail

die() { echo "!! $*" >&2; exit 1; }
command -v az >/dev/null 2>&1 || die "Azure CLI (az) is required: https://learn.microsoft.com/cli/azure/install-azure-cli"

SA_NAME="${1:-}"
LOCATION="${2:-westeurope}"
RG="rg-novabank-tfstate" # must match resource_group_name in iac/env/*.backend.hcl
[[ "$SA_NAME" =~ ^[a-z0-9]{3,24}$ ]] || die "usage: bootstrap-state.sh <storage-account-name> [location]; the name must be 3-24 lowercase letters or digits"

: "${ARM_SUBSCRIPTION_ID:?set ARM_SUBSCRIPTION_ID to the subscription that will hold the state}"
az account show >/dev/null 2>&1 || die "not signed in to Azure: run 'az login' first"
az account set --subscription "$ARM_SUBSCRIPTION_ID" || die "subscription $ARM_SUBSCRIPTION_ID is not available to this account (az account list -o table)"
ACTIVE="$(az account show --query id -o tsv)"
[[ "$ACTIVE" == "$ARM_SUBSCRIPTION_ID" ]] || die "active subscription is $ACTIVE, expected $ARM_SUBSCRIPTION_ID"
NAME="$(az account show --query name -o tsv)"
echo ">> State storage '$SA_NAME' in '$NAME' ($ARM_SUBSCRIPTION_ID), resource group $RG, $LOCATION"
if [[ "${AUTO_APPROVE:-}" != "1" ]]; then
  read -r -p ">> Continue? [y/N] " ok
  [[ "$ok" == "y" ]] || die "aborted"
fi
SUB=(--subscription "$ARM_SUBSCRIPTION_ID")
TAGS=(workload=novabank environment=shared cost-center=novabank-digital managed-by=script)

az group create "${SUB[@]}" -n "$RG" -l "$LOCATION" --tags "${TAGS[@]}" -o none

if ! az storage account show "${SUB[@]}" -n "$SA_NAME" -g "$RG" -o none 2>/dev/null; then
  [[ "$(az storage account check-name "${SUB[@]}" -n "$SA_NAME" --query nameAvailable -o tsv)" == "true" ]] \
    || die "storage account name '$SA_NAME' is taken; choose another"
  az storage account create "${SUB[@]}" -n "$SA_NAME" -g "$RG" -l "$LOCATION" \
    --sku Standard_GZRS --kind StorageV2 --min-tls-version TLS1_2 \
    --allow-blob-public-access false --allow-shared-key-access false \
    --tags "${TAGS[@]}" -o none
fi

az storage account blob-service-properties update "${SUB[@]}" -n "$SA_NAME" -g "$RG" \
  --enable-versioning true --enable-delete-retention true --delete-retention-days 30 \
  --enable-container-delete-retention true --container-delete-retention-days 30 -o none

SA_ID="$(az storage account show "${SUB[@]}" -n "$SA_NAME" -g "$RG" --query id -o tsv)"

for ENV in dev prod; do
  az storage container-rm create "${SUB[@]}" -n "tfstate-$ENV" --storage-account "$SA_NAME" -g "$RG" -o none
done

# Contributor does not include data-plane access to the state blobs.
grant() { # <object-id> <principal-type> <env>
  az role assignment create "${SUB[@]}" --assignee-object-id "$1" --assignee-principal-type "$2" \
    --role "Storage Blob Data Contributor" \
    --scope "$SA_ID/blobServices/default/containers/tfstate-$3" -o none
  echo "   state access: $2 $1 -> container tfstate-$3 only"
}

if [[ "${GRANT_ME:-1}" == "1" ]]; then
  ME="$(az ad signed-in-user show --query id -o tsv 2>/dev/null || true)"
  if [[ -n "$ME" ]]; then
    grant "$ME" User dev
  else
    echo "   (signed in as a service principal: no user access granted; grant it explicitly)"
  fi
fi
[[ -n "${DEV_PRINCIPAL_ID:-}" ]] && grant "$DEV_PRINCIPAL_ID" ServicePrincipal dev
[[ -n "${PROD_PRINCIPAL_ID:-}" ]] && grant "$PROD_PRINCIPAL_ID" ServicePrincipal prod

cat <<EOF
>> State storage ready. Role assignments can take a few minutes to apply.
   Locally:  export TFSTATE_STORAGE_ACCOUNT=$SA_NAME
   GitHub:   repository variable TFSTATE_STORAGE_ACCOUNT=$SA_NAME
   The account name is passed at 'terraform init'; iac/env/*.backend.hcl stay unchanged.
EOF
