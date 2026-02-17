###############################################################################
# Terraform & Provider Configuration
#
# Specifies the required Terraform version and AWS provider.
# The AWS provider is configured to use the region defined in variables.
###############################################################################

terraform {
  required_version = ">= 1.5"  # Minimum Terraform version

  required_providers {
    aws = {
      source  = "hashicorp/aws"   # Official AWS provider from HashiCorp
      version = "~> 5.0"          # Any 5.x version (allows minor updates)
    }
  }
}

# Configure the AWS provider with the deployment region.
# Credentials are read from environment variables or ~/.aws/credentials.
provider "aws" {
  region = var.aws_region
}
