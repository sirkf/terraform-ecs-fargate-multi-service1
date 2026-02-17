# ECS Fargate Multi-Service Deployment with Terraform

A production-style AWS infrastructure deploying a **React frontend** and **Node.js backend API** on **ECS Fargate** with **MongoDB Atlas**, managed entirely through **Terraform**.

## Architecture

```
                          ┌──────────────────────────────┐
                          │       Internet / Users        │
                          └──────────────┬───────────────┘
                                         │
                          ┌──────────────▼───────────────┐
                          │   Application Load Balancer   │
                          │         (Port 80)             │
                          └──────┬───────────────┬───────┘
                                 │               │
                        Path Routing         Default
                       /goals, /goals/*      Everything else
                                 │               │
                    ┌────────────▼──┐    ┌───────▼────────┐
                    │  Backend TG   │    │  Frontend TG   │
                    └──────┬────────┘    └───────┬────────┘
                           │                     │
               ┌───────────▼──────────┐ ┌────────▼───────────┐
               │  ECS Service         │ │  ECS Service        │
               │  (Node.js API)       │ │  (React via Nginx)  │
               │  - Fargate Task      │ │  - Fargate Task     │
               │  - 512 CPU / 1GB RAM │ │  - 256 CPU / 512MB  │
               └───────────┬──────────┘ └────────────────────┘
                           │
               ┌───────────▼──────────┐
               │   MongoDB Atlas      │
               │   (Managed Cloud DB) │
               └──────────────────────┘
```

## What This Project Demonstrates

- **Infrastructure as Code** — All AWS resources defined and versioned in Terraform
- **Multi-service architecture** — Separate frontend and backend services that scale independently
- **Path-based ALB routing** — Single load balancer routes API traffic vs static assets
- **Secrets management** — MongoDB credentials stored in AWS Secrets Manager, injected at runtime
- **Security layers** — Security groups enforce least-privilege access between ALB → ECS tasks
- **Centralized logging** — CloudWatch log groups with separate stream prefixes per service
- **ECS Exec** — Shell access into running containers for debugging (via SSM)
- **Serverless compute** — Fargate manages all infrastructure; no EC2 instances to patch or maintain

## Project Structure

