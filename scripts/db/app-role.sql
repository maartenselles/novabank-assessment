-- Least-privilege database role for the API's managed identity.
--
-- Run ONCE per environment, after Terraform has made an Entra GROUP the PostgreSQL admin
-- (pg_admin_group_object_id / pg_admin_group_name). Run it as a member of that group, from the
-- repository root on a host that can reach the private server (inside or peered to the VNet,
-- e.g. a jump host or a VNet-connected Cloud Shell). It cannot run from CI: the server has no
-- public endpoint.
--
--   export PGPASSWORD="$(az account get-access-token --resource-type oss-rdbms --query accessToken -o tsv)"
--   psql "host=<postgres_fqdn> dbname=postgres user=<admin group name> sslmode=require" \
--        -v app_role=<web_app_name> -v app_oid=<api_identity_principal_id> \
--        -f scripts/db/app-role.sql
--
-- The three values are Terraform outputs (postgres_fqdn, web_app_name, api_identity_principal_id).
-- Status: written for this PoC, NOT yet executed against a server.

\set ON_ERROR_STOP on

-- 1. Map the managed identity to a database role. Not an admin: it cannot create roles or
--    databases. Skipped if the role already exists, so the script can be re-run.
SELECT pgaadauth_create_principal_with_oid(:'app_role', :'app_oid', 'service', false, false)
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'app_role');

\connect portal

-- 2. Schema changes are made by the admin group (later: a migration job), not by the app.
\i app/schema.sql

-- 3. The API may read and add customers, nothing else: no UPDATE, DELETE, DDL or other tables.
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CONNECT ON DATABASE portal TO :"app_role";
GRANT USAGE ON SCHEMA public TO :"app_role";
GRANT SELECT, INSERT ON TABLE customers TO :"app_role";
