###############################################################################
# MAIN.TF — ECS Fargate Multi-Service Deployment
#
# This file defines all AWS infrastructure for a two-service architecture:
#   - Backend:  Node.js REST API connected to MongoDB Atlas
#   - Frontend: React app served via Nginx
#
# Both services run on AWS ECS Fargate behind a shared Application Load
# Balancer with path-based routing:
#   /goals, /goals/* → Backend API
#   Everything else  → React Frontend
###############################################################################

###############################################################################
# Data Sources
###############################################################################

# Fetches the list of available Availability Zones in the current region.
# The filter ensures only standard AZs are returned (not Local Zones or
# Wavelength Zones, which require explicit opt-in). This prevents ALB
# creation errors caused by mixing subnet locale types.
data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

###############################################################################
# VPC & Networking
#
# Creates an isolated virtual network with public subnets across two AZs.
# Public subnets are required because Fargate tasks need outbound internet
# access (to pull Docker images and connect to MongoDB Atlas) and the ALB
# needs to be internet-facing to serve traffic.
###############################################################################

# The Virtual Private Cloud — an isolated network for all resources.
# 10.0.0.0/16 provides 65,536 IP addresses, more than enough for this setup.
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true          # Enables DNS resolution within the VPC
  enable_dns_hostnames = true          # Assigns DNS hostnames to instances
  tags                 = { Name = "${var.project_name}-vpc" }
}

# Internet Gateway — the bridge between the VPC and the public internet.
# Without this, nothing in the VPC can reach the internet or be reached from it.
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project_name}-igw" }
}

# Two public subnets, each in a different Availability Zone.
# ALBs require subnets in at least 2 AZs for high availability.
# cidrsubnet() automatically calculates non-overlapping /24 ranges:
#   count.index 0 → 10.0.0.0/24 (256 IPs)
#   count.index 1 → 10.0.1.0/24 (256 IPs)
resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true  # Fargate tasks get public IPs for internet access
  tags                    = { Name = "${var.project_name}-public-${count.index}" }
}

# Route table — tells traffic where to go.
# This single rule sends all non-local traffic (0.0.0.0/0) to the internet
# gateway, making these subnets "public."
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = { Name = "${var.project_name}-public-rt" }
}

# Associates the route table with both public subnets.
# Without this, the subnets use the VPC's default route table (which has
# no internet route), and nothing in them can reach the internet.
resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

###############################################################################
# Security Groups
#
# Security groups act as virtual firewalls controlling inbound and outbound
# traffic. Each resource type gets its own security group following the
# principle of least privilege.
###############################################################################

# ALB Security Group — allows HTTP traffic from anywhere on the internet.
# This is the only resource directly exposed to the public.
resource "aws_security_group" "alb" {
  name        = "${var.project_name}-alb-sg"
  description = "Allow inbound HTTP to ALB"
  vpc_id      = aws_vpc.main.id

  # Allow HTTP (port 80) from any IP address
  ingress {
    description = "HTTP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]  # Open to the world
  }

  # Allow all outbound traffic (needed to forward requests to ECS tasks)
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"           # -1 means all protocols
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project_name}-alb-sg" }
}

# ECS Security Group — only allows traffic from the ALB, not from the internet.
# By referencing the ALB's security group instead of a CIDR block, only resources
# with that specific security group attached can reach the ECS tasks.
resource "aws_security_group" "ecs" {
  name        = "${var.project_name}-ecs-sg"
  description = "Allow traffic from ALB to ECS tasks"
  vpc_id      = aws_vpc.main.id

  # Only accept traffic from the ALB on the container port.
  # security_groups reference = identity-based access (more secure than IP-based)
  ingress {
    description     = "From ALB"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  # Allow all outbound traffic (needed to pull Docker images, connect to Atlas,
  # and communicate with AWS services like CloudWatch and Secrets Manager)
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project_name}-ecs-sg" }
}

###############################################################################
# Application Load Balancer (ALB)
#
# The ALB is the single entry point for all traffic. It distributes requests
# across ECS tasks and uses path-based routing to direct traffic to either
# the frontend or backend service.
###############################################################################

# The ALB itself — internet-facing, spanning both public subnets for
# high availability across AZs.
resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = false                       # Internet-facing (not internal)
  load_balancer_type = "application"               # Layer 7 (HTTP/HTTPS aware)
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id     # Spans both AZs
  tags               = { Name = "${var.project_name}-alb" }
}

# Backend target group — the ALB routes API traffic here.
# Target type "ip" is required for Fargate (as opposed to "instance" for EC2).
# The health check hits /goals to verify the API is responding.
resource "aws_lb_target_group" "main" {
  name        = "${var.project_name}-tg"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"

  health_check {
    path                = "/goals"    # Backend API endpoint to check
    protocol            = "HTTP"
    matcher             = "200"       # Expect HTTP 200 OK
    interval            = 30          # Check every 30 seconds
    timeout             = 5           # Fail if no response in 5 seconds
    healthy_threshold   = 3           # 3 consecutive passes = healthy
    unhealthy_threshold = 3           # 3 consecutive fails = unhealthy
  }

  tags = { Name = "${var.project_name}-tg" }
}

