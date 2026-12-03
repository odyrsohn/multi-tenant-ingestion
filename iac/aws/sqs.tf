# Ingestion queue with DLQ redrive: poison messages (malformed payloads) are
# parked after 5 delivery attempts instead of blocking the worker.
resource "aws_sqs_queue" "ingestion_dlq" {
  name                      = "${var.app_name}-${var.env}-ingestion-dlq"
  message_retention_seconds = 1209600 # 14 days for forensic review
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "ingestion" {
  name                       = "${var.app_name}-${var.env}-ingestion"
  visibility_timeout_seconds = 120 # > worker max processing time
  message_retention_seconds  = 345600
  receive_wait_time_seconds  = 20 # long polling: fewer empty receives, lower cost
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.ingestion_dlq.arn
    maxReceiveCount     = 5
  })
}

resource "aws_cloudwatch_metric_alarm" "dlq_not_empty" {
  alarm_name          = "${var.app_name}-${var.env}-dlq-not-empty"
  alarm_description   = "Poison messages parked in ingestion DLQ"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    QueueName = aws_sqs_queue.ingestion_dlq.name
  }

  alarm_actions = [data.aws_sns_topic.ops_alerts.arn]
  ok_actions    = [data.aws_sns_topic.ops_alerts.arn]
}
