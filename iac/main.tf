locals {
  name = "${var.workload}-${var.environment}"

  # Region pair = where geo-redundant PostgreSQL backups are stored.
  eu_region_pairs = {
    westeurope         = "northeurope"
    northeurope        = "westeurope"
    swedencentral      = "swedensouth"
    germanywestcentral = "germanynorth"
    francecentral      = "francesouth"
  }
  approved_eu_regions = distinct(concat(keys(local.eu_region_pairs), values(local.eu_region_pairs)))
  paired_region       = lookup(local.eu_region_pairs, var.location, null)

  suffix = substr(md5("${data.azurerm_client_config.current.subscription_id}-${local.name}"), 0, 5)

  tags = {
    workload            = var.workload
    environment         = var.environment
    owner               = var.owner
    cost-center         = var.cost_center
    data-classification = var.environment == "prod" ? "confidential" : "internal"
    managed-by          = "terraform"
  }
}

resource "azurerm_resource_group" "main" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}

############################################
# Guardrails (Azure Policy on the RG)
############################################

# The built-in definition skips 'global' resources; the next policy restricts those.
resource "azurerm_resource_group_policy_assignment" "allowed_locations" {
  name                 = "allowed-locations"
  display_name         = "NovaBank - EU data residency (allowed locations)"
  resource_group_id    = azurerm_resource_group.main.id
  policy_definition_id = "/providers/Microsoft.Authorization/policyDefinitions/e56962a6-4747-49cd-b67b-bf8b01975c4c"

  parameters = jsonencode({
    listOfAllowedLocations = { value = var.allowed_locations }
  })
}

resource "azurerm_policy_definition" "global_types" {
  name         = "${local.name}-allowed-global-types"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "NovaBank (${var.environment}) - only approved resource types may use location 'global'"
  description  = "Complements 'Allowed locations', which skips global resources. Each allowed type is documented in docs/assumptions.md."
  metadata     = jsonencode({ category = "General" })

  parameters = jsonencode({
    allowedGlobalTypes = {
      type     = "Array"
      metadata = { displayName = "Resource types allowed in location 'global'" }
    }
  })

  policy_rule = jsonencode({
    if = {
      allOf = [
        { field = "location", equals = "global" },
        { field = "type", notIn = "[parameters('allowedGlobalTypes')]" },
      ]
    }
    then = { effect = "deny" }
  })
}

resource "azurerm_resource_group_policy_assignment" "allowed_global_types" {
  name                 = "allowed-global-types"
  display_name         = "NovaBank - only approved resource types in location 'global'"
  resource_group_id    = azurerm_resource_group.main.id
  policy_definition_id = azurerm_policy_definition.global_types.id

  parameters = jsonencode({
    allowedGlobalTypes = { value = var.allowed_global_resource_types }
  })
}

data "azurerm_location" "main" {
  location = var.location
}

resource "azurerm_resource_group_policy_assignment" "require_tag" {
  for_each = toset(["environment", "cost-center"])

  name                 = "require-tag-${each.key}"
  display_name         = "NovaBank - require tag '${each.key}'"
  resource_group_id    = azurerm_resource_group.main.id
  policy_definition_id = "/providers/Microsoft.Authorization/policyDefinitions/871b6d14-10aa-478d-b590-94f262ecfa99"

  parameters = jsonencode({
    tagName = { value = each.key }
  })
}

############################################
# Cost awareness
############################################

resource "azurerm_consumption_budget_resource_group" "main" {
  count = var.alert_email == "" ? 0 : 1

  name              = "budget-${local.name}"
  resource_group_id = azurerm_resource_group.main.id
  amount            = var.monthly_budget_eur
  time_grain        = "Monthly"

  time_period {
    start_date = formatdate("YYYY-MM-01'T'00:00:00Z", timestamp())
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    threshold_type = "Forecasted"
    contact_emails = [var.alert_email]
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThan"
    contact_emails = [var.alert_email]
  }

  lifecycle {
    ignore_changes = [time_period]
  }
}
