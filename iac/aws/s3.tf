# Multi-tenant data lake. Isolation model: one bucket, strict per-tenant
# prefixes (tenants/<tenant_id>/...) enforced by IAM policy — see iam.tf.
resource "aws_s3_bucket" "data_lake" {
  bucket = "${var.app_name}-${var.env}-data-lake-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_public_access_block" "data_lake" {
  bucket                  = aws_s3_bucket.data_lake.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "data_lake" {
  bucket = aws_s3_bucket.data_lake.id
  versioning_configuration {
    status = "Enabled"
  }
}

# A customer-managed key costs $1/month, so dev uses the free AWS-managed
# aws/s3 key by default (var.enable_customer_managed_key). Objects are
# encrypted with SSE-KMS either way.
locals {
  customer_managed_key_enabled = coalesce(var.enable_customer_managed_key, var.env != "dev")
}

resource "aws_kms_key" "data_lake" {
  count = local.customer_managed_key_enabled ? 1 : 0

  description         = "CMK for ${var.app_name} ${var.env} data lake"
  enable_key_rotation = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "data_lake" {
  bucket = aws_s3_bucket.data_lake.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = one(aws_kms_key.data_lake[*].arn) # null = aws/s3
    }
    bucket_key_enabled = true
  }
}

# FinOps: transition aging redacted records to cheaper tiers automatically.
resource "aws_s3_bucket_lifecycle_configuration" "data_lake" {
  bucket = aws_s3_bucket.data_lake.id

  rule {
    id     = "tiering-and-hygiene"
    status = "Enabled"

    filter {
      prefix = "tenants/"
    }

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    transition {
      days          = 180
      storage_class = "GLACIER"
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# TLS-only access.
resource "aws_s3_bucket_policy" "data_lake" {
  bucket = aws_s3_bucket.data_lake.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource = [
        aws_s3_bucket.data_lake.arn,
        "${aws_s3_bucket.data_lake.arn}/*",
      ]
      Condition = {
        Bool = { "aws:SecureTransport" = "false" }
      }
    }]
  })
}
