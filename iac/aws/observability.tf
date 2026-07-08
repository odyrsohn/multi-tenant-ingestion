# Observability: ops alert routing (SNS), queue-health alarms, service log
# metric filters, and two CloudWatch dashboards — one for the business/FinOps
# view, one for technical pipeline health.

# --- alert routing -----------------------------------------------------------
resource "aws_sns_topic" "ops_alerts" {
  name = "${var.app_name}-${var.env}-ops-alerts"
}

resource "aws_sns_topic_subscription" "ops_email" {
  count = var.ops_alert_email != "" ? 1 : 0

  topic_arn = aws_sns_topic.ops_alerts.arn
  protocol  = "email"
  endpoint  = var.ops_alert_email
}

# --- service log groups + metric filters -------------------------------------
resource "aws_cloudwatch_log_group" "ingestion" {
  name              = "/ecs/${var.app_name}-${var.env}/ingestion"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "worker" {
  name              = "/ecs/${var.app_name}-${var.env}/worker"
  retention_in_days = 30
}

# 429s emitted by the API (structured slog warn "tenant_throttled").
# Event name is a compatibility contract — see .plan/standardized-logging.md.
resource "aws_cloudwatch_log_metric_filter" "throttled" {
  name           = "${var.app_name}-${var.env}-throttled-requests"
  log_group_name = aws_cloudwatch_log_group.ingestion.name
  pattern        = "{ $.msg = \"tenant_throttled\" }"

  metric_transformation {
    name      = "ThrottledRequests"
    namespace = "Ingestion/${var.env}"
    value     = "1"
  }
}

# Records where the worker actually masked PII spans ("record_redacted").
resource "aws_cloudwatch_log_metric_filter" "redacted" {
  name           = "${var.app_name}-${var.env}-redacted-records"
  log_group_name = aws_cloudwatch_log_group.worker.name
  pattern        = "{ $.msg = \"record_redacted\" }"

  metric_transformation {
    name      = "RedactedRecords"
    namespace = "Ingestion/${var.env}"
    value     = "1"
  }
}

# Poison messages the worker could not process (feeds the same "audit trail"
# the on-call by-tenant query relies on for outage correlation).
resource "aws_cloudwatch_log_metric_filter" "unprocessable" {
  name           = "${var.app_name}-${var.env}-unprocessable-records"
  log_group_name = aws_cloudwatch_log_group.worker.name
  pattern        = "{ $.msg = \"record_unprocessable\" }"

  metric_transformation {
    name      = "UnprocessableRecords"
    namespace = "Ingestion/${var.env}"
    value     = "1"
  }
}

# --- queue-health alarms ------------------------------------------------------
# Worker stalled or falling behind: the oldest message is aging out.
resource "aws_cloudwatch_metric_alarm" "queue_message_age" {
  alarm_name          = "${var.app_name}-${var.env}-queue-message-age"
  alarm_description   = "Oldest ingestion message exceeds ${var.queue_age_alarm_seconds}s — worker stalled or under-scaled"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateAgeOfOldestMessage"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.queue_age_alarm_seconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    QueueName = aws_sqs_queue.ingestion.name
  }

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# Sustained backlog: consumers are not keeping up with producers.
resource "aws_cloudwatch_metric_alarm" "queue_backlog" {
  alarm_name          = "${var.app_name}-${var.env}-queue-backlog"
  alarm_description   = "Ingestion backlog above ${var.queue_backlog_threshold} messages for 15 minutes"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 3
  threshold           = var.queue_backlog_threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    QueueName = aws_sqs_queue.ingestion.name
  }

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# DLQ actively rising: ongoing poisoning, not a parked one-off.
# (dlq_not_empty in sqs.tf catches ANY parked message; this one detects growth.)
resource "aws_cloudwatch_metric_alarm" "dlq_rising" {
  alarm_name          = "${var.app_name}-${var.env}-dlq-rising"
  alarm_description   = "DLQ grew by more than ${var.dlq_growth_threshold} messages in 5 minutes — active poisoning"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = var.dlq_growth_threshold
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "growth"
    expression  = "RATE(dlq) * PERIOD(dlq)"
    label       = "DLQ growth per 5 min"
    return_data = true
  }

  metric_query {
    id = "dlq"

    metric {
      namespace   = "AWS/SQS"
      metric_name = "ApproximateNumberOfMessagesVisible"
      period      = 300
      stat        = "Maximum"

      dimensions = {
        QueueName = aws_sqs_queue.ingestion_dlq.name
      }
    }
  }

  alarm_actions = [aws_sns_topic.ops_alerts.arn]
  ok_actions    = [aws_sns_topic.ops_alerts.arn]
}

