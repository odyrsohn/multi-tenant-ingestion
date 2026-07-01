terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.50"
    }
  }

  # Remote state — bucket/table are bootstrapped out-of-band.
  backend "s3" {
    bucket         = "mlops-terraform-state"
    key            = "multi-tenant-ingestion/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-locks"
    encrypt        = true
  }
}
