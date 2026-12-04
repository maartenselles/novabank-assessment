# With more time: extending and hardening the PoC

The PoC proves the direction: one codebase, two environments, a private database without passwords and central logging. It also takes some deliberate shortcuts (see [assumptions.md](assumptions.md)). This page lists what I would add with more time, in the order I would do it, and why. Effort figures are rough estimates for one engineer who knows Azure and Terraform. They are not quotes.

**Principle:** fix the things that block real customer data first, then make it easier to run, and only then extend or optimise.

## Horizon 1: before any real customer data (go-live blockers, ≈ 3–4 weeks)

| # | Change | Why | In the code |
|---|---|---|---|
| 1 | **Customer sign-in on the API** (Entra External ID, OAuth 2.0 / OpenID Connect; tokens validated **in the app**, and optionally also at the edge by API Management) | The PoC API is unauthenticated, so it can only hold synthetic data, and the release guard refuses every prod deployment until this exists | Token validation replacing `customer_auth_required` in `app/app.py`; then `scripts/release_guard.py prod` passes (401/403 without a valid token) |
| 2 | **Front Door Premium with WAF in front of the API; the App Service only reachable through Front Door** (Private Link origin, public access off) | Today the App Service has a public endpoint. A WAF adds OWASP rules, bot protection, rate limiting and DDoS absorption at the edge | `azurerm_cdn_frontdoor_*`, `public_network_access_enabled = false` on the web app |
| 3 | **Least-privilege database access**: run and verify the prepared separation. The code already makes an Entra *group* the admin and never makes the API identity a prod admin; `scripts/db/app-role.sql` gives the API only `SELECT`/`INSERT` | The script has not been run against a server yet, and dev still uses the API identity as admin | Run the script from inside the VNet, test the app with its limited role, then switch dev to the group too; later a migration job instead of a manual script |
| 4 | **Privileged access**: admin roles only through PIM (just-in-time, approval, time limit), Conditional Access with MFA, two break-glass accounts | High Azure roles can read data and logs and change retention. They must be rare, temporary and recorded | Entra configuration, partly Terraform (`azuread` provider) |
| 5 | **Network hygiene**: NSGs on both subnets, Azure Monitor Private Link Scope so telemetry no longer goes over the public endpoint, egress restricted | Defence in depth: the database is private, but the subnets themselves are not yet locked down | `azurerm_network_security_group`, `azurerm_monitor_private_link_scope` |
| 6 | **Microsoft Defender for Cloud** plans for App Service, open-source databases and Resource Manager, plus the Microsoft cloud security benchmark as a policy initiative | Gives continuous misconfiguration findings and threat detection instead of a point-in-time review | `azurerm_security_center_subscription_pricing`, policy set assignment |
| 7 | **Penetration test and threat model** of the hardened design | Regulators and the bank's own risk function expect independent evidence before go-live | Process, not code |

## Horizon 2: make it safe to run (≈ 1–3 months)

**Resilience: prove the numbers instead of claiming them**
- Run an automated restore drill on a schedule: a point-in-time restore into a scratch server, then a check that the data is there, with timings recorded. That turns "RPO ≤ 1 h by design" into evidence.
- Regional recovery, built and then timed against the 4-hour RTO (today only the database backup copy exists in North Europe):
  1. a secondary application deployment in North Europe from the same code, with its own network and names, created only during a drill or a real incident;
  2. the database geo-restored there (up to ~1 h data loss), or a cross-region read replica if the drill shows geo-restore is too slow;
  3. traffic failover with Front Door (already planned for the WAF in Horizon 1) or DNS;
  4. a runbook, including Terraform state that is reachable when West Europe is not (geo-redundant state storage);
  5. a timed exercise, repeated yearly, with the result recorded as evidence.
- After the first prod deploy, confirm the App Service plan really runs zone-redundant (`maximumNumberOfZones` > 1) and test a zone-down scenario.
- Use deployment slots for blue/green releases with automatic swap-back when the health check fails.
- Add autoscale rules on the App Service plan, and run a load test with Azure Load Testing before go-live.
- Optionally run Azure Chaos Studio experiments, such as a zone-down or database failover, in a pre-production environment.