# --- technical health dashboard -----------------------------------------------
resource "aws_cloudwatch_dashboard" "ops" {
  dashboard_name = "${var.app_name}-${var.env}-ops"

  dashboard_body = jsonencode({
    widgets = [
      {
        type       = "text", x = 0, y = 0, width = 24, height = 1
        properties = { markdown = "## Ingestion pipeline health — ${var.env}" }
      },
      {
        type = "metric", x = 0, y = 1, width = 12, height = 6
        properties = {
          title  = "Queue depth & oldest message age"
          region = var.aws_region
          period = 300
          metrics = [
            ["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", aws_sqs_queue.ingestion.name, { stat = "Maximum" }],
            ["AWS/SQS", "ApproximateAgeOfOldestMessage", "QueueName", aws_sqs_queue.ingestion.name, { stat = "Maximum", yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 1, width = 12, height = 6
        properties = {
          title  = "Throughput: sent vs received vs deleted"
          region = var.aws_region
          period = 300
          stat   = "Sum"
          metrics = [
            ["AWS/SQS", "NumberOfMessagesSent", "QueueName", aws_sqs_queue.ingestion.name],
            ["AWS/SQS", "NumberOfMessagesReceived", "QueueName", aws_sqs_queue.ingestion.name],
            ["AWS/SQS", "NumberOfMessagesDeleted", "QueueName", aws_sqs_queue.ingestion.name],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 7, width = 8, height = 6
        properties = {
          title  = "DLQ depth (poison messages)"
          region = var.aws_region
          period = 300
          stat   = "Maximum"
          metrics = [
            ["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", aws_sqs_queue.ingestion_dlq.name],
          ]
        }
      },
      {
        type = "metric", x = 8, y = 7, width = 8, height = 6
        properties = {
          title  = "Throttled requests (429s)"
          region = var.aws_region
          period = 300
          stat   = "Sum"
          metrics = [
            ["Ingestion/${var.env}", "ThrottledRequests"],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 7, width = 8, height = 6
        properties = {
          title  = "Records with PII redacted"
          region = var.aws_region
          period = 300
          stat   = "Sum"
          metrics = [
            ["Ingestion/${var.env}", "RedactedRecords"],
          ]
        }
      },
      {
        type = "alarm", x = 0, y = 13, width = 24, height = 3
        properties = {
          title = "Pipeline alarms"
          alarms = [
            aws_cloudwatch_metric_alarm.queue_message_age.arn,
            aws_cloudwatch_metric_alarm.queue_backlog.arn,
            aws_cloudwatch_metric_alarm.dlq_rising.arn,
            aws_cloudwatch_metric_alarm.dlq_not_empty.arn,
          ]
        }
      },
    ]
  })
}

# --- business / FinOps dashboard -----------------------------------------------
# Note: AWS/Billing metrics live in us-east-1 (this stack's region) and
# require "Receive Billing Alerts" to be enabled once in the account.
# Tag-level cost splits (app:*) live in Cost Explorer — linked below.
resource "aws_cloudwatch_dashboard" "business" {
  dashboard_name = "${var.app_name}-${var.env}-business"

  dashboard_body = jsonencode({
    widgets = [
      {
        type = "text", x = 0, y = 0, width = 24, height = 2
        properties = {
          markdown = "## Ingestion pipeline — cost & volume (${var.env})\nTag-level breakdown (`app:projectName = ${var.project_name}`): [Cost Explorer](https://console.aws.amazon.com/cost-management/home#/cost-explorer?chartStyle=STACK&groupBy=TagKeyValue:app:component) · policy: `docs/finops-policy.md`"
        }
      },
      {
        type = "metric", x = 0, y = 2, width = 12, height = 6
        properties = {
          title  = "Estimated AWS charges (account, USD)"
          region = "us-east-1"
          period = 21600
          stat   = "Maximum"
          metrics = [
            ["AWS/Billing", "EstimatedCharges", "Currency", "USD", { label = "Total" }],
            ["AWS/Billing", "EstimatedCharges", "ServiceName", "AmazonS3", "Currency", "USD"],
            ["AWS/Billing", "EstimatedCharges", "ServiceName", "AWSQueueService", "Currency", "USD"],
            ["AWS/Billing", "EstimatedCharges", "ServiceName", "AmazonECS", "Currency", "USD"],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 2, width = 12, height = 6
        properties = {
          title  = "Ingested volume (billable SQS sends/day)"
          region = var.aws_region
          period = 86400
          stat   = "Sum"
          metrics = [
            ["AWS/SQS", "NumberOfMessagesSent", "QueueName", aws_sqs_queue.ingestion.name],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 8, width = 12, height = 6
        properties = {
          title  = "Data lake size by storage tier (bytes)"
          region = var.aws_region
          period = 86400
          stat   = "Average"
          metrics = [
            ["AWS/S3", "BucketSizeBytes", "BucketName", aws_s3_bucket.data_lake.bucket, "StorageType", "StandardStorage"],
            ["AWS/S3", "BucketSizeBytes", "BucketName", aws_s3_bucket.data_lake.bucket, "StorageType", "StandardIAStorage"],
            ["AWS/S3", "BucketSizeBytes", "BucketName", aws_s3_bucket.data_lake.bucket, "StorageType", "GlacierStorage"],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 8, width = 12, height = 6
        properties = {
          title  = "Data lake object count"
          region = var.aws_region
          period = 86400
          stat   = "Average"
          metrics = [
            ["AWS/S3", "NumberOfObjects", "BucketName", aws_s3_bucket.data_lake.bucket, "StorageType", "AllStorageTypes"],
          ]
        }
      },
    ]
  })
}
