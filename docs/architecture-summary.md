# NovaBank – First step to the cloud

**Management summary** · Maarten Selles · December 2026

## 1. Business context & objectives

NovaBank runs its customer portal on a single on‑premises VM with a PostgreSQL database, log files on disk and one shared environment. That means a single point of failure, no reliable audit trail and no safe way to test changes. As a regulated EU bank (DORA, EBA outsourcing guidelines, supervision by the national regulator), NovaBank needs a cloud start that is **low‑risk, auditable and defensible**, not a large platform programme.

Status labels: **Implemented** = deployed and tested in dev · **Configured** = in the prod code, not deployed or tested · **Planned** = next steps · **PoC limit** = deliberately out of scope.

| Objective | How we approach it | Status |
|---|---|---|
| Separate **dev** and **prod**, no click‑ops | One Terraform codebase, one settings file per environment. Separate resource groups, networks and state files, in one subscription | Implemented (dev). Separate subscriptions: Planned |
| Availability ≥ 99.9&#160;% | Prod: 2 API instances spread over availability zones + zone‑redundant database. Microsoft SLAs 99.95 % × 99.99 % ≈ 99.94 %: a calculation, not a measured portal availability | Configured |
| RPO ≤ 1 h | Zone failure: no data loss. Restore to a point in time: up to ~5 min lost. Region loss: geo‑restore, up to ~1 h lost (Microsoft's figures, no margin) | Configured, not tested |
| RTO ≤ 4 h | Zone failure: automatic failover. Region loss: the database can be restored, but the PoC has no second region for the application (section 3) | Zone: Configured. Region: PoC limit |
| Logs ≥ 12 months, restricted access | One workspace per environment for all app, database and Azure logs; 365 days in prod (code refuses less); read access through Entra reader groups on the workspace; queries logged; delete lock and alerts on audit changes. Not immutable (WORM) | Dev: Implemented (30 days). Prod: Configured, not deployed; reader group still to supply, access not yet verified |
| Data in the EU | Azure Policy allows only the approved EU regions, the same list Terraform checks. `global` only for six named resource types (DNS, alerting) | Region policy: Implemented (dev). `global` rule: Configured |

The business objectives apply to the whole customer portal. The PoC shows the building blocks; it does not yet prove the objectives end to end.

**Stakeholders:** CTO (risk, cost, speed), Head of Engineering (delivery, ways of working), CISO and Compliance (DORA, audit, residency), Operations (incident response) and, indirectly, the regulator.

## 2. Proposed direction

**Azure, managed services, everything as code.** NovaBank keeps its application and database engine and hands patching, backups, failover and TLS to Azure. It is the smallest change that removes the current risks. Private database connectivity, HTTPS-only API; the API stays publicly reachable for synthetic-data testing, and production deployment is blocked until authentication and authorisation exist.

```mermaid
flowchart LR
  user(["Customers"]) -->|"HTTPS"| app
  subgraph env["Azure, EU region: same design for dev and prod"]
    app["API on App Service<br/>dev 1 instance, prod 2 across zones"] -->|"private network,<br/>no passwords"| db[("PostgreSQL<br/>prod: zone-redundant")]
    app -.->|"telemetry"| logs[("Log Analytics workspace<br/>one per environment, prod: 365 days")]
    db -.->|"logs"| logs
    act["Azure activity log"] -.-> logs
  end
  git["Git + pipeline<br/>plan, review, approve"] ==>|"Terraform"| env
  db -.->|"backup copy (prod)"| dr[("Paired EU region<br/>backup only")]
```

**What the PoC proves.** Dev was deployed from code and tested (24 Nov): API, private database with passwordless sign‑in, logging. Later hardening and prod (same code, other settings) are tested offline only, not deployed.

**Environment boundary.** Dev and prod are separate resource groups, networks and Terraform state files in one subscription. For production, separate subscriptions under a small landing zone are the recommended boundary (access, policy, cost), subject to NovaBank's own setup.

**Link to CloudNation's [6D model](https://www.cloudnation.nl/en/inspiration/blogs/moving-to-the-cloud-how-to-structure-a-successful-migration).** This proposal covers *Discover*, *Define* and *Design* and delivers a first slice of *Develop*. Section 7 continues into *Deploy* and *Delivery*.

## 3. Recovery: what is covered and what is not

| Event | Mechanism | Data lost (RPO) | Recovery time | In the PoC |
|---|---|---|---|---|
| Zone outage | Zone‑redundant database standby + API instances in two zones | None (synchronous) | Database failover typically 1–2 min, automatic | Configured (prod) |
| Bad change or deletion | Point‑in‑time restore to a new server (35 days back) | Up to ~5 min | Minutes to hours, by size | Configured, not tested |
| Region outage | Geo‑restore of the backup copy in North Europe | Up to ~1 h | Hours, not measured | Database backup only |
| Region outage, faster | Cross‑region read replica, promoted by hand | Seconds to minutes | Minutes for the database | Not used (second server's cost) |

Figures are Microsoft's documented expectations, not our measurements. **Full regional recovery is a deliberate scope boundary.** It needs: a secondary application deployment in the paired region (same code, own network), the database geo‑restored or replicated there, DNS or traffic failover (e.g. Front Door), a runbook (including Terraform state that is reachable when the primary region is not), and a timed exercise against the 4‑hour target. We do not build a standby region now: the exercise shows whether geo‑restore plus redeploy meets 4 hours before NovaBank pays for one.

## 4. Key decisions & trade‑offs

| Decision | Why | What we accept |
|---|---|---|
| **Azure** | Fits the Microsoft identity platform; mature EU regions and financial‑services compliance | AWS would work equally well; skills and identity decide |
| **App Service**, not containers | Smallest step from "API on a VM"; patching, TLS, health checks and scaling included | Less flexible. Container Apps is the next step if services multiply; Kubernetes is over‑engineering now |
| **PostgreSQL Flexible Server** | Same engine, so low migration risk; backups and failover are managed | High availability doubles database compute cost in prod; dev runs without it |
| **One region, zone‑redundant** | Covers the most likely failures for the 99.9 % target at about half the cost of two regions | A region outage means hours of recovery, still to be measured |
| **Private database, no passwords** | No internet endpoint and no secrets to leak or rotate, so no Key Vault yet | Engineers need network access to query it directly |
| **One log workspace per environment, 365 days in prod** | One place per environment for app, database, platform and change logs; dev readers and dev cost caps never touch prod logs | Cost grows with log volume; cross‑environment searches need read rights on both |
| **Terraform** | Reviewable plans and portable skills, avoids lock‑in to one tool vendor | State must be stored and protected; Bicep has no state |
| **AI advises, rules decide** | The AI review explains risks in plain language; fixed rules block, a person releases prod | AI output varies, so it never blocks or approves |

**Indicative cost per month** (Azure list prices West Europe, 24 Nov 2026, excl. VAT; storage and log volume estimated). Zone redundancy adds no charge on top of the 2 prod instances.

| | Dev | Prod |
|---|---|---|
| API (App Service) | B1: €12 | 2 × P0v3: €117 |
| Database | B1ms + 32 GB: ≈ €17 | 2 vCores with standby + backups: ≈ €295 |
| Logging | ≈ €0–5 (daily cap) | ≈ €15–50 |
| **Total** | **≈ €30–35** | **≈ €430–465** |

## 5. Assumptions & risks

**Key assumptions** (full list in [assumptions.md](assumptions.md)): the API is stateless and runs on Linux; the database is under 50 GB and allows a short migration window; NovaBank has an Entra ID tenant; no hard on‑premises dependencies in this step.

| Risk | Mitigation |
|---|---|
| Cloud outsourcing not assessed or registered in time (DORA) → go‑live blocked | Involve Compliance from day one; register the outsourcing; document the exit strategy |
| The PoC API has no user login → not fit for real data | Synthetic data only; customer endpoints are off outside dev and a release guard refuses prod deployments. Customer sign‑in and a web application firewall come before go‑live |
| Region outage → portal down for hours; regional RTO unproven | Backup copy in North Europe; runbook and timed exercise before go‑live; a standby region only if the exercise misses 4 hours |
| PoC shortcut: the API identity is database admin (dev) | Prod: an Entra group is admin, never the API identity; the API's least‑privilege role script is ready but not yet run |
| High‑privilege Azure roles can read logs or shorten retention; a delete lock is not immutable | Few, time‑limited (PIM) admin roles; alerts on audit changes; immutable export of audit tables if Compliance requires it |
| Region capacity, quota or zone support (seen in the PoC sandbox) | Confirm early; the code checks for zones, and zone support of the App Service plan is verified after the first deploy |
| Cloud skills and cost creep | Pairing with CloudNation engineers; budget and alert e‑mails (need a recipient per environment); quarterly cost review |

## 6. Scope of this PoC

**Auditability:** changes go through Git and a reviewed plan; Azure changes, log queries and database connections are logged; audit-trail changes raise an alert. **Not in scope, by choice:** customer sign‑in, WAF, an application standby region, a tested restore and separate subscriptions. Full capability table: [README](../README.md#scope-implemented-tested-remaining).

## 7. Recommended next steps

1. **Foundation** (2–3 weeks): separate dev and prod subscriptions, central policies, admin access model.
2. **Harden prod:** customer sign‑in, web application firewall, least‑privilege database role.
3. **Migrate** (*Deploy*): database trial run, cut‑over and rollback plan, restore and regional recovery exercise against RPO and RTO.
4. **Operate** (*Delivery*): alert tuning, cost reviews, security monitoring (Sentinel) if required.

The detailed hardening and extension plan, including what I would deliberately *not* do yet, is in [roadmap.md](roadmap.md).
