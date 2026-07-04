# SQS + DLQ translation: Azure Service Bus queue. The dead-letter queue is
# BUILT INTO the queue (<queue>/$DeadLetterQueue) — no second resource, and
# max_delivery_count is the redrive maxReceiveCount equivalent. The worker
# can also dead-letter poison messages explicitly (richer than SQS redrive).
resource "azurerm_servicebus_namespace" "this" {
  name                = "${var.app_name}-${var.env}-sb"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "Standard"
  tags                = local.common_tags
}

resource "azurerm_servicebus_queue" "ingestion" {
  name         = "ingestion"
  namespace_id = azurerm_servicebus_namespace.this.id

  max_delivery_count                   = 5 # == SQS redrive maxReceiveCount
  dead_lettering_on_message_expiration = true
  default_message_ttl                  = "P4D"  # == SQS message_retention 4d
  lock_duration                        = "PT2M" # == SQS visibility_timeout 120s
}
