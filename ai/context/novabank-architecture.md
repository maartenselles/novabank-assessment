# NovaBank target architecture (context fed to the AI reviewer)

Customer portal API for a regulated EU bank. Same Terraform code for dev and prod.

- **Compute:** Azure App Service (Linux, Python), HTTPS only, TLS >= 1.2, managed identity.
  Prod: Premium plan, >= 2 instances, zone-redundant (zone_balancing_enabled).
- **Database:** Azure Database for PostgreSQL Flexible Server, private access only
  (VNet-integrated, private DNS), Entra ID authentication only (no passwords).
  Prod: zone-redundant HA, 35-day backup retention, geo-redundant backup to the paired EU region.
- **Logging:** one Log Analytics workspace per environment with workspace-based Application
  Insights; diagnostic settings for every resource; subscription Activity Log; prod 365 days.
- **Governance:** Azure Policy for allowed EU regions and required tags; CanNotDelete locks in prod.
- **Targets:** availability 99.9 %, RPO <= 1 h, RTO <= 4 h (prod). Dev is cheaper by design.
- **Data:** customer data is confidential; the PoC only holds synthetic data.
