# Demo: deploy and test the PoC (dev)

A fresh reviewer can reproduce the dev environment with these steps. Everything runs from the repository root in a **Bash** shell: Git Bash or WSL on Windows, Terminal on macOS/Linux. Only the Python virtual-environment activation differs per OS (step 7).

> ⚠️ Deploy into a **sandbox subscription you own**. The scripts only use the subscription in `ARM_SUBSCRIPTION_ID`, print its name and ask for confirmation before changing anything. Dev costs roughly €1 per day; remove it with step 9 when you are done.

## 0. Prerequisites

| Tool | Version | Check |
|---|---|---|
| Azure CLI | ≥ 2.60 | `az version` |
| Terraform | ≥ 1.9 (CI uses 1.9.8) | `terraform version` |
| Bash + curl | Git Bash / WSL / macOS / Linux | `bash --version`, `curl --version` |
| zip | macOS/Linux (`zip`); on Windows the script falls back to PowerShell's `Compress-Archive` | `zip -v` |
| Python | 3.12, only for the AI helpers and the prod release guard | `python --version` (or `python3`) |
| Azure rights | **Owner**, or Contributor + User Access Administrator, on the subscription (the code creates role and policy assignments) | |
| Azure OpenAI | only for step 7: a chat model deployed as **Standard** or **Data Zone Standard** in an EU region, and the *Cognitive Services OpenAI User* role | |

## 1. Sign in and select the subscription

```bash
az login
az account list -o table                          # find the sandbox subscription ID
export ARM_SUBSCRIPTION_ID="<sandbox subscription id>"
az account set --subscription "$ARM_SUBSCRIPTION_ID"
az account show --query "{name:name, id:id}" -o table   # confirm before continuing
```

Terraform signs in through the Azure CLI locally, and through OIDC in GitHub Actions. No secrets are stored anywhere.

## 2. Choose where Terraform state lives

**A. Local state (quickest; a personal sandbox only).** No setup. Add `--local-state` to the deploy and destroy commands. State is written to `iac/dev.tfstate` (git-ignored) on your machine only: it is not shared, not backed up, and if you lose it, Terraform loses track of the resources. Prod refuses local state.

**B. Shared remote state (team / assessment backend).** One-off bootstrap. It creates resource group `rg-novabank-tfstate` with a geo-zone-redundant storage account: Entra ID auth only (no keys), versioning, soft delete, and a container per environment (`tfstate-dev`, `tfstate-prod`). You get *Storage Blob Data Contributor* on the dev container.

```bash
./scripts/bootstrap-state.sh <unique name, e.g. stnovabanktfstate01> [region, default westeurope]
export TFSTATE_STORAGE_ACCOUNT=<that name>
```

- **Choosing a name and region.** The account name must be globally unique: 3–24 lowercase letters or digits. Use your sandbox region if West Europe is blocked (step 3).
- **How the name reaches Terraform.** It is passed at `terraform init` from `TFSTATE_STORAGE_ACCOUNT`; `iac/env/*.backend.hcl` stay unchanged.
- **Role delays.** New role assignments can take a few minutes to work. A `403` at `terraform init` right after the bootstrap usually means "wait and retry".
- **Contributor is not enough.** *Contributor* on the subscription does **not** let anyone read or write state. Every identity that runs Terraform needs *Storage Blob Data Contributor* on its own container. For pipeline identities, pass `DEV_PRINCIPAL_ID` / `PROD_PRINCIPAL_ID` to the bootstrap (see [pipeline-identity.md](../docs/pipeline-identity.md)).
- **Granting someone else access:**
  ```bash
  az role assignment create --assignee <object-id> --role "Storage Blob Data Contributor" \
    --scope "$(az storage account show -n "$TFSTATE_STORAGE_ACCOUNT" -g rg-novabank-tfstate --query id -o tsv)/blobServices/default/containers/tfstate-dev"
  ```

