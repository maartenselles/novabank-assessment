output "resource_group_name" {
  value = azurerm_resource_group.main.name
}

output "web_app_name" {
  value = azurerm_linux_web_app.api.name
}

output "api_identity_principal_id" {
  description = "Object ID of the API's managed identity, input for scripts/db/app-role.sql."
  value       = azurerm_linux_web_app.api.identity[0].principal_id
}

output "web_app_url" {
  value = "https://${azurerm_linux_web_app.api.default_hostname}"
}

output "postgres_geo_backup_region" {
  description = "Region holding the geo-redundant backup copy (null when disabled)."
  value       = var.pg_geo_redundant_backup ? local.paired_region : null
}

output "postgres_fqdn" {
  description = "Private FQDN - only resolvable from inside the VNet."
  value       = azurerm_postgresql_flexible_server.main.fqdn
}

output "log_analytics_workspace_id" {
  description = "Workspace (customer) ID used for KQL queries, e.g. by ai/log_insights.py."
  value       = azurerm_log_analytics_workspace.main.workspace_id
}

output "log_analytics_workspace_resource_id" {
  description = "Full ARM ID, for ai/log_insights.py --workspace-resource-id."
  value       = azurerm_log_analytics_workspace.main.id
}

output "application_insights_name" {
  value = azurerm_application_insights.main.name
}
