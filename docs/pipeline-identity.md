# Pipeline identity, permissions and production release

How GitHub Actions authenticates to Azure, what it may do, and what stops an unsafe prod release. **Status (4 Dec 2026):** dev is set up and running. The dev identity (an app registration without secrets), its roles, the state storage and the `dev` GitHub Environment exist; `AZURE_ENABLED` is `true`. The dev state was moved from a local file to `tfstate-dev`, after which `deploy-dev` planned "No changes" and passed the health check and smoke test, and a test pull request got the plan and the review comment. Prod is not set up: no prod identity and no `prod` GitHub Environment, so the prod jobs cannot sign in.

## No secrets: OIDC per environment

- `azure/login` and Terraform use GitHub's OIDC token (`id-token: write`). There is no client secret or certificate anywhere. `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and `AZURE_SUBSCRIPTION_ID` are identifiers, stored as **GitHub Environment variables**, never in the repository.
- One Azure identity per environment (a user-assigned managed identity or an app registration), each with **one federated credential** bound to its GitHub Environment:

| GitHub Environment | Federated credential subject | Used by |
|---|---|---|
| `dev` | `repo:<owner>/<repo>:environment:dev` | `plan-and-review` (pull requests), `deploy-dev` |
| `prod` | `repo:<owner>/<repo>:environment:prod` | `plan-prod`, `deploy-prod` |

Issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange`. *Finding from the setup:* GitHub now puts the immutable owner and repository IDs in the subject (`repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:dev`); the first login failed until the credential used that exact subject. The `azure/login` log prints the subject to use. A token for `dev` can never be exchanged for the `prod` identity. Pull requests from forks get no OIDC token. Pull requests from branches in this repository do run with the `dev` identity, which is why that identity must only reach dev.

## Azure roles per pipeline identity

| Scope | Role | Why |
|---|---|---|
| Target subscription | Contributor | Terraform creates the resource group, its resources and the subscription activity-log setting |
| Target subscription | Resource Policy Contributor | Custom policy definition and the policy assignments |
| Target subscription | Role Based Access Control Administrator, **with a condition** that only allows assigning *Log Analytics Reader* (to groups) | The log-reader group assignments; nothing else |
| State container `tfstate-<env>` only | Storage Blob Data Contributor | Read and write its own Terraform state, not the other environment's. **Required separately:** Contributor on the subscription is a management-plane role and does not grant blob data access |

Not granted: Owner, unconstrained User Access Administrator, Entra directory roles. In the PoC both environments share one subscription, so "Contributor on the subscription" covers both; with separate subscriptions (the production target) each identity only reaches its own. `scripts/bootstrap-state.sh` creates one state container per environment and, given `DEV_PRINCIPAL_ID` / `PROD_PRINCIPAL_ID`, scopes each identity to its own container.

## Terraform state

- One storage account (`rg-novabank-tfstate`, created by `scripts/bootstrap-state.sh`): Entra ID auth only, shared keys disabled, versioning, soft delete, geo-zone-redundant.
- One container per environment: `tfstate-dev` and `tfstate-prod`.
- The account name is the repository variable `TFSTATE_STORAGE_ACCOUNT`, passed at `terraform init`. The committed `iac/env/*.backend.hcl` files hold no account name and no credentials.
- The bootstrap gives each pipeline identity (`DEV_PRINCIPAL_ID` / `PROD_PRINCIPAL_ID`) *Storage Blob Data Contributor* on its own container only.
- Terraform locks state with a blob lease, and `deploy-env` runs one job per environment at a time.

**Production recommendation:** move prod state to its own storage account in the prod subscription, with a private endpoint. Only the prod identity and break-glass accounts should have data access, with storage logs to the prod workspace.

## Plan and apply

- **Pull requests:** `plan-and-review` plans dev and posts the rules-and-AI review. Nothing is applied.
- **Push to `main`:** `deploy-dev` runs plan, then applies that same saved plan file. It deploys the app, waits for `/health` and runs `scripts/smoke-test.sh`, which fails the job on any unexpected status.
- **Sandbox override (dev only):** the `dev` GitHub Environment variable `SANDBOX_TFVARS` holds the same content as a local `iac/sandbox.tfvars` (for example another region or SKU). The workflows add it after `env/dev.tfvars`, as `scripts/deploy.sh` does. A prod run with it set is refused.
- **Prod, by hand:** `prod = plan` only plans. `prod = deploy` runs only from `main`, after dev, through the release guard and the approval of the `prod` GitHub Environment.

**Nothing secret is printed.** There are no client secrets. Terraform marks the Application Insights connection string as sensitive in plan output. `az webapp deploy` runs with `-o none`. Checkouts do not keep the GitHub token (`persist-credentials: false`).

## Workflow permissions

The default is `permissions: {}`. Each job asks only for what it needs:

| Job | Permissions |
|---|---|
| `checks` | `contents: read` |
| `plan-and-review` | `id-token: write`, `contents: read`, `pull-requests: write` (review comment) |
| `deploy-dev`, `plan-prod`, `deploy-prod` | `id-token: write`, `contents: read` |

## Production release: independent locks

1. **GitHub:** `deploy-prod` only runs by hand (`prod = deploy`), only from `main`, and only after dev. Configure the `prod` GitHub Environment with **required reviewers** (with *prevent self-review*) and **deployment branches: `main` only**. Availability depends on the GitHub plan; these settings live in GitHub, not in this repository.
2. **Release guard** (`scripts/release_guard.py`): runs before anything is applied, in both `scripts/deploy.sh` and the reusable workflow. It runs the API as prod and requires that customer requests without credentials or with a forged token get **401/403**. Today they get 503, so **every prod deployment is refused**. There is no override flag or variable; enabling prod means implementing customer authentication and getting it reviewed. If Python is missing, `deploy.sh` refuses prod (fail closed).
3. **Log reader group guard** (`scripts/prod_apply_guard.py`): a prod apply also needs at least one valid Entra group object ID in `LOG_READER_GROUP_OBJECT_IDS`, and the saved plan must grant it *Log Analytics Reader* on the workspace. Like the release guard, it only protects the supported paths: a direct `terraform apply` skips it, which is why only the prod pipeline identity (and PIM-elevated admins) may write to prod and its state.
4. **The application itself:** outside `dev`/`local` (including prod and a missing `APP_ENV`), customer endpoints answer 503 and the demo error endpoint 404. That covers deployments that skip both scripts, such as a manual `az webapp deploy`. Changing `APP_ENV` on the prod web app would lift this lock; that is a privileged, logged change (activity log), and Terraform reverts it on the next apply.

**Planning prod stays possible:** `./scripts/deploy.sh prod --plan-only` locally, or the workflow with `prod = plan`. Neither applies anything, and neither runs the guards.

## Known gaps

- Actions are pinned by tag, not by commit SHA (roadmap, Horizon 2).
- Required reviewers and branch rules for the `prod` GitHub Environment are settings in GitHub, not in this repository. `AZURE_ENABLED` is on for dev; they must be configured before a prod identity is created.
- The state storage account allows public network access (with Entra ID auth), so GitHub-hosted runners can reach it. Production: private endpoint and self-hosted runners, or a network-restricted account.
- The prod environment has no PostgreSQL admin until an Entra group is configured (`PG_ADMIN_GROUP_OBJECT_ID` / `PG_ADMIN_GROUP_NAME` as GitHub Environment variables); the plan warns about this.
- The prod workspace has no named log readers until `LOG_READER_GROUP_OBJECT_IDS` (a JSON list of Entra group object IDs) is set on the `prod` GitHub Environment; the plan warns and a prod apply is refused.
