# Variable names are kept identical to iac/aws/variables.tf wherever the
# concept exists on both clouds, so tfvars and mental models transfer.
variable "location" {
  description = "Azure region (translation of aws_region)"
  type        = string
  default     = "eastus"
}

variable "app_name" {
  description = "app:name cost tag"
  type        = string
  default     = "llm-ingestion"
}

variable "project_name" {
  description = "app:projectName cost tag"
  type        = string
  default     = "multi-tenant-ingestion"
}

variable "component" {
  description = "app:component cost tag"
  type        = string
  default     = "ingestion-pipeline"
}

variable "team_name" {
  description = "app:teamName cost tag"
  type        = string
  default     = "mlops-platform"
}

variable "env" {
  description = "app:env cost tag (dev|staging|prod)"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.env)
    error_message = "env must be dev, staging or prod."
  }
}

variable "tenants" {
  description = "Tenant IDs receiving isolated data-lake prefixes"
  type        = list(string)
  default     = ["acme", "globex"]
}

variable "tenant_principal_ids" {
  description = "Optional map tenant_id => Entra principal (object) id; when set, an ABAC-scoped role assignment limits that principal to its own tenants/<id>/ blob prefix (translation of the per-tenant IAM prefix policies)"
  type        = map(string)
  default     = {}
}

variable "ops_alert_email" {
  description = "Email receiver for the ops Action Group (empty = no email receiver)"
  type        = string
  default     = ""
}

variable "queue_backlog_threshold" {
  description = "Alert when active Service Bus messages stay above this"
  type        = number
  default     = 1000
}

variable "dlq_growth_threshold" {
  description = "Alert when dead-lettered messages exceed this within the evaluation window"
  type        = number
  default     = 10
}

variable "monthly_budget_amount" {
  description = "Resource-group consumption budget (USD) feeding the business dashboard"
  type        = number
  default     = 100
}