**Production recommendation:** prod state in its own storage account in the prod subscription, with a private endpoint. Only the prod pipeline identity and break-glass accounts get data access. The PoC keeps both environments in one account with separate containers and separate role assignments.

## 3. Dev configuration and sandbox region override

`iac/env/dev.tfvars` holds the dev settings: West Europe, B1 App Service, Burstable PostgreSQL, 30-day logs. You don't need to change it. Optional values come from environment variables and are never committed:

```bash
export TF_VAR_alert_email="you@example.com"    # alert e-mails and the monthly budget
```

**If your subscription cannot deploy in West Europe**, which is common for Free Trial subscriptions: copy the example override. It is git-ignored, applies to dev only, and the scripts add it after `env/dev.tfvars`:

```bash
cp iac/env/sandbox.tfvars.example iac/sandbox.tfvars   # Sweden Central + North Europe; edit if needed
az postgres flexible-server list-skus -l swedencentral --query "[0].restricted"   # want: not restricted
```

- **Allowed values.** `location` must be in `allowed_locations`, and both must be approved EU regions. Terraform checks this, and Azure Policy enforces exactly the same list. CI tests this example file with the dev settings.
- **App Service quota.** Check it in the portal (*Quotas*) or request more at <https://aka.ms/azure-quota>.

## 4. Deploy dev: Terraform plan and apply, then the application

```bash
./scripts/deploy.sh dev --local-state     # option A
./scripts/deploy.sh dev                   # option B (needs TFSTATE_STORAGE_ACCOUNT)
```

The script runs these steps and stops at the first error:

1. It checks the tools, your sign-in and the subscription.
2. It shows the target subscription, the state location and the variable files, and asks you to confirm. Set `AUTO_APPROVE=1` to skip the prompt.
3. It runs `terraform init`, then `terraform plan -out=dev.tfplan`, then `terraform apply dev.tfplan`.
4. It zip-deploys `app/` to the web app.
5. It waits for `/health` to return 200.

Add `--plan-only` to stop after the plan.

The same steps by hand, if you prefer to run Terraform yourself:

```bash
cd iac
terraform init -backend-config=env/dev.backend.hcl -backend-config="storage_account_name=$TFSTATE_STORAGE_ACCOUNT"
terraform plan -var-file=env/dev.tfvars -out=dev.tfplan          # add -var-file=sandbox.tfvars if you use it
terraform apply dev.tfplan
cd ../app && zip -q ../app.zip app.py schema.sql requirements.txt && cd ..
az webapp deploy --subscription "$ARM_SUBSCRIPTION_ID" -g "$(terraform -chdir=iac output -raw resource_group_name)" \
  -n "$(terraform -chdir=iac output -raw web_app_name)" --src-path app.zip --type zip
```

For local state by hand, `deploy.sh --local-state` writes the git-ignored `iac/backend_override.tf`, and you run `terraform init` without backend options.

**Expected outcome** (≈ 10–15 minutes, mostly PostgreSQL):
- **Resources.** Resource group `rg-novabank-dev` with a VNet, the App Service, private PostgreSQL, Log Analytics, App Insights, alerts and policy assignments.
- **Script output.** It ends with `Healthy: https://app-novabank-dev-xxxxx.azurewebsites.net`, `{"database":"ok","status":"healthy"}` and the smoke-test command for step 5.

## 5. Smoke test

```bash
./scripts/smoke-test.sh "$(terraform -chdir=iac output -raw web_app_url)"
```

It asserts the expected status code of every call, runs all checks, and exits with an error if any response was unexpected. The checks:

- `/health` returns 200 "healthy".
- Creating a customer returns 201, and the list then contains it.
- Empty input and an invalid e-mail address each return 400.
- The simulated payment error returns 500 (8×), and the simulated timeout returns 504 (4×).

These failures are also the telemetry for the log demo. Expected last lines: `== 17 passed, 0 failed`.