**Audit and compliance**
- Keep tamper-proof audit logs, if Compliance requires it: a data export rule for the audit tables (`AzureActivity`, `LAQueryLogs`, `AppServiceAuditLogs`, `PGSQLServerLogs`, Entra) to a storage account with a locked time-based immutability (WORM) policy, owned by security. Then not even an Owner can shorten retention; today's delete lock and change alerts only protect and detect. Design: [logging-and-audit.md](logging-and-audit.md#5-protection-retention-requirement-vs-deletion-protection-vs-immutability).
- Collect Entra ID sign-in and audit logs (tenant-level diagnostic setting, set up by NovaBank's tenant admins) into the prod workspace or the SOC's workspace.
- SQL-level audit with the `pgaudit` extension, scoped to schema changes and access by admins, if Compliance needs to know which statements ran (connection logs only show who connected).
- Use Microsoft Sentinel on the same workspace for security monitoring and incident response, if NovaBank has no SOC tooling yet.
- Map controls to DORA (ICT risk management, incident reporting, register of information, exit strategy) and keep that evidence next to the code.
- Encrypt with customer-managed keys in Key Vault (Managed HSM if policy requires it) for the database and storage, if NovaBank's crypto policy asks for key ownership.

**Delivery and supply chain**
- Pin GitHub Actions to commit SHAs and add Dependabot for actions, Python packages and the Terraform provider.
- Add code scanning (CodeQL) and secret scanning with push protection.
- Make Checkov a hard gate once the existing findings are triaged and suppressions are documented.
- Protect remote Terraform state: storage with versioning, soft delete, a private endpoint, and access only for the pipeline identity.
- Add a database migration tool (e.g. Alembic or Flyway) in the pipeline, so schema changes are reviewed like infrastructure.
- Set GitHub environment protection rules for prod: required reviewers, a wait timer, and deploys only from `main` (the workflow already only deploys prod from `main`; see [pipeline-identity.md](pipeline-identity.md)).
- Create the prod pipeline identity with the roles in [pipeline-identity.md](pipeline-identity.md). The dev identity exists and the dev jobs run (4 Dec 2026).

**Platform foundation (6D: Develop → Deploy)**
- Build a light Azure landing zone: management groups, separate dev and prod subscriptions, and policies (allowed regions, tags, diagnostics, Defender) assigned at management-group level instead of per resource group.
- Add a hub-spoke network once a second workload or an on-premises connection appears: Azure Firewall for egress, and a VPN or ExpressRoute to the data centre for the migration.

## Horizon 3: extend and optimise (when the first workload is stable)

**More functionality**
- Use API Management as the front door for partner and internal APIs, with versioning, quotas and a developer portal.
- Move to Azure Container Apps when the API splits into several services. The database, logging and pipeline stay the same.
- Add Azure Cache for Redis or read replicas if read load grows.
- Use event-driven integration (Service Bus) for back-office processes instead of direct database access.

**AI, from helper to trusted teammate**
1. **Evaluation first:** a set of known-good and known-bad plans and log samples, with expected findings. The AI only gets more responsibility when it scores well on that set over time.
2. **Prompt-injection hardening:** plan and log content is untrusted input. Add Prompt Shields / content safety, and keep the model's output advisory unless the evaluation says otherwise.
3. **Private access** to Azure OpenAI: a private endpoint, local (key) auth disabled, and access only through the pipeline and on-call identities.
4. **Runbook-aware incident helper:** retrieval over NovaBank's own runbooks and past incidents, so the log summary also suggests the documented next step and drafts the incident ticket.
5. **Cost and usage tracking** per run, with a monthly cap.

**Cost (FinOps)**
- Buy reservations or a savings plan for the steady prod compute (App Service and PostgreSQL) once sizing is proven, typically one year first.
- Stop dev outside office hours: scale down or remove it on a schedule. It is rebuilt from code in minutes.
- Use cheaper log tiers: Basic or Auxiliary table plans for high-volume, low-value logs, and long-term (archive) retention beyond the interactive period, so the 12-month audit requirement doesn't mean 12 months of hot storage for everything.
- Hold a quarterly cost review against the budget alerts in the code. They are created once an environment has a notification recipient (`alert_email`); prod does not set one yet.

## What I would *not* do yet

- **Kubernetes (AKS):** too much platform for one API. Container Apps covers the next step.
- **Multi-region active-active or a warm standby region:** zone redundancy covers the likely failures for 99.9%. Whether geo-restore plus redeploy meets the 4-hour RTO for a region loss must first be measured; only if it does not is a standby region worth roughly double the cost and complexity.
- **Letting the AI block or approve changes** before it has proven itself on an evaluation set.
