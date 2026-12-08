# APM Cloud — Terraform Deployment

This project deploys the APM Cloud application stack to Huawei Cloud.

It creates a private network, a single Ubuntu server, and a public NAT gateway with an Elastic IP. During first boot, the server installs Docker and starts the application with Docker Compose.

The stack includes:

- Node-RED
- PostgreSQL database
- MES/ERP web application (FastAPI backend + React frontend)

## Deploy

1. Copy `terraform.tfvars.template` to `terraform.tfvars` and set `ecs_password` and `allowed_source_ip`.
2. Run `terraform init` and `terraform apply`.
3. Wait about 5–10 minutes for the server to finish its automatic setup.
4. Use the `ssh_command` output to connect. Node-RED and the MES/ERP are reached through SSH tunnels (see the `access_info` output).

## Requirements

- Terraform 1.5 or newer
- Huawei Cloud credentials in `HW_ACCESS_KEY` and `HW_SECRET_KEY`

All resources are pay-per-use. Run `terraform destroy` to remove them when no longer needed.