Dev only: it writes a synthetic customer. In prod the customer endpoints are disabled.

## 6. Show central logging (≈ 3–5 min after the smoke test)

Portal → `log-novabank-dev` → Logs:

```kusto
AppRequests | summarize count() by Name, ResultCode | order by count_ desc
AppExceptions | project TimeGenerated, ExceptionType, OuterMessage | take 20
AzureActivity | where OperationNameValue has "write" | project TimeGenerated, Caller, OperationNameValue, ResourceGroup | take 20
LAQueryLogs | project TimeGenerated, AADEmail, QueryText | take 10   // who queried the logs
```

To prove the database is private (expect a failed DNS lookup or connection from your laptop):

```bash
nslookup "$(terraform -chdir=iac output -raw postgres_fqdn)"
```

More checks per log source: [logging-and-audit.md](../docs/logging-and-audit.md#6-validation-commands).

## 7. AI helpers

Create and activate a virtual environment.

**macOS / Linux:**

```bash
python3 -m venv .venv
source .venv/bin/activate
```

**Windows, Git Bash:**

```bash
python -m venv .venv
source .venv/Scripts/activate
```

**Windows, PowerShell:**

```powershell
python -m venv .venv
.venv\Scripts\Activate.ps1
```

Then install the dependencies and point the helpers at your Azure OpenAI deployment:

```bash
pip install -r ai/requirements.txt
export AZURE_OPENAI_ENDPOINT="https://<your-aoai>.openai.azure.com/"   # PowerShell: $env:AZURE_OPENAI_ENDPOINT="..."
export AZURE_OPENAI_DEPLOYMENT="gpt-4o-mini"
```

**a) AI IaC reviewer on a deliberately bad plan.** Works offline with `--dry-run`:

```bash
python ai/iac_reviewer.py ai/samples/insecure-plan.json --env prod --dry-run --fail-on high
python ai/iac_reviewer.py ai/samples/insecure-plan.json --env prod --fail-on high \
  --out review.md --json-out review.json --save-exchange ai/samples/live-run
```

- **Expected from the fixed rules** (`--dry-run`): 30 findings: 17 high, 7 medium, 6 low. The exit code is 1, so the gate blocks.
  - The rules cover the non-EU region, public database, open firewall, HTTPS off, TLS 1.0, no zones, 1 instance, no HA, no geo-backup and 30-day retention.
  - The dry run also prints the exact redacted prompt.
- **What the model adds** (needs the Azure OpenAI deployment): advisory findings that explain how these combine for NovaBank, with evidence, confidence, assumptions and a minimal fix. They are validated against the plan before they are shown. Details: [ai/README.md](../ai/README.md).
- **No false positives on a compliant plan:** `python ai/iac_reviewer.py ai/samples/compliant-plan.json --env prod --dry-run --fail-on medium` exits 0.

**b) AI IaC reviewer on the real plan.** `iac` is already initialised by step 4:

```bash
terraform -chdir=iac plan -var-file=env/dev.tfvars -out=dev.tfplan    # add -var-file=sandbox.tfvars if used
terraform -chdir=iac show -json dev.tfplan > plan.json                # git-ignored; do not share it
python ai/iac_reviewer.py plan.json --env dev
```

Expected: few or no high findings. Dev trade-offs (no HA, short retention) are noted as accepted.

**c) AI log insights:**

```bash
python ai/log_insights.py --workspace-id "$(terraform -chdir=iac output -raw log_analytics_workspace_id)" --hours 2
python ai/log_insights.py --sample ai/samples/sample-log-aggregates.json   # sample data instead of the workspace; still calls the model
python ai/log_insights.py --sample ai/samples/sample-log-aggregates.json --dry-run   # fully offline: shows what would be sent
```

If the first command returns `InsufficientAccessError` (this happens with personal Microsoft accounts on the Log Analytics data API, even as Owner), query through Azure Resource Manager instead:

