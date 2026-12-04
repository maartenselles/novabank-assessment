#!/usr/bin/env bash
# Deploy infra + app for one environment.
# Usage: ARM_SUBSCRIPTION_ID=<id> ./scripts/deploy.sh <dev|prod> [--local-state] [--plan-only]
# Needs TFSTATE_STORAGE_ACCOUNT unless --local-state (dev only). AUTO_APPROVE=1 skips the prompt.
# Dev adds iac/sandbox.tfvars if present. A prod apply needs scripts/release_guard.py to pass and
# TF_VAR_log_reader_group_object_ids (JSON list of Entra group IDs), checked by scripts/prod_apply_guard.py.
set -euo pipefail

die() { echo "!! $*" >&2; exit 1; }
USAGE="usage: ARM_SUBSCRIPTION_ID=<id> ./scripts/deploy.sh <dev|prod> [--local-state] [--plan-only]"

ENV="${1:-}"
[[ "$ENV" == dev || "$ENV" == prod ]] || die "environment must be dev or prod. $USAGE"
shift
LOCAL_STATE=0
PLAN_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --local-state) LOCAL_STATE=1 ;;
    --plan-only) PLAN_ONLY=1 ;;
    *) die "unknown option: $arg. $USAGE" ;;
  esac
done
[[ "$ENV" == prod && "$LOCAL_STATE" == 1 ]] && die "prod state must be remote: --local-state is for a personal dev sandbox only"

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required: $2"; }
need az "Azure CLI >= 2.60, https://learn.microsoft.com/cli/azure/install-azure-cli"
need terraform "Terraform >= 1.9, https://developer.hashicorp.com/terraform/install"
if [[ "$PLAN_ONLY" == 0 ]]; then
  need curl "for the health check"
  command -v zip >/dev/null 2>&1 || command -v powershell.exe >/dev/null 2>&1 || die "'zip' is required to package the app"
fi

: "${ARM_SUBSCRIPTION_ID:?set ARM_SUBSCRIPTION_ID to the target subscription. $USAGE}"
[[ "$ARM_SUBSCRIPTION_ID" =~ ^[0-9a-fA-F-]{36}$ ]] || die "ARM_SUBSCRIPTION_ID must be a subscription ID (GUID)"
export ARM_SUBSCRIPTION_ID
if [[ "$LOCAL_STATE" == 0 ]]; then
  : "${TFSTATE_STORAGE_ACCOUNT:?set TFSTATE_STORAGE_ACCOUNT (from scripts/bootstrap-state.sh), or use --local-state for a dev sandbox}"
fi
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Prod guards before anything changes; any failure to run them also stops prod.
if [[ "$ENV" == prod && "$PLAN_ONLY" == 0 ]]; then
  PY="$(command -v python3 || command -v python || true)"
  [[ -n "$PY" ]] || die "Python is required for the prod guards; refusing (fail closed)"
  "$PY" "$ROOT/scripts/prod_apply_guard.py" inputs prod || die "Prod deployment stopped: no valid log reader group"
  "$PY" "$ROOT/scripts/release_guard.py" prod || die "Prod deployment stopped by the release guard"
fi

az account show >/dev/null 2>&1 || die "not signed in to Azure: run 'az login'"
NAME="$(az account show --subscription "$ARM_SUBSCRIPTION_ID" --query name -o tsv 2>/dev/null)" \
  || die "subscription $ARM_SUBSCRIPTION_ID is not available to the signed-in account (az account list -o table)"

cd "$ROOT/iac"
VARS=(-var-file="env/$ENV.tfvars")
if [[ -f sandbox.tfvars ]]; then
  if [[ "$ENV" == dev ]]; then
    VARS+=(-var-file=sandbox.tfvars)
  else
    echo ">> Ignoring iac/sandbox.tfvars: it applies to dev only"
  fi
fi

echo ">> Target: '$NAME' ($ARM_SUBSCRIPTION_ID), environment '$ENV'"
echo "   state: $([[ "$LOCAL_STATE" == 1 ]] && echo "local file iac/$ENV.tfstate" || echo "remote, $TFSTATE_STORAGE_ACCOUNT/tfstate-$ENV")"
echo "   variables: ${VARS[*]}$([[ "$PLAN_ONLY" == 1 ]] && echo ', plan only')"
if [[ "${AUTO_APPROVE:-}" != "1" ]]; then
  read -r -p ">> Continue? [y/N] " ok
  [[ "$ok" == "y" ]] || die "aborted"
fi

if [[ "$LOCAL_STATE" == 1 ]]; then
  printf 'terraform {\n  backend "local" {\n    path = "%s.tfstate"\n  }\n}\n' "$ENV" > backend_override.tf
  terraform init -input=false -reconfigure
else
  rm -f backend_override.tf
  terraform init -input=false -reconfigure -backend-config="env/$ENV.backend.hcl" \
    -backend-config="storage_account_name=$TFSTATE_STORAGE_ACCOUNT"
fi

terraform plan -input=false "${VARS[@]}" -out="$ENV.tfplan"
if [[ "$PLAN_ONLY" == 1 ]]; then
  echo ">> Plan only: nothing applied. Plan saved as iac/$ENV.tfplan (git-ignored)."
  exit 0
fi
if [[ "$ENV" == prod ]]; then
  PLAN_JSON="$(mktemp)"
  terraform show -json "$ENV.tfplan" > "$PLAN_JSON"
  "$PY" "$ROOT/scripts/prod_apply_guard.py" plan prod "$PLAN_JSON" || { rm -f "$PLAN_JSON"; die "Prod apply stopped: the plan does not grant the log reader group(s)"; }
  rm -f "$PLAN_JSON"
fi
terraform apply -input=false "$ENV.tfplan"

APP="$(terraform output -raw web_app_name)"
RG="$(terraform output -raw resource_group_name)"
URL="$(terraform output -raw web_app_url)"

echo ">> Deploying application code to $APP"
cd "$ROOT/app"
rm -f ../app.zip
if command -v zip >/dev/null 2>&1; then
  zip -q ../app.zip app.py schema.sql requirements.txt
else
  powershell.exe -NoProfile -Command "Compress-Archive -Path app.py,schema.sql,requirements.txt -DestinationPath ../app.zip -Force"
fi
cd "$ROOT"
az webapp deploy --subscription "$ARM_SUBSCRIPTION_ID" -g "$RG" -n "$APP" --src-path app.zip --type zip -o none

echo ">> Waiting for health check (up to 5 minutes)..."
for _ in $(seq 1 30); do
  if curl -fsS --max-time 20 "$URL/health" 2>/dev/null; then
    echo
    echo ">> Healthy: $URL"
    [[ "$ENV" == dev ]] && echo ">> Next: ./scripts/smoke-test.sh $URL"
    exit 0
  fi
  sleep 10
done
die "App did not become healthy in time: check Application Insights (Failures) and the App Service log stream"