# Frontend target group — the ALB routes all non-API traffic here.
# The health check hits / which returns the React index.html via Nginx.
resource "aws_lb_target_group" "frontend" {
  name        = "${var.project_name}-frontend-tg"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"

  health_check {
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }

  tags = { Name = "${var.project_name}-frontend-tg" }
}

###############################################################################
# ALB Listener & Routing Rules
#
# The listener accepts all HTTP traffic on port 80. Path-based rules
# determine which target group handles each request:
#   /goals, /goals/* → backend Node API
#   Everything else  → frontend React app (default)
###############################################################################

# The listener — accepts all incoming HTTP traffic on port 80.
# Default action sends everything to the frontend.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.frontend.arn  # Default → frontend
  }
}

# Routing rule — requests matching /goals or /goals/* go to the backend.
# Priority 100 means this rule is evaluated before the default action.
# Lower priority number = higher precedence.
resource "aws_lb_listener_rule" "api" {
  listener_arn = aws_lb_listener.http.arn
  priority     = 100

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.main.arn  # API requests → backend
  }

  condition {
    path_pattern {
      values = ["/goals", "/goals/*"]
    }
  }
}

###############################################################################
# IAM Roles & Policies
#
# ECS uses two distinct IAM roles:
#   1. Execution Role — used by the ECS agent to pull images, fetch secrets,
#      and write logs. Think of it as the "infrastructure" role.
#   2. Task Role — used by the running container itself. Grants permissions
#      the application code needs (like ECS Exec for shell access).
###############################################################################

# Execution Role — allows ECS to pull Docker images from ECR/DockerHub,
# push logs to CloudWatch, and retrieve secrets from Secrets Manager.
resource "aws_iam_role" "ecs_task_execution" {
  name = "${var.project_name}-ecs-exec-role"

  # Trust policy: only the ECS service can assume this role
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = { Name = "${var.project_name}-ecs-exec-role" }
}

# Attaches the AWS-managed policy that grants standard ECS execution
# permissions (ECR pull, CloudWatch logs, etc.)
resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Task Role — used by the container at runtime.
# Currently grants ECS Exec (SSM) permissions for shell access.
resource "aws_iam_role" "ecs_task" {
  name = "${var.project_name}-ecs-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = { Name = "${var.project_name}-ecs-task-role" }
}

# ECS Exec policy — allows the SSM agent inside the container to establish
# a secure WebSocket connection back to AWS Systems Manager. This is what
# makes "aws ecs execute-command" work for shell access.
resource "aws_iam_role_policy" "ecs_exec" {
  name = "${var.project_name}-ecs-exec-policy"
  role = aws_iam_role.ecs_task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ssmmessages:CreateControlChannel",   # Opens the control channel
        "ssmmessages:CreateDataChannel",      # Opens the data channel
        "ssmmessages:OpenControlChannel",     # Maintains the control channel
        "ssmmessages:OpenDataChannel"         # Maintains the data channel
      ]
      Resource = "*"
    }]
  })
}

# Secrets Manager access — allows the execution role to fetch the MongoDB
# Atlas connection string at container startup. Without this, ECS can't
# inject the secret into the container's environment variables.
resource "aws_iam_role_policy" "secrets_access" {
  name = "${var.project_name}-secrets-access"
  role = aws_iam_role.ecs_task_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [aws_secretsmanager_secret.mongodb_atlas_uri.arn]
    }]
  })
}

###############################################################################
# Secrets Manager
#
# Stores the MongoDB Atlas connection string securely. ECS injects it into
# the backend container as an environment variable at startup. The secret
# is never exposed in Terraform plan output, container definitions, or logs.
###############################################################################

# The secret resource (container for the value)
resource "aws_secretsmanager_secret" "mongodb_atlas_uri" {
  name                    = "${var.project_name}-mongodb-atlas-uri"
  recovery_window_in_days = 0  # Immediate deletion (no 30-day waiting period)
  tags                    = { Name = "${var.project_name}-mongodb-atlas-uri" }
}

# The actual secret value — the Atlas connection string
# Format: mongodb+srv://user:pass@cluster.mongodb.net/db?options
resource "aws_secretsmanager_secret_version" "mongodb_atlas_uri" {
  secret_id     = aws_secretsmanager_secret.mongodb_atlas_uri.id
  secret_string = var.mongodb_atlas_uri
}

###############################################################################
# CloudWatch Log Group
#
# Centralized logging for all ECS containers. Both the backend and frontend
# services write logs here, differentiated by their stream prefix
# (ecs/ for backend, frontend/ for frontend).
###############################################################################

resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${var.project_name}"
  retention_in_days = 30  # Auto-delete logs older than 30 days to save costs
  tags              = { Name = "${var.project_name}-logs" }
}

###############################################################################
# ECS Cluster
#
# A logical grouping for all ECS services. Container Insights provides
# detailed monitoring metrics (CPU, memory, network) in CloudWatch.
###############################################################################

