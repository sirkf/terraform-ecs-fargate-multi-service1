###############################################################################
# OUTPUTS.TF — Values displayed after terraform apply
#
# These outputs provide quick access to important resource identifiers,
# URLs, and ready-to-use CLI commands for debugging.
###############################################################################

###############################################################################
# Networking
###############################################################################

output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets"
  value       = aws_subnet.public[*].id
}

###############################################################################
# Load Balancer
###############################################################################

output "alb_dns_name" {
  description = "DNS name of the ALB"
  value       = aws_lb.main.dns_name
}

output "alb_url" {
  description = "Full URL to access the app (paste this in your browser)"
  value       = "http://${aws_lb.main.dns_name}"
}

###############################################################################
# ECS — Backend
###############################################################################

output "ecs_cluster_name" {
  description = "Name of the ECS cluster"
  value       = aws_ecs_cluster.main.name
}

output "backend_service_name" {
  description = "Name of the backend ECS service"
  value       = aws_ecs_service.main.name
}

output "backend_task_definition_arn" {
  description = "ARN of the backend task definition"
  value       = aws_ecs_task_definition.main.arn
}

output "backend_container_name" {
  description = "Name of the backend container"
  value       = "${var.project_name}-container"
}

output "exec_into_backend" {
  description = "Command to shell into the backend container"
  value       = "aws ecs execute-command --cluster ${aws_ecs_cluster.main.name} --service ${aws_ecs_service.main.name} --container ${var.project_name}-container --interactive --command \"/bin/sh\""
}

###############################################################################
# ECS — Frontend
###############################################################################

output "frontend_service_name" {
  description = "Name of the frontend ECS service"
  value       = aws_ecs_service.frontend.name
}

output "frontend_task_definition_arn" {
  description = "ARN of the frontend task definition"
  value       = aws_ecs_task_definition.frontend.arn
}

output "frontend_container_name" {
  description = "Name of the frontend container"
  value       = "${var.project_name}-frontend"
}

output "exec_into_frontend" {
  description = "Command to shell into the frontend container"
  value       = "aws ecs execute-command --cluster ${aws_ecs_cluster.main.name} --service ${aws_ecs_service.frontend.name} --container ${var.project_name}-frontend --interactive --command \"/bin/sh\""
}

###############################################################################
# CloudWatch
###############################################################################

output "log_group_name" {
  description = "CloudWatch log group name for all ECS containers"
  value       = aws_cloudwatch_log_group.ecs.name
}

###############################################################################
# Secrets
###############################################################################

output "mongodb_atlas_uri_secret_arn" {
  description = "ARN of the MongoDB Atlas connection string secret"
  value       = aws_secretsmanager_secret.mongodb_atlas_uri.arn
}
