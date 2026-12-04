# NovaBank cloud guardrails (context fed to the AI reviewer)

NovaBank is a regulated EU digital bank (financial services; DORA, EBA outsourcing
guidelines, DNB supervision). The reviewer checks infrastructure changes against:

1. **Data residency** – all resources in EU regions only (westeurope, northeurope,
   swedencentral, germanywestcentral, francecentral, plus their pairs) and only the
   regions in allowed_locations. "global" only for Private DNS zones and links,
   action groups, metric alerts, activity log alerts and smart detector alert rules.
2. **No public data endpoints** – databases, storage, key vaults must not be
   reachable from the internet (public_network_access disabled, private access
   or VNet integration). The customer-facing API itself may be public, HTTPS only.
3. **No shared secrets** – prefer managed identities and Entra ID auth. Password
   auth, access keys, basic auth publishing and connection strings with secrets
   are findings.
4. **Encryption in transit** – TLS 1.2 minimum, HTTPS only.
5. **Central logging** – every resource that supports it must have a diagnostic
   setting to the central Log Analytics workspace.
6. **Audit retention** – production logs retained >= 365 days in total; access
   to logs restricted via RBAC (workspace permissions required, Entra reader
   groups); deletion protected (locks). A lock is not immutable retention.
7. **Resilience (prod)** – targets: availability 99.9%, RPO <= 1h, RTO <= 4h.
   Expect >= 2 app instances, database HA, backups >= 7 days (prod: geo-redundant).
8. **Tagging** – required tags: environment, owner, cost-center, workload,
   data-classification, managed-by.
9. **Cost** – SKUs should match the environment: no premium/HA SKUs in dev without
   a reason; daily log caps in dev.

Dev may intentionally deviate on 7 and 9 (cheaper, no HA). Do not flag those
as high severity in dev; mention them as "accepted for dev" at most.
