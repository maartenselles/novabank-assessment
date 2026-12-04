############################################
# General
############################################

variable "workload" {
  description = "Short workload name used in resource names."
  type        = string
  default     = "novabank"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,11}$", var.workload))
    error_message = "workload must be 3-12 lowercase letters or digits, starting with a letter."
  }
}

variable "environment" {
  description = "Deployment environment."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be 'dev' or 'prod'."
  }
}

variable "location" {
  description = "Primary Azure region. Must be one of allowed_locations."
  type        = string
  default     = "westeurope"

  validation {
    condition     = contains(var.allowed_locations, var.location)
    error_message = "location must be one of allowed_locations, so Terraform and Azure Policy enforce the same regions."
  }
}

variable "allowed_locations" {
  description = "The approved regions for this environment: primary + recovery region. Single source for Terraform validation AND the Azure Policy 'Allowed locations' assignment."
  type        = list(string)
  default     = ["westeurope", "northeurope"]

  validation {
    condition     = length(var.allowed_locations) > 0 && alltrue([for l in var.allowed_locations : contains(local.approved_eu_regions, l)])
    error_message = "allowed_locations may only contain approved EU regions (see local.eu_region_pairs in main.tf). 'global' is not a region: global resource types are handled by a separate policy."
  }
}

variable "allowed_global_resource_types" {
  description = "Resource types that may use the 'global' location. Each one is listed on purpose; see docs/assumptions.md for why each holds no customer data."
  type        = list(string)
  default = [
    "Microsoft.Network/privateDnsZones",                     # private DNS for the database (record = private IP)
    "Microsoft.Network/privateDnsZones/virtualNetworkLinks", # link of that zone to the VNet
    "Microsoft.Insights/actionGroups",                       # alert routing (on-call e-mail address)
    "Microsoft.Insights/metricAlerts",                       # metric alert rules
    "Microsoft.AlertsManagement/smartDetectorAlertRules",    # rule Application Insights may create itself
    "Microsoft.Insights/activityLogAlerts",                  # audit-tampering alert rules (monitoring.tf)
  ]
}

variable "owner" {
  description = "Owning team, used for tagging."
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center, used for tagging and cost reporting."
  type        = string
  default     = "novabank-digital"
}

variable "alert_email" {
  description = "Email address for alerts and budget notifications. Empty = no email receivers / no budget."
  type        = string
  default     = ""
}

variable "monthly_budget_eur" {
  description = "Monthly budget for the resource group (only created when alert_email is set)."
  type        = number
  default     = 100
}

variable "enable_delete_locks" {
  description = "Put CanNotDelete locks on the log workspace and database (recommended for prod)."
  type        = bool
  default     = false
}

variable "enable_subscription_activity_log" {
  description = "Send the subscription Activity Log (who changed what) to the workspace. Disable in shared subscriptions."
  type        = bool
  default     = true
}

############################################
# Network
############################################

variable "address_space" {
  description = "VNet address space."
  type        = string
  default     = "10.10.0.0/16"
}

############################################
# App Service
############################################

variable "app_service_sku" {
  description = "App Service plan SKU."
  type        = string
  default     = "B1"
}

variable "app_worker_count" {
  description = "Number of App Service instances."
  type        = number
  default     = 1
}

variable "app_zone_redundant" {
  description = "Spread the App Service plan's instances over availability zones (zone_balancing_enabled). Needs Premium v2/v3/v4, >= 2 instances and a region with zones."
  type        = bool
  default     = false

  validation {
    condition     = !var.app_zone_redundant || (can(regex("^P[0-9]+m?v[234]$", var.app_service_sku)) && var.app_worker_count >= 2)
    error_message = "App Service zone redundancy needs a Premium v2/v3/v4 SKU (e.g. P0v3) and app_worker_count >= 2."
  }

  validation {
    condition     = var.environment != "prod" || var.app_zone_redundant
    error_message = "prod must set app_zone_redundant = true (availability target 99.9%)."
  }
}

############################################
# PostgreSQL
############################################

variable "pg_sku" {
  description = "PostgreSQL Flexible Server SKU."
  type        = string
  default     = "B_Standard_B1ms"
}

variable "pg_version" {
  description = "PostgreSQL major version."
  type        = string
  default     = "16"
}

variable "pg_storage_mb" {
  description = "PostgreSQL storage size in MB."
  type        = number
  default     = 32768
}

variable "pg_backup_retention_days" {
  description = "Point-in-time-restore window in days (7-35)."
  type        = number
  default     = 7
}

variable "pg_geo_redundant_backup" {
  description = "Copy backups to the Azure paired region (West Europe -> North Europe). Can only be set when the server is created."
  type        = bool
  default     = false

  validation {
    condition     = var.environment != "prod" || var.pg_geo_redundant_backup
    error_message = "prod must enable geo-redundant backup (it cannot be added after the server exists)."
  }
}

variable "pg_high_availability" {
  description = "Zone-redundant HA standby (requires General Purpose or Memory Optimized; not Burstable)."
  type        = bool
  default     = false

  validation {
    condition     = !var.pg_high_availability || !startswith(var.pg_sku, "B_")
    error_message = "Zone-redundant HA is not available on the Burstable tier (B_*). Use GP_* or MO_*."
  }

  validation {
    condition     = var.environment != "prod" || var.pg_high_availability
    error_message = "prod must set pg_high_availability = true (availability target 99.9%)."
  }
}

variable "pg_admin_group_object_id" {
  description = "Object ID of the Entra group that administers PostgreSQL. Empty: dev uses the app identity as admin (PoC shortcut), prod gets no admin. Pass via TF_VAR_/pipeline variable; never commit IDs."
  type        = string
  default     = ""

  validation {
    condition     = var.pg_admin_group_object_id == "" || can(regex("^[0-9a-fA-F-]{36}$", var.pg_admin_group_object_id))
    error_message = "pg_admin_group_object_id must be an Entra object ID (GUID) or empty."
  }
}

variable "pg_admin_group_name" {
  description = "Display name of the Entra group in pg_admin_group_object_id (required when that is set)."
  type        = string
  default     = ""

  validation {
    condition     = (var.pg_admin_group_object_id == "") == (var.pg_admin_group_name == "")
    error_message = "Set pg_admin_group_object_id and pg_admin_group_name together, or neither."
  }
}

############################################
# Logging
############################################

variable "log_retention_days" {
  description = "Retention of the central log workspace. 365 in prod (audit: >= 12 months)."
  type        = number
  default     = 30

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730 (interactive retention range of a Log Analytics table)."
  }

  validation {
    condition     = var.environment != "prod" || var.log_retention_days >= 365
    error_message = "prod must retain logs for at least 365 days (audit requirement)."
  }
}

variable "log_daily_cap_gb" {
  description = "Daily ingestion cap in GB (-1 = unlimited). Protects dev against runaway cost."
  type        = number
  default     = -1
}

variable "log_reader_group_object_ids" {
  description = "Object IDs of Entra groups that may read (query) the workspace: 'Log Analytics Reader' on the workspace only. Supplied per environment via TF_VAR_log_reader_group_object_ids or the GitHub Environment variable LOG_READER_GROUP_OBJECT_IDS (a JSON list), never committed. Required for a prod apply: the plan warns, scripts/prod_apply_guard.py refuses the apply."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for id in var.log_reader_group_object_ids : can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", id))])
    error_message = "log_reader_group_object_ids must contain Entra group object IDs (GUIDs)."
  }
}
