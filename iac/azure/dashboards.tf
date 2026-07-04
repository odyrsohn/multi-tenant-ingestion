# CloudWatch dashboards translation: Azure portal dashboards (ops +
# business). Kept to essential tiles — Azure dashboard JSON is verbose; the
# richer analytical views live in Log Analytics (queries.tf) and Cost
# Management (linked from the business tile).
locals {
  sb_id = azurerm_servicebus_namespace.this.id

  chart_part = {
    position = { x = 0, y = 2, colSpan = 6, rowSpan = 4 }
    metadata = {
      type   = "Extension/HubsExtension/PartType/MonitorChartPart"
      inputs = []
      settings = {
        content = {
          options = {
            chart = {
              title     = "Queue depth & dead-letters"
              titleKind = 1
              metrics = [
                { resourceMetadata = { id = azurerm_servicebus_namespace.this.id }, name = "ActiveMessages", aggregationType = 3, namespace = "microsoft.servicebus/namespaces" },
                { resourceMetadata = { id = azurerm_servicebus_namespace.this.id }, name = "DeadletteredMessages", aggregationType = 3, namespace = "microsoft.servicebus/namespaces" },
              ]
            }
          }
        }
      }
    }
  }
}

resource "azurerm_portal_dashboard" "ops" {
  name                = "${var.app_name}-${var.env}-ops"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.common_tags

  dashboard_properties = jsonencode({
    lenses = {
      "0" = {
        order = 0
        parts = {
          "0" = {
            position = { x = 0, y = 0, colSpan = 12, rowSpan = 2 }
            metadata = {
              type   = "Extension/HubsExtension/PartType/MarkdownPart"
              inputs = []
              settings = {
                content = {
                  content  = "## Ingestion pipeline health — ${var.env} (Azure)\nQueue depth, dead-letters and message flow come from Service Bus metrics; per-tenant / per-failure-mode slicing lives in Log Analytics saved searches (`oncall-slices` category — same five slices as the AWS Logs Insights set). Alerts: dlq-not-empty, dlq-rising, queue-backlog → Action Group `ops`."
                  title    = "Ops"
                  subtitle = "${var.app_name}-${var.env}"
                }
              }
            }
          }
          "1" = local.chart_part
        }
      }
    }
    metadata = { model = {} }
  })
}

resource "azurerm_portal_dashboard" "business" {
  name                = "${var.app_name}-${var.env}-business"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.common_tags

  dashboard_properties = jsonencode({
    lenses = {
      "0" = {
        order = 0
        parts = {
          "0" = {
            position = { x = 0, y = 0, colSpan = 12, rowSpan = 3 }
            metadata = {
              type   = "Extension/HubsExtension/PartType/MarkdownPart"
              inputs = []
              settings = {
                content = {
                  content  = "## Ingestion pipeline — cost & volume (${var.env}, Azure)\n- **Spend**: Cost Management → filter tag `app:projectName = ${var.project_name}`, group by `app:component` (translation of the Cost Explorer tag view). Budget alert at 80% of $${var.monthly_budget_amount}/month is provisioned (`monitor.tf`).\n- **Volume**: Service Bus IncomingMessages (billable-operations proxy, ≙ SQS NumberOfMessagesSent).\n- **Storage growth**: storage account UsedCapacity metric per access tier (≙ S3 BucketSizeBytes by StorageType).\n- Full FinOps policy: `docs/finops-policy.md`; provider mapping: `docs/cloud-portability.md`."
                  title    = "Business / FinOps"
                  subtitle = "${var.app_name}-${var.env}"
                }
              }
            }
          }
          "1" = {
            position = { x = 0, y = 3, colSpan = 6, rowSpan = 4 }
            metadata = {
              type   = "Extension/HubsExtension/PartType/MonitorChartPart"
              inputs = []
              settings = {
                content = {
                  options = {
                    chart = {
                      title     = "Ingested volume (IncomingMessages)"
                      titleKind = 1
                      metrics = [
                        { resourceMetadata = { id = azurerm_servicebus_namespace.this.id }, name = "IncomingMessages", aggregationType = 1, namespace = "microsoft.servicebus/namespaces" },
                      ]
                    }
                  }
                }
              }
            }
          }
          "2" = {
            position = { x = 6, y = 3, colSpan = 6, rowSpan = 4 }
            metadata = {
              type   = "Extension/HubsExtension/PartType/MonitorChartPart"
              inputs = []
              settings = {
                content = {
                  options = {
                    chart = {
                      title     = "Data lake used capacity"
                      titleKind = 1
                      metrics = [
                        { resourceMetadata = { id = azurerm_storage_account.data_lake.id }, name = "UsedCapacity", aggregationType = 4, namespace = "microsoft.storage/storageaccounts" },
                      ]
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    metadata = { model = {} }
  })
}