resource "aws_ecs_cluster" "main" {
  name = "${var.project_name}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"  # Detailed per-task metrics in CloudWatch
  }

  tags = { Name = "${var.project_name}-cluster" }
}

###############################################################################
# ECS Task Definition — Backend (Node.js API)
#
# Defines what container to run, how much CPU/memory to allocate, and what
# environment variables and secrets to inject. The backend connects to
# MongoDB Atlas using the connection string from Secrets Manager.
###############################################################################

resource "aws_ecs_task_definition" "main" {
  family                   = "${var.project_name}-task"
  network_mode             = "awsvpc"            # Required for Fargate (each task gets its own ENI)
  requires_compatibilities = ["FARGATE"]         # Serverless — no EC2 instances to manage
  cpu                      = var.task_cpu        # CPU units (512 = 0.5 vCPU)
  memory                   = var.task_memory     # Memory in MB
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn  # For pulling images and secrets
  task_role_arn            = aws_iam_role.ecs_task.arn            # For ECS Exec shell access

  container_definitions = jsonencode([
    {
      name      = "${var.project_name}-container"
      image     = var.container_image    # Docker Hub image (e.g., sirkfloyd/goals-node)
      essential = true                   # Task fails if this container stops
      command   = ["node", "app.js"]     # Override default CMD to run the app

      # Non-sensitive environment variables
      environment = [
        for name, value in var.container_environment : {
          name  = name
          value = value
        }
      ]

      # Sensitive values injected from Secrets Manager at container startup.
      # The container sees MONGODB_URI as a normal env var, but the value
      # is fetched securely from Secrets Manager (never in plaintext in the config).
      secrets = [
        {
          name      = "MONGODB_URI"
          valueFrom = aws_secretsmanager_secret.mongodb_atlas_uri.arn
        }
      ]

      # Port mapping — maps the container port to the host port.
      # In awsvpc mode, these are always the same.
      portMappings = [{
        containerPort = var.container_port
        hostPort      = var.container_port
        protocol      = "tcp"
      }]

      # CloudWatch logging — all stdout/stderr from the container goes here.
      # The stream prefix "ecs" helps distinguish backend logs from frontend.
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])

  tags = { Name = "${var.project_name}-task" }
}

###############################################################################
# ECS Task Definition — Frontend (React via Nginx)
#
# Serves the production React build through Nginx. Lightweight resource
# allocation since it only serves static files. No secrets or database
# connections needed.
###############################################################################

resource "aws_ecs_task_definition" "frontend" {
  family                   = "${var.project_name}-frontend-task"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"               # 0.25 vCPU — plenty for static files
  memory                   = "512"               # 512 MB
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  container_definitions = jsonencode([
    {
      name      = "${var.project_name}-frontend"
      image     = var.frontend_image     # Docker Hub image (e.g., sirkfloyd/goals-react)
      essential = true

      # Nginx serves on port 80 (set in Dockerfile.prod)
      portMappings = [{
        containerPort = 80
        hostPort      = 80
        protocol      = "tcp"
      }]

      # Frontend logs use "frontend" prefix to distinguish from backend
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "frontend"
        }
      }
    }
  ])

  tags = { Name = "${var.project_name}-frontend-task" }
}

###############################################################################
# ECS Service — Backend
#
# Manages the backend task lifecycle: ensures the desired number of tasks
# are always running, handles deployments, and registers tasks with the ALB.
###############################################################################

resource "aws_ecs_service" "main" {
  name                   = "${var.project_name}-service"
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.main.arn
  desired_count          = var.desired_count     # Number of backend tasks to run
  launch_type            = "FARGATE"             # Serverless compute
  enable_execute_command = true                  # Enables ECS Exec for shell access
  force_new_deployment   = true                  # Forces new tasks on every apply

  # Network config — tasks run in public subnets with the ECS security group
  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs.id]
    assign_public_ip = true  # Required for Fargate in public subnets (to pull images)
  }

  # Register tasks with the backend target group so the ALB can route to them
  load_balancer {
    target_group_arn = aws_lb_target_group.main.arn
    container_name   = "${var.project_name}-container"
    container_port   = var.container_port
  }

  # Ensure the listener and execution role exist before creating the service
  depends_on = [
    aws_lb_listener.http,
    aws_iam_role_policy_attachment.ecs_task_execution
  ]

  tags = { Name = "${var.project_name}-service" }
}

###############################################################################
# ECS Service — Frontend
#
# Independent from the backend — can scale, deploy, and update separately.
# Registered with the frontend target group for ALB routing.
###############################################################################

resource "aws_ecs_service" "frontend" {
  name                   = "${var.project_name}-frontend-service"
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.frontend.arn
  desired_count          = 1
  launch_type            = "FARGATE"
  enable_execute_command = true
  force_new_deployment   = true

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.frontend.arn
    container_name   = "${var.project_name}-frontend"
    container_port   = 80
  }

  depends_on = [
    aws_lb_listener.http,
    aws_iam_role_policy_attachment.ecs_task_execution,
    aws_ecs_cluster.main
  ]

  tags = { Name = "${var.project_name}-frontend-service" }
}