```
.
├── main.tf                    # All AWS resources (VPC, ALB, ECS, IAM, Secrets)
├── variables.tf               # Input variable definitions with descriptions
├── outputs.tf                 # Useful values displayed after deployment
├── providers.tf               # Terraform and AWS provider configuration
├── terraform.tfvars.example   # Template for variable values (safe to commit)
├── .gitignore                 # Excludes state files, secrets, and IDE artifacts
├── .terraformignore           # Excludes non-infra files from Terraform Cloud uploads
└── README.md                  # This file
```

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.5
- [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) configured with credentials
- [Session Manager Plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) (for ECS Exec shell access)(you can not use ssh for Fargate because it is Managed by AWS)
- [Docker](https://docs.docker.com/get-docker/) (to build and push container images)
- A [MongoDB Atlas](https://cloud.mongodb.com) account with a cluster and database user

## Getting Started

### 1. Clone the repository

```bash
git clone https://github.com/YOUR_USERNAME/terraform-ecs-fargate.git
cd terraform-ecs-fargate
```

### 2. Configure variables

```bash
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars` with your values:

```hcl
project_name    = "my-app"
aws_region      = "us-east-1"
container_image = "your-user/goals-node"
frontend_image  = "your-user/goals-react"
mongodb_atlas_uri = "mongodb+srv://user:pass@cluster.mongodb.net/db"
```

### 3. Build and push Docker images

**Backend:**

```bash
cd backend/
docker build -t goals-node .
docker tag goals-node:latest your-user/goals-node:latest
docker push your-user/goals-node:latest
```

**Frontend (production build with Nginx):**

```bash
cd frontend/
docker build -f Dockerfile.prod -t goals-react .
docker tag goals-react:latest your-user/goals-react:latest
docker push your-user/goals-react:latest
```

### 4. Deploy infrastructure

```bash
terraform init      # Download providers
terraform plan      # Preview changes
terraform apply     # Create resources
```

### 5. Access the application

After deployment, Terraform outputs the ALB URL:

```
alb_url = "http://my-app-alb-XXXXXXXXX.us-east-1.elb.amazonaws.com"
```

- **Frontend:** Visit the URL in your browser
- **Backend API:** `http://<alb-url>/goals`

## Useful Commands

### View logs

```bash
aws logs tail /ecs/my-app --since 30m            # All logs
aws logs tail /ecs/my-app --filter-pattern "ecs"  # Backend only
```

### Shell into containers

```bash
# Backend
aws ecs execute-command --cluster my-app-cluster \
  --service my-app-service \
  --container my-app-container \
  --interactive --command "/bin/sh"

# Frontend
aws ecs execute-command --cluster my-app-cluster \
  --service my-app-frontend-service \
  --container my-app-frontend \
  --interactive --command "/bin/sh"
```

### Force redeployment (after pushing new images)

```bash

terraform apply -auto-approve
aws ecs update-service --cluster my-app-cluster --service my-app-service --force-new-deployment
aws ecs update-service --cluster my-app-cluster --service my-app-frontend-service --force-new-deployment
```

### Check service health

```bash
# Service events (look for register/deregister patterns)
aws ecs describe-services --cluster my-app-cluster \
  --services my-app-service --query "services[0].events[:5]"

# Target health (what the ALB sees)
aws elbv2 describe-target-health --target-group-arn <TARGET_GROUP_ARN>
```

## Troubleshooting

| Symptom                  | Likely Cause                             | Diagnostic Command                                               |
| ------------------------ | ---------------------------------------- | ---------------------------------------------------------------- |
| 502 Bad Gateway          | Container not listening on expected port | `aws logs tail /ecs/my-app --since 10m`                          |
| 503 Service Unavailable  | No healthy targets / task still starting | `aws elbv2 describe-target-health --target-group-arn <ARN>`      |
| Tasks keep restarting    | Health check failing (crash loop)        | `aws ecs describe-services ... --query "services[0].events[:5]"` |
| ECS Exec fails           | Task started before exec was enabled     | `aws ecs update-service ... --force-new-deployment`              |
| Network error in browser | Frontend calling wrong backend URL       | Check browser DevTools Network tab                               |

## Tear Down

```bash
terraform destroy
```

## Security Considerations

- **Secrets:** MongoDB Atlas URI stored in AWS Secrets Manager, injected as env var at runtime
- **Network:** ECS tasks only accept traffic from the ALB (security group reference)
- **IAM:** Least-privilege roles — execution role for infra tasks, task role for app-level access
- **No SSH:** Container access via ECS Exec (SSM) — no open ports, no SSH keys
- **Logging:** All container output captured in CloudWatch with 30-day retention

## Cost Estimate (us-east-1)

| Resource                                  | Approximate Monthly Cost |
| ----------------------------------------- | ------------------------ |
| Fargate Backend (512 CPU, 1GB, 1 task)    | ~$18                     |
| Fargate Frontend (256 CPU, 512MB, 1 task) | ~$9                      |
| ALB                                       | ~$16 + data transfer     |
| CloudWatch Logs                           | ~$1-3                    |
| Secrets Manager (1 secret)                | ~$0.40                   |
| MongoDB Atlas (Flex/Free tier)            | $0                       |
| **Total**                                 | **~$45/month**           |

## Built With

- **Terraform** — Infrastructure as Code
- **AWS ECS Fargate** — Serverless container orchestration
- **AWS ALB** — Application Load Balancer with path-based routing
- **AWS Secrets Manager** — Secure credential storage
- **MongoDB Atlas** — Managed cloud database
- **Node.js / Express** — Backend REST API
- **React** — Frontend SPA
- **Nginx** — Production static file server
- **Docker** — Container packaging
