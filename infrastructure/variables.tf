###############################################################################
# VARIABLES.TF — Input Variable Definitions
#
# Defines all configurable parameters for the infrastructure.
# Values are set in terraform.tfvars or via environment variables.
###############################################################################

###############################################################################
# General
###############################################################################

variable "project_name" {
  description = "Name of the project — used as a prefix for all AWS resource names"
  type        = string
}

variable "aws_region" {
  description = "AWS region to deploy all resources into"
  type        = string
  default     = "us-east-1"
}

###############################################################################
# Backend Container
###############################################################################

variable "container_image" {
  description = "Docker image for the backend Node.js API (e.g., user/repo:tag)"
  type        = string
}

variable "container_port" {
  description = "Port the backend Node.js app listens on"
  type        = number
  default     = 80
}

variable "task_cpu" {
  description = "CPU units for the backend task (256 = 0.25 vCPU, 512 = 0.5 vCPU, 1024 = 1 vCPU)"
  type        = number
  default     = 512
}

variable "task_memory" {
  description = "Memory in MB for the backend task (must be compatible with CPU units)"
  type        = number
  default     = 1024
}

variable "desired_count" {
  description = "Number of backend ECS tasks to run"
  type        = number
  default     = 1
}

###############################################################################
# Frontend Container
###############################################################################

variable "frontend_image" {
  description = "Docker image for the frontend React app served via Nginx"
  type        = string
}

###############################################################################
# Environment Variables
###############################################################################

variable "container_environment" {
  description = "Non-sensitive environment variables passed to the backend container"
  type        = map(string)
  default     = {}
}

###############################################################################
# Secrets
###############################################################################

variable "mongodb_atlas_uri" {
  description = "MongoDB Atlas connection string (e.g., mongodb+srv://user:pass@cluster.mongodb.net/db)"
  type        = string
  sensitive   = true  # Prevents value from appearing in terraform plan/apply output
}
