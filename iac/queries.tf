# Saved CloudWatch Logs Insights queries — the on-call slicing menu.
# Every query filters/groups on the canonical envelope keys emitted by
# ingestion (Go) and worker (Python); see .plan/standardized-logging.md and
# docs/sdd for the contract these depend on.
locals {
  log_groups = [aws_cloudwatch_log_group.ingestion.name, aws_cloudwatch_log_group.worker.name]

  saved_queries = {
    "by-tenant" = <<-QUERY
      fields @timestamp, service, msg, failure_mode, lang, client_platform, serving_model, record_id
      | filter tenant_id = "TENANT_ID_HERE"
      | sort @timestamp desc
      | limit 200
    QUERY

    "by-failure-mode" = <<-QUERY
      fields @timestamp, service, msg, tenant_id, failure_mode
      | filter ispresent(failure_mode)
      | stats count() as events by failure_mode, bin(5m)
      | sort events desc
    QUERY

    "by-language" = <<-QUERY
      fields @timestamp, tenant_id, msg, failure_mode, lang
      | filter ispresent(lang) and lang like /^es/
      | filter ispresent(failure_mode)
      | stats count() as events by failure_mode
      | sort events desc
    QUERY

    "by-client" = <<-QUERY
      fields @timestamp, tenant_id, msg, failure_mode, client_platform, client_os_version
      | filter client_platform = "aaos" and client_os_version like /^12/
      | stats count() as events by msg, tenant_id
      | sort events desc
    QUERY

    "by-serving-model" = <<-QUERY
      fields @timestamp, tenant_id, msg, failure_mode, serving_model
      | filter ispresent(serving_model)
      | stats count() as events by serving_model, msg
      | sort events desc
    QUERY
  }
}

resource "aws_cloudwatch_query_definition" "oncall" {
  for_each = local.saved_queries

  name            = "${var.app_name}-${var.env}/${each.key}"
  log_group_names = local.log_groups
  query_string    = each.value
}
