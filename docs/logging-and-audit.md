# Logging and audit

What NovaBank's logging requirement ("logs retained ≥ 12 months, centrally searchable, restricted access") means in this PoC: where each log comes from, where it lands, how long it is kept, who can read it, and what protects it. Every control has a status:

- **Seen in dev:** deployed, and data was queried in the dev workspace.
- **Deployed in dev:** the setting exists in dev, but nobody has checked that data arrives.
- **Configured:** in the Terraform code and covered by `terraform test` (mock provider), but not deployed yet.
- **Planned:** not built. See the roadmap.

The controls added in this round are *Configured*: workspace-permission access mode, explicit 365-day table retention, log reader groups, all Activity Log categories and the audit-change alerts. Dev was deployed before they existed.

## 1. Workspace layout: one workspace per environment

There are two workspaces, `log-novabank-dev` and `log-novabank-prod`, each in its own environment's resource group. They are created by the same Terraform code with different settings. Within an environment, all logs land in one workspace: application, App Service platform, database, Azure control plane, and log-query audit.

**Why not one shared workspace for dev and prod:**

- **Different readers.** Prod logs can contain customer data. Dev engineers need their own logs, but they must not read prod.
- **Different retention and protection.** Prod keeps logs 365 days, has a delete lock and no ingestion cap. Dev keeps 30 days with a 1 GB/day cap. In a shared workspace, dev's cost cap could stop prod audit logs from being ingested.
- **Same blast radius as the rest.** Dev identities and the dev pipeline cannot reach anything in prod, logs included.

**How the environments are still administered centrally, without weakening prod isolation:**

