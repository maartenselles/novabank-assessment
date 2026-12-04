# NovaBank – cloud first step (CloudNation assessment)

A pragmatic first step for NovaBank (a regulated EU digital bank) to move its customer portal to **Azure**: managed PaaS with private database connectivity, HTTPS-only application ingress and infrastructure deployed through code, central auditable logging, plus practical AI helpers. The API endpoint remains publicly reachable for synthetic-data PoC testing; production application deployment is blocked until authentication and authorisation are implemented.

| Start here | |
|---|---|
| 📄 Management summary | [docs/architecture-summary.md](docs/architecture-summary.md) |
| 📋 Assumptions | [docs/assumptions.md](docs/assumptions.md) |
| 🛣️ With more time: hardening and extensions | [docs/roadmap.md](docs/roadmap.md) |
| 🔐 Pipeline identity, permissions and prod release | [docs/pipeline-identity.md](docs/pipeline-identity.md) |
| 📜 Logging and audit: sources, retention, access, validation | [docs/logging-and-audit.md](docs/logging-and-audit.md) |
| ⏱️ Time log | [docs/timelog.md](docs/timelog.md) |
| ▶️ Deploy & test the PoC | [demo/README.md](demo/README.md) |
| 🤖 AI helpers | [ai/README.md](ai/README.md) |
| 🎤 Presentation (PDF) | [slides/novabank-presentation.pdf](slides/novabank-presentation.pdf) |
| 🗒️ Presentation (editable PowerPoint, Dutch, with speaker notes) | [slides/novabank-presentation.pptx](slides/novabank-presentation.pptx) |

## Repository layout

```
iac/            Terraform: network, App Service, PostgreSQL, logging, policy, alerts, budget
  env/          dev.tfvars / prod.tfvars (+ backend config, sandbox.tfvars.example): one codebase, two environments
  tests/        terraform test with a mock provider: environment settings and guardrails, no Azure needed
app/            Minimal Python API (Flask) with OpenTelemetry → App Insights, Entra ID DB auth
ai/             AI IaC reviewer + AI log insights (Azure OpenAI), samples for offline demo
scripts/        bootstrap-state.sh, deploy.sh, smoke-test.sh (asserts status codes), destroy.sh (dev only), release_guard.py, prod_apply_guard.py, ci_app_check.py
  db/           app-role.sql: least-privilege database role for the API (run by the admin group)
.github/        CI: checks on every push; dev plan + AI review on pull requests, dev deploy on main; prod by hand
docs/ demo/ slides/
```

## Scope: implemented, tested, remaining

