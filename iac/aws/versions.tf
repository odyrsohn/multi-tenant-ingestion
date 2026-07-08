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
    bucket         = "terraform-states-1969"
    key            = "mlops/multi-tenant-ingestion/terraform.tfstate"
    region         = "us-east-1"
    use_lockfile   = true
    encrypt        = true
  }
}
