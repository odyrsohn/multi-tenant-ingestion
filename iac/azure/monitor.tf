# CloudWatch translation: Log Analytics (log groups + Logs Insights),
# Azure Monitor metric alerts (CloudWatch alarms), Action Group (SNS topic).
resource "azurerm_log_analytics_workspace" "this" {
  name                = "${var.app_name}-${var.env}-logs"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = 30 # == CloudWatch log group retention
  tags                = local.common_tags
}

# SNS ops topic translation.
resource "azurerm_monitor_action_group" "ops_alerts" {
  name                = "${var.app_name}-${var.env}-ops-alerts"
  resource_group_name = azurerm_resource_group.this.name
  short_name          = "ops"
  tags                = local.common_tags

  dynamic "email_receiver" {
    for_each = var.ops_alert_email != "" ? [var.ops_alert_email] : []
    content {
      name          = "ops-email"
      email_address = email_receiver.value
    }
  }
}

# dlq-not-empty translation: any dead-lettered message pages ops.
resource "azurerm_monitor_metric_alert" "dlq_not_empty" {
  name                = "${var.app_name}-${var.env}-dlq-not-empty"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "Poison messages parked in the Service Bus dead-letter queue"
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT5M"
  tags                = local.common_tags

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "DeadletteredMessages"
    aggregation      = "Maximum"
    operator         = "GreaterThan"
    threshold        = 0

    dimension {
      name     = "EntityName"
      operator = "Include"
      values   = [azurerm_servicebus_queue.ingestion.name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.ops_alerts.id
  }
}

# dlq-rising translation. Azure metric alerts have no RATE() metric math;
# a higher absolute threshold over a short window approximates "actively
# growing" (documented in docs/cloud-portability.md).
resource "azurerm_monitor_metric_alert" "dlq_rising" {
  name                = "${var.app_name}-${var.env}-dlq-rising"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "Dead-letter queue growing past ${var.dlq_growth_threshold} — active poisoning"
  severity            = 1
  frequency           = "PT5M"
  window_size         = "PT5M"
  tags                = local.common_tags

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "DeadletteredMessages"
    aggregation      = "Maximum"
    operator         = "GreaterThan"
    threshold        = var.dlq_growth_threshold

    dimension {
      name     = "EntityName"
      operator = "Include"
      values   = [azurerm_servicebus_queue.ingestion.name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.ops_alerts.id
  }
}

# queue-backlog translation. NOTE (documented gap): Service Bus exposes no
# oldest-message-age metric, so the AWS queue-message-age alarm has no
# direct equivalent — sustained backlog is the available proxy.
resource "azurerm_monitor_metric_alert" "queue_backlog" {
  name                = "${var.app_name}-${var.env}-queue-backlog"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_servicebus_namespace.this.id]
  description         = "Ingestion backlog above ${var.queue_backlog_threshold} messages for 15 minutes"
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = local.common_tags

  criteria {
    metric_namespace = "Microsoft.ServiceBus/namespaces"
    metric_name      = "ActiveMessages"
    aggregation      = "Maximum"
    operator         = "GreaterThan"
    threshold        = var.queue_backlog_threshold

    dimension {
      name     = "EntityName"
      operator = "Include"
      values   = [azurerm_servicebus_queue.ingestion.name]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.ops_alerts.id
  }
}

# Cost Explorer/Budgets translation: resource-group consumption budget.
resource "azurerm_consumption_budget_resource_group" "this" {
  name              = "${var.app_name}-${var.env}-budget"
  resource_group_id = azurerm_resource_group.this.id
  amount            = var.monthly_budget_amount
  time_grain        = "Monthly"

  time_period {
    start_date = "2026-08-01T00:00:00Z"
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    threshold_type = "Actual"
    contact_emails = var.ops_alert_email != "" ? [var.ops_alert_email] : []
  }
}