- **One codebase.** Both workspaces get the same diagnostic settings, retention rules and alerts from one reviewed codebase.
- **Policy at a higher scope.** In the target landing zone (separate subscriptions per environment), Azure Policy at management-group level can enforce "every resource sends diagnostics to its environment's workspace".
- **Searching both.** Someone with read access to both workspaces can query them together with `workspace("log-novabank-dev")`. That access is granted per workspace, so nobody gets it by default.
- **Admin rights.** Platform admins get rights on prod only through PIM: just in time, approved, and logged (roadmap, Horizon 1 #4). They have no standing access.
- **Security monitoring.** A SIEM such as Microsoft Sentinel can read several workspaces when NovaBank's SOC needs it. That is a roadmap item.

## 2. Source-to-destination matrix

All destinations are the environment's Log Analytics workspace. Prod retention is the 365 days in section 3.

| Source | What is captured | Route | Table(s) | Status |
|---|---|---|---|---|
| API: requests | Every HTTP request: path, status, duration, success | OpenTelemetry (`azure-monitor-opentelemetry`) → workspace-based Application Insights | `AppRequests` | Seen in dev |
| API: exceptions | Unhandled exceptions with stack traces | same | `AppExceptions` | Seen in dev |
| API: traces | Application log lines (`novabank` logger, INFO and up; Azure SDK at WARNING) | same | `AppTraces` | Seen in dev |
| API: dependencies | Outgoing HTTP calls. Database calls are probably **not** captured: the distro instruments `psycopg2`, and the app uses `psycopg` 3 | same | `AppDependencies` | Deployed in dev; database calls not checked |
| API: metrics | Standard request and dependency metrics from the distro | same | `AppMetrics` | Deployed in dev; not checked |
| API: custom events | None. The app sends no custom events today | same | `AppEvents` | Table retained; no source yet |
| API: availability | No availability (ping) test. Instead, the App Service health check calls `/health`, and the 5xx metric alert covers errors | — | (`AppAvailabilityResults`, not used) | Planned (synthetic test with customer sign-in) |
| App Service platform | HTTP access logs, console output, app logs, platform events, publishing/audit events, IP-restriction events | Diagnostic setting, category group `allLogs`, plus `AllMetrics` | `AppServiceHTTPLogs`, `AppServiceConsoleLogs`, `AppServiceAppLogs`, `AppServicePlatformLogs`, `AppServiceAuditLogs`, `AppServiceIPSecAuditLogs`, `AzureMetrics` | Deployed in dev; tables not checked |
| PostgreSQL server log | Errors, plus connection and disconnection lines (user, database, client address) because `log_connections` and `log_disconnections` are on. Also checkpoints | Diagnostic setting `allLogs`, resource-specific tables (`Dedicated`) | `PGSQLServerLogs` | Deployed in dev; data not checked |
| PostgreSQL sessions and stats | Session snapshots, query store, transaction and autovacuum statistics (the categories in `allLogs`) | same | `PGSQLPgStatActivitySessions` and other `PGSQL*` tables | Deployed in dev; data not checked |
| PostgreSQL SQL audit | **Not captured.** Connection logs show who connected and when, not which statements ran or which rows were read. They are **not** an SQL audit trail | `pgaudit` extension | (`PGSQLServerLogs`) | Planned (roadmap) |
| Azure control plane | Who created, changed or deleted which resource; policy evaluations; security alerts; service and resource health; autoscale; Advisor recommendations. All 8 Activity Log categories | Subscription diagnostic setting (`enable_subscription_activity_log`) | `AzureActivity` | Seen in dev (5 categories). All 8 Configured |
| Workspace access audit | Every query against the workspace: who, when, query text | Workspace diagnostic setting, category group `audit` | `LAQueryLogs` | Seen in dev |
| Changes to the audit trail | Deleting a diagnostic setting or a lock, changing the workspace or a table's retention | Activity Log alert rules → action group (on-call e-mail) | Alert (the event is also in `AzureActivity`) | Configured |
| Entra ID sign-ins and directory audit | Sign-ins of users, service principals and managed identities; changes to groups, apps and roles | Tenant-level Entra diagnostic setting | e.g. `SigninLogs`, `AuditLogs` | **Not implemented.** Needs a tenant role (e.g. Security Administrator) that the pipeline deliberately does not have. Licence requirements to confirm with NovaBank. Until then, sign-ins stay in Entra ID with Entra's own retention |
| Terraform state access | Reads and writes of the state blobs | Storage account diagnostic setting | `StorageBlobLogs` | Planned (state storage is created by `bootstrap-state.sh`, outside Terraform) |

## 3. Retention

| Layer | Setting | Dev | Prod |
|---|---|---|---|
| Workspace default (analytics/interactive) | `retention_in_days` on the workspace. Applies to every table without its own setting, including tables that appear later | 30 days | 365 days |
| Pinned tables | `azurerm_log_analytics_workspace_table.audit`: `retention_in_days` and `total_retention_in_days`. Covers the 16 tables this workload writes to (list in `iac/monitoring.tf`). Their 365 days is visible in the plan, and a change made outside Terraform shows up as drift | not set (platform defaults) | 365 days interactive, 365 total |
| Long-term (archive) retention | `total_retention_in_days` above the interactive period | none | none: total = interactive, so all 12 months stay fully searchable |
| Application Insights | `retention_in_days` on the component | 30 | 365 |
| Platform defaults outside the workspace | The Activity Log itself keeps 90 days in Azure, free of charge. Entra keeps its own logs for a limited period | — | — |
| Immutable copy | See section 5 | none | Planned |

Notes:

- **Only verified tables are pinned.** Every pinned table name appeared in the dev workspace's table list (2026-11-24) or is a documented Application Insights table.
- **AzureDiagnostics is left out on purpose.** Nothing writes there (PostgreSQL uses resource-specific tables), and the table does not exist until data arrives, so setting retention on it would fail.
- **Allowed range.** Terraform accepts `log_retention_days` from 30 to 730 and refuses less than 365 in prod.
- **Cost.** Sending the Activity Log to the workspace has no ingestion charge; retention beyond 90 days is billed. Moving low-value, high-volume tables to cheaper plans or archive is a roadmap optimisation. It is not needed for the requirement.

## 4. Access

**Access mode: require workspace permissions** (`allow_resource_only_permissions = false`). Reading logs needs a role on the workspace itself. Without this setting, Reader on the web app or database would also show that resource's logs here, which bypasses the reader groups.

| Need | Who | Role and scope | How it is set |
|---|---|---|---|
| **Read** (query logs, see settings) | Entra groups such as `NovaBank-Log-Readers` (operations, security, audit) | *Log Analytics Reader* on the workspace only. It cannot change retention, delete data or change diagnostic settings | `log_reader_group_object_ids`: a list of group object IDs, supplied per environment as the GitHub Environment variable `LOG_READER_GROUP_OBJECT_IDS` (JSON list) or `TF_VAR_log_reader_group_object_ids`. Never committed. GUID format is validated |
| **Ingest** (write logs) | Azure platform services: diagnostic settings and Application Insights | No human or pipeline role is needed. The app sends telemetry with the Application Insights connection string | Terraform |
| **Administer** (retention, tables, diagnostic settings, locks) | The environment's pipeline identity (Contributor), and platform admins through PIM | Contributor / Owner, ideally on the environment subscription | [pipeline-identity.md](pipeline-identity.md). The pipeline may only assign *Log Analytics Reader* |

**Prod without a reader group: plan yes, apply no.**

- **Plan.** A prod plan still works. The check `prod_log_reader_groups` shows a warning; Terraform check blocks never stop a plan or an apply.
- **Apply.** The supported deployment paths refuse a prod apply. `scripts/deploy.sh prod` and `deploy-env.yml` run `scripts/prod_apply_guard.py` twice:
  1. **before anything else:** `TF_VAR_log_reader_group_object_ids` (GitHub: `LOG_READER_GROUP_OBJECT_IDS`) must be a JSON list of at least one GUID, not the all-zero GUID;
  2. **between plan and apply:** the saved plan must give every supplied group *Log Analytics Reader*, as `Group`, with a scope that references the workspace.
- **Failure message.** It names the missing variable and how to look up and set the group ID. Dev and `--plan-only` / `plan_only` runs skip the guard.
- **Bypass.** Running `terraform apply` directly skips these wrapper checks. Only Azure RBAC prevents that: the prod pipeline identity should be the only principal with write access to the prod subscription and its state container, and humans get it only through PIM ([pipeline-identity.md](pipeline-identity.md)).
- **Status.** NovaBank must still create the prod group and supply its object ID. Nobody should assume it is done.

**Configured vs deployed vs verified:**

| Stage | Prod status |
|---|---|
| Role assignment in Terraform (`azurerm_role_assignment.log_readers`, workspace scope, *Log Analytics Reader*, `Group`) | **Configured**, covered by `terraform test` and `scripts/tests` |
| Apply refused without a valid group | **Implemented** in the deployment wrappers, tested offline |
| Group created and object ID supplied | **Not done** |
| Assignment deployed | **Not done** (prod never deployed) |
| Access verified (a reader can query; a non-member and a resource-level Reader cannot) | **Not done**. Commands in section 6 |

**Inherited privileged access** (outside this code; keep it rare):

- **Who inherits it.** Owner, Contributor and Reader on the subscription or resource group inherit read access to the workspace. In the PoC, dev and prod share one subscription, so subscription-level roles reach both.
- **What they can do.** Owner and Contributor can also change retention and remove the lock. Owner and User Access Administrator can grant themselves any role.
- **Target.** Separate subscriptions per environment, no standing Owner/Contributor (PIM with approval), and two break-glass accounts that are monitored.
- **Detection.** Every log query is recorded in `LAQueryLogs`, including queries by these roles.

## 5. Protection: retention requirement vs deletion protection vs immutability

These are four different controls. The PoC configures the first three in Terraform; none of the 2 Dec additions is deployed yet. It does **not** implement the fourth.

| Control | What it gives | Implemented? |
|---|---|---|
| **Retention requirement** (12 months searchable) | Logs are kept and queryable for 365 days | Configured for prod (workspace + pinned tables) |
| **Access restriction** | Reading logs needs a role on the workspace, granted to named groups; every read is logged | Configured in code (access mode, reader role assignments, `LAQueryLogs`). Prod group ID not yet supplied; restriction not verified in Azure |
| **Deletion protection** | A `CanNotDelete` lock on the prod workspace (and database) blocks deleting the workspace. Activity Log alerts notify on-call when a lock or diagnostic setting is deleted, or when the workspace or a table's retention changes. The alerts read the Activity Log directly, so they still fire if the export to the workspace is removed | Configured (lock: prod only; alerts: both environments, e-mailed only when `alert_email` is set) |
| **Immutable (WORM) retention** | Nobody, Owner included, can change or delete records before the period ends | **Not implemented** |

**A delete lock is not immutable retention:**

- **The lock is not tamper-proof.** Anyone with Owner (or `Microsoft.Authorization/locks/delete`) can remove it.
- **It only blocks deletion.** Write operations such as shortening retention are still allowed.
- **The alerts detect, they do not prevent.** A change still happens; it just shows up quickly.

**Production approach for an immutable audit copy** (planned, roadmap Horizon 2):

- **Scope.** A Log Analytics *data export rule* for the audit tables only: `AzureActivity`, `LAQueryLogs`, `AppServiceAuditLogs`, `PGSQLServerLogs`, and the Entra tables once collected. Export support per table must be checked when this is built.
- **Destination.** A storage account in the same EU region with a **locked time-based immutability policy** (≥ 365 days), private access only, owned by security and kept apart from the platform team. Ideally it lives in a separate subscription.
- **Cost.** Only audit tables are exported, so volume and storage cost stay low. Application telemetry does not need WORM.
- **Decision for NovaBank Compliance.** Is immutable retention required (for example under DORA or the supervisor's expectations), or are access restriction, the lock and change alerts enough? If it is required, this is the design.

## 6. Validation commands

**Offline (no Azure access; this is what CI runs):**

```bash
terraform -chdir=iac fmt -check -recursive
terraform -chdir=iac init -backend=false && terraform -chdir=iac validate
terraform -chdir=iac test        # guardrails: refuses <365 days in prod, >730 days, non-GUID reader IDs; warns on prod without reader group
python -m unittest discover -s scripts/tests -v   # prod apply guard: missing, empty or invalid group IDs refused; plan role and scope
terraform -chdir=iac test -test-directory=tests/env -var-file=env/dev.tfvars
terraform -chdir=iac test -test-directory=tests/env -var-file=env/prod.tfvars \
  -var=pg_admin_group_object_id=11111111-1111-1111-1111-111111111111 -var=pg_admin_group_name=NovaBank-DB-Admins \
  -var='log_reader_group_object_ids=["22222222-2222-2222-2222-222222222222"]'
```

The `observability_and_audit` run in `tests/env` checks these settings for each environment:

- workspace and table retention;
- access mode and local auth off;
- reader groups with only the reader role;
- diagnostic settings: `allLogs` for the app and database, `audit` for the workspace;
- all 8 Activity Log categories;
- the 4 audit-change alerts;
- the prod lock.

**Against a deployed environment** (read-only; run after the next deploy, with `RG=rg-novabank-<env>` and `WS=log-novabank-<env>`):

```bash
# Retention: workspace default and pinned tables
az monitor log-analytics workspace show -g $RG -n $WS --query "{retention:retentionInDays, resourceOnly:features.enableLogAccessUsingOnlyResourcePermissions, localAuth:features.disableLocalAuth}"
az monitor log-analytics workspace table list -g $RG --workspace-name $WS \
  --query "[?retentionInDays>=\`365\`].{table:name, interactive:retentionInDays, total:totalRetentionInDays}" -o table

# Who can read the logs (direct and inherited)
az role assignment list --scope $(az monitor log-analytics workspace show -g $RG -n $WS --query id -o tsv) --include-inherited -o table

# Diagnostic settings per source
az monitor diagnostic-settings list --resource $(az webapp list -g $RG --query "[0].id" -o tsv)
az monitor diagnostic-settings list --resource $(az postgres flexible-server list -g $RG --query "[0].id" -o tsv)
az monitor diagnostic-settings subscription list -o table

# Lock and audit-change alerts
az lock list -g $RG -o table
az monitor activity-log alert list -g $RG -o table

# PostgreSQL connection logging parameters
az postgres flexible-server parameter show -g $RG -s <server> -n log_connections --query value
```

**Data actually arrives** (in the workspace, after `scripts/smoke-test.sh` in dev):

```kusto
union withsource=Table AppRequests, AppTraces, AppExceptions, AppDependencies, AppMetrics,
      AppServiceHTTPLogs, AppServiceConsoleLogs, AppServicePlatformLogs, AppServiceAuditLogs,
      PGSQLServerLogs, AzureActivity, LAQueryLogs
| where TimeGenerated > ago(1d)
| summarize rows = count(), last = max(TimeGenerated) by Table

PGSQLServerLogs | where Message has_any ("connection authorized", "disconnection") | take 20
AzureActivity | summarize count() by CategoryValue
LAQueryLogs | project TimeGenerated, AADEmail, QueryText | take 10
```

## 7. Open items

- **Reader groups.** Create the prod (and dev) Entra reader groups and set `LOG_READER_GROUP_OBJECT_IDS` per GitHub Environment. Until then a prod apply is refused.
- **Verify access after the first prod deploy.** List the workspace role assignments (section 6), then confirm a group member can query and a non-member cannot.
- **Redeploy dev and check data arrival.** Redeploy dev to apply this round's settings, then run the checks in section 6. Until then the App Service and PostgreSQL tables count as *Deployed in dev*, not *Seen*.
- **Entra sign-in and audit logs.** These need NovaBank's tenant admins: a tenant-level diagnostic setting and the licence check.
- **Decisions to take.** `pgaudit` (SQL audit), the immutable export, and a synthetic availability test (roadmap).
