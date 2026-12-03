output "sqs_queue_url" {
  description = "Ingestion queue URL (SQS_QUEUE_URL for both services)"
  value       = aws_sqs_queue.ingestion.url
}

output "data_lake_bucket" {
  description = "Multi-tenant data lake bucket (DATA_LAKE_BUCKET for the worker)"
  value       = aws_s3_bucket.data_lake.bucket
}

output "tenant_policy_arns" {
  description = "Per-tenant scoped IAM policy ARNs"
  value       = { for k, p in aws_iam_policy.tenant_prefix : k => p.arn }
}

output "ops_alerts_topic_arn" {
  description = "SNS topic receiving queue-health alarm notifications"
  value       = data.aws_sns_topic.ops_alerts.arn
}

output "dashboards" {
  description = "CloudWatch dashboards (business/FinOps + technical ops)"
  value = {
    business = aws_cloudwatch_dashboard.business.dashboard_name
    ops      = aws_cloudwatch_dashboard.ops.dashboard_name
  }
}
