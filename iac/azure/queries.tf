# Saved Logs Insights queries translation: Log Analytics saved searches in
# KQL. Container Apps console logs land in ContainerAppConsoleLogs_CL with
# the raw stdout line in Log_s — the canonical JSON envelope parses with
# parse_json(), so the same five on-call slices work (same names as the
# aws root's aws_cloudwatch_query_definition set).
locals {
  envelope = "ContainerAppConsoleLogs_CL | extend e = parse_json(Log_s)"

  saved_searches = {
    "by-tenant" = <<-KQL
      ${local.envelope}
      | where e.tenant_id == "TENANT_ID_HERE"
      | project TimeGenerated, service = e.service, msg = e.msg, failure_mode = e.failure_mode,
                lang = e.lang, client_platform = e.client_platform, serving_model = e.serving_model,
                record_id = e.record_id
      | order by TimeGenerated desc
      | take 200
    KQL

    "by-failure-mode" = <<-KQL
      ${local.envelope}
      | where isnotempty(e.failure_mode)
      | summarize events = count() by failure_mode = tostring(e.failure_mode), bin(TimeGenerated, 5m)
      | order by events desc
    KQL

    "by-language" = <<-KQL
      ${local.envelope}
      | where tostring(e.lang) startswith "es" and isnotempty(e.failure_mode)
      | summarize events = count() by failure_mode = tostring(e.failure_mode)
      | order by events desc
    KQL

    "by-client" = <<-KQL
      ${local.envelope}
      | where e.client_platform == "aaos" and tostring(e.client_os_version) startswith "12"
      | summarize events = count() by msg = tostring(e.msg), tenant_id = tostring(e.tenant_id)
      | order by events desc
    KQL

    "by-serving-model" = <<-KQL
      ${local.envelope}
      | where isnotempty(e.serving_model)
      | summarize events = count() by serving_model = tostring(e.serving_model), msg = tostring(e.msg)
      | order by events desc
    KQL
  }
}

resource "azurerm_log_analytics_saved_search" "oncall" {
  for_each = local.saved_searches

  name                       = "${var.app_name}-${var.env}-${each.key}"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id
  category                   = "oncall-slices"
  display_name               = "${var.app_name}-${var.env}/${each.key}"
  query                      = each.value
}
