# Output names mirror iac/aws/outputs.tf concepts so app env wiring is
# symmetric across providers.
output "servicebus_namespace_fqdn" {
  description = "Queue endpoint (SERVICEBUS_NAMESPACE for both services; ≙ sqs_queue_url)"
  value       = "${azurerm_servicebus_namespace.this.name}.servicebus.windows.net"
}

output "servicebus_queue_name" {
  description = "Ingestion queue name (SERVICEBUS_QUEUE)"
  value       = azurerm_servicebus_queue.ingestion.name
}

output "data_lake_account_url" {
  description = "Blob endpoint (BLOB_ACCOUNT_URL for the worker; ≙ data_lake_bucket)"
  value       = azurerm_storage_account.data_lake.primary_blob_endpoint
}

output "data_lake_container" {
  description = "Data-lake container (BLOB_CONTAINER)"
  value       = azurerm_storage_container.data_lake.name
}

output "acr_login_server" {
  description = "Image push target (≙ ECR registry)"
  value       = azurerm_container_registry.this.login_server
}

output "ops_action_group_id" {
  description = "Action Group receiving queue-health alerts (≙ ops_alerts_topic_arn)"
  value       = azurerm_monitor_action_group.ops_alerts.id
}

output "dashboards" {
  description = "Portal dashboards (business/FinOps + technical ops)"
  value = {
    business = azurerm_portal_dashboard.business.name
    ops      = azurerm_portal_dashboard.ops.name
  }
}

output "log_analytics_workspace_id" {
  description = "Workspace holding container logs + the oncall-slices saved searches"
  value       = azurerm_log_analytics_workspace.this.id
}
