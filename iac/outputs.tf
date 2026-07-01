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