```bash
python ai/log_insights.py --workspace-resource-id "$(terraform -chdir=iac output -raw log_analytics_workspace_resource_id)" --hours 2
```

Expected output:
- a status line;
- a summary with numbers;
- likely causes, such as the simulated payment errors and a database connectivity window;
- next steps with KQL queries.

## 8. Prod: plan only

Same code, different variables. Planning prod needs remote state and access to the `tfstate-prod` container (option B, granted explicitly). It changes nothing:

```bash
./scripts/deploy.sh prod --plan-only
```

**Deploying prod is refused on purpose.** The script and the pipeline (`prod = deploy`) first run `scripts/prod_apply_guard.py`, which needs a valid log-reader group ID, and `scripts/release_guard.py prod`, which stops because the API has no customer authentication yet. There is no override; the condition for enabling prod is in [assumptions.md](../docs/assumptions.md) (#21).

**Prod has no `--local-state` and no sandbox override.** Without `pg_admin_group_*` and `log_reader_group_object_ids` (set via `TF_VAR_*` or GitHub Environment variables), the plan warns that prod has no database admin and no named log readers; an apply is also refused without the reader group.

**In the pipeline**, the Azure jobs stay off until the repository variable `AZURE_ENABLED` is `true`. Identities, state access, permissions and approvals: [pipeline-identity.md](../docs/pipeline-identity.md).

**Optional for dev: least-privilege database access.**

1. Set an Entra group as admin (`TF_VAR_pg_admin_group_object_id`, `TF_VAR_pg_admin_group_name`) and redeploy.
2. As a group member, run [`scripts/db/app-role.sql`](../scripts/db/app-role.sql) from a host inside the VNet (instructions in the file).

Without this, dev keeps the API identity as admin so the demo needs no SQL step.

## 9. Clean up

```bash
./scripts/destroy.sh dev --local-state    # option A
./scripts/destroy.sh dev                  # option B
```

You confirm by typing the resource group name. The script refuses if the state is not a dev environment, and it never removes prod: prod has `CanNotDelete` locks, and removing it is a reviewed manual change.

The state storage is kept. When nobody needs any state any more, remove it with `az group delete -n rg-novabank-tfstate`. **This deletes the state of every environment.**

## Troubleshooting

| Symptom | Fix |
|---|---|
| `LocationIsOfferRestricted` (PostgreSQL) or `RequestDisallowedByAzure … not accepting new customers` | The subscription cannot use West Europe. Use the sandbox override in step 3 (`cp iac/env/sandbox.tfvars.example iac/sandbox.tfvars`). Don't use `*.auto.tfvars`: `-var-file` always wins over auto files. |
| App Service plan: `Operation cannot be completed without additional quota` (Current Limit: 0) | Free Trial and new subscriptions often have no App Service quota. On the author's Free Trial only **Sweden Central** had quota. Use that region in the override, or request quota at <https://aka.ms/azure-quota>. |
| `terraform init`: 403 / `AuthorizationPermissionMismatch` on the state | The identity lacks *Storage Blob Data Contributor* on its `tfstate-<env>` container, or the role assignment has not taken effect yet (wait a few minutes). |
| `TFSTATE_STORAGE_ACCOUNT: set …` | Export the state account name from step 2, or use `--local-state`. |
| `ResourceNotFound` for Application Insights during apply | Transient eventual consistency. Run the deploy again. |
| `RequestDisallowedByPolicy` for an activity log alert on an existing environment | The updated "global" policy can take a while to apply. Run the deploy again later. |
| `az webapp deploy` 401 | Basic auth is disabled by design; update the Azure CLI (≥ 2.60 uses Entra ID for deployments). |
| `/health` returns 503 | Check App Insights → Failures. Usually the DB admin assignment hasn't propagated yet: wait 1–2 minutes and restart the web app. |
| Activity log diagnostic setting conflicts | Set `TF_VAR_enable_subscription_activity_log=false` in shared subscriptions. |