"Tested" means there is evidence: a run in Azure, or an automated check that runs in CI. Dev was first deployed to Azure and smoke-tested on 24 Nov 2026. The current code, including the hardening of 2 Dec 2026, was redeployed to dev on 3 Dec (Sweden Central, larger sandbox sizes: [assumptions #14](docs/assumptions.md)) and smoke-tested again; since 4 Dec the GitHub pipeline manages dev. Prod has never been deployed.

| Capability | Implemented | Tested | Remaining work |
|---|---|---|---|
| App Service | Linux API, HTTPS only, TLS 1.2, no basic-auth publishing. Prod: 2 instances, zone-balanced (configured) | Dev: deployed, health check and smoke test (24 Nov, 3 Dec, 4 Dec via the pipeline). Prod settings: Terraform tests (mock provider) | First prod deploy; confirm zone support; Front Door + WAF |
| PostgreSQL | Flexible Server, private, Entra ID only. Prod: zone-redundant HA, 35-day PITR, geo-backup (configured) | Dev: app writes and reads with its managed identity (smoke test). Prod settings: Terraform tests | Run `scripts/db/app-role.sql`; dev still uses the app identity as admin |
| Environment separation | Own resource group, VNet, workspace and state container per environment; one subscription | Both tfvars files tested in CI; only dev deployed | Separate subscriptions under a landing zone |
| Private networking | Database VNet-injected, no public access; app reaches it through VNet integration | Dev: app reached the private database (smoke test). Public access off: Terraform tests | NSGs, Monitor Private Link Scope, private app behind Front Door |
| Secrets | None to store: the API signs in to the database with its managed identity (password auth off), the pipeline uses OIDC. No Key Vault yet, because it would be empty ([assumptions #22](docs/assumptions.md)) | Dev: app reads and writes with its managed identity (smoke test). No automated check that password auth stays off | Key Vault with the first real secret or certificate; Key Vault reference for the Application Insights connection string |
| Application telemetry | OpenTelemetry → Application Insights (workspace-based) | Dev: `AppRequests`, `AppExceptions`, `AppTraces`, `AppDependencies` data queried (24 Nov, 4 Dec) | Alert tuning on real traffic |
| Infrastructure logging | Diagnostics for app, database and workspace queries; all Activity Log categories; audit-change alerts (e-mailed only when an environment sets `alert_email`) | Dev (4 Dec): data arrives in `AzureActivity`, `LAQueryLogs`, `AppServiceHTTPLogs`, `AppServiceConsoleLogs`, `AppServicePlatformLogs`, `AppServiceAuditLogs`, `PGSQLServerLogs` and the PostgreSQL statistics tables. Audit-change alerts deployed, not triggered | Entra sign-in logs; `pgaudit` if required |
| Retention | Prod 365 days on the workspace and 16 pinned tables (configured in Terraform); dev 30 days; delete locks in prod (deletion protection, not immutable) | Terraform tests only (365 days never deployed) | Immutable (WORM) export if Compliance requires it |
| RBAC | In code: workspace-permission access mode, Log Analytics Reader assignments for the supplied groups, database admin group. Prod reader and admin groups not yet supplied (a prod apply is refused without a reader group); dev pipeline identity created with the documented roles, prod identity not | Terraform tests and the prod apply guard tests (CI); dev pipeline identity used by `deploy-dev`; access restrictions not verified in Azure | Create the Entra groups and the prod pipeline identity; PIM for admins |
| Database recovery | PITR (dev 7, prod 35 days); prod geo-redundant backup | **Not tested** | Timed restore drill |
| Regional DR | Database backup copy in the paired region only; no secondary app | **Not tested** | Secondary deployment, failover, runbook, timed exercise |
| Automated deployment | `scripts/deploy.sh`; GitHub Actions with OIDC (plan, AI review, deploy dev, prod by hand) | CI offline checks green on every push. Dev (4 Dec): `deploy-dev` signed in with OIDC, planned "No changes", applied nothing, passed health check and smoke test (17/17); a test pull request got the dev plan and the rules-and-AI review as a comment. Prod jobs never run | Prod identity, `prod` GitHub Environment with required reviewers |
| Authentication | **Not implemented.** Customer endpoints refuse requests outside dev; the release guard refuses prod deploys | Fail-closed behaviour and release guard: CI | Customer sign-in (Entra External ID) |
| AI IaC Reviewer | Fixed rules (gate) + Azure OpenAI review with JSON schema, validated against the plan (advisory) | Rules, redaction, prompt, validation: 29 unit tests + dry-runs in CI. **Live runs:** 2 Dec locally (gpt-4o-mini, EU Data Zone: valid JSON, 18 findings, 0 invented, 13 downgraded by the validator; evidence in `ai/samples/live-run/`) and 4 Dec in the pipeline on a pull request | Prompt tuning (rule links, cross-finding analysis), evaluation set |
| AI Log Insights Helper | KQL aggregates → redacted prompt → model summary | Prompt building: unit test + dry-run on the sample. **Live query and model call: not run** | Live run against the dev workspace |

The availability, RPO and RTO objectives are **design targets**, not proven results. See [section 3 of the summary](docs/architecture-summary.md#3-recovery-what-is-covered-and-what-is-not).

## The PoC in one sentence

`./scripts/deploy.sh dev --local-state` builds a VNet, a Linux App Service running the API, a **private** PostgreSQL Flexible Server with **Entra‑only auth**, a Log Analytics workspace and App Insights (diagnostics on everything, including the Azure activity log and query auditing), EU‑residency and tagging policies, alerts (and a budget once an alert email is set), then deploys and health‑checks the app.

**CloudNation 6D model:** <https://www.cloudnation.nl/en/inspiration/blogs/moving-to-the-cloud-how-to-structure-a-successful-migration>
