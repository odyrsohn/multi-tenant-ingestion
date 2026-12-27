variable "aws_region" {
  description = "Deployment region"
  type        = string
  default     = "us-east-1"
}

variable "app_name" {
  description = "app:name default tag"
  type        = string
  default     = "llm-ingestion"
}

variable "project_name" {
  description = "app:projectName default tag"
  type        = string
  default     = "multi-tenant-ingestion"
}

variable "component" {
  description = "app:component default tag"
  type        = string
  default     = "ingestion-pipeline"
}

variable "team_name" {
  description = "app:teamName default tag"
  type        = string
  default     = "mlops-platform"
}

variable "env" {
  description = "app:env default tag (dev|staging|prod)"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.env)
    error_message = "env must be dev, staging or prod."
  }
}

variable "tenants" {
  description = "Tenant IDs receiving isolated data-lake prefixes and scoped IAM policies"
  type        = list(string)
  default     = ["acme", "globex"]
}


variable "enable_customer_managed_key" {
  description = "Encrypt the data lake with a dedicated KMS key ($1/month) instead of the free AWS-managed aws/s3 key. Unset = off in dev, on elsewhere."
  type        = bool
  default     = null
}

variable "queue_age_alarm_seconds" {
  description = "Alarm when the oldest ingestion message exceeds this age (worker stalled)"
  type        = number
  default     = 300
}

variable "queue_backlog_threshold" {
  description = "Alarm when visible ingestion messages stay above this for 15 minutes"
  type        = number
  default     = 1000
}

variable "dlq_growth_threshold" {
  description = "Alarm when the DLQ grows by more than this many messages in 5 minutes"
  type        = number
  default     = 10
}
