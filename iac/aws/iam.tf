# Tenant isolation is enforced here, not in application code: each tenant
# gets a policy that can only touch its own prefix in the data lake.
resource "aws_iam_policy" "tenant_prefix" {
  for_each = toset(var.tenants)

  name        = "${var.app_name}-${var.env}-tenant-${each.key}"
  description = "Scoped data-lake access for tenant ${each.key}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "TenantObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${aws_s3_bucket.data_lake.arn}/tenants/${each.key}/*"
      },
      {
        Sid      = "TenantList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.data_lake.arn
        Condition = {
          StringLike = { "s3:prefix" = "tenants/${each.key}/*" }
        }
      },
    ]
  })
}

# Worker runtime role: consume queue, write any tenant prefix, decrypt CMK.
data "aws_iam_policy_document" "worker_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "worker" {
  name               = "${var.app_name}-${var.env}-worker"
  assume_role_policy = data.aws_iam_policy_document.worker_assume.json
}

resource "aws_iam_role_policy" "worker" {
  name = "worker-runtime"
  role = aws_iam_role.worker.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.ingestion.arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:PutObjectTagging"]
        Resource = "${aws_s3_bucket.data_lake.arn}/tenants/*"
      },
      ],
      # The aws/s3 managed key needs no grant: its key policy already covers
      # same-account callers going through S3.
      [for key in aws_kms_key.data_lake : {
        Effect   = "Allow"
        Action   = ["kms:GenerateDataKey", "kms:Decrypt"]
        Resource = key.arn
    }])
  })
}

# Ingestion API runtime role: publish only.
resource "aws_iam_role" "ingestion" {
  name               = "${var.app_name}-${var.env}-ingestion"
  assume_role_policy = data.aws_iam_policy_document.worker_assume.json
}

resource "aws_iam_role_policy" "ingestion" {
  name = "ingestion-runtime"
  role = aws_iam_role.ingestion.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:SendMessage"]
      Resource = aws_sqs_queue.ingestion.arn
    }]
  })
}
