# ==============================================================================
# Required variables - fill them in terraform.tfvars
# ==============================================================================

variable "ecs_password" {
  description = "Password used to log in to the ECS (root user). 8-26 characters, at least 3 of: uppercase, lowercase, digits, special characters."
  type        = string
  sensitive   = true
  nullable    = false

  validation {
    condition = (
      length(var.ecs_password) >= 8 &&
      length(var.ecs_password) <= 26 &&
      (
        (can(regex("[A-Z]", var.ecs_password)) ? 1 : 0) +
        (can(regex("[a-z]", var.ecs_password)) ? 1 : 0) +
        (can(regex("[0-9]", var.ecs_password)) ? 1 : 0) +
        (can(regex("[^A-Za-z0-9]", var.ecs_password)) ? 1 : 0)
      ) >= 3
    )
    error_message = "The ECS password must be 8-26 characters long and contain at least 3 of: uppercase letters, lowercase letters, digits, special characters."
  }
}

variable "allowed_source_ip" {
  description = "Single source IP (or /32 CIDR) of the machine that starts the communication. Only this IP is allowed to SSH the ECS. Example: 203.0.113.10/32."
  type        = string
  nullable    = false

  validation {
    condition     = can(cidrhost(var.allowed_source_ip, 0)) || can(cidrhost("${var.allowed_source_ip}/32", 0))
    error_message = "Must be a valid IPv4 address or CIDR, e.g. 203.0.113.10 or 203.0.113.10/32."
  }
}

# ==============================================================================
# Optional variables (sensible defaults)
# ==============================================================================

variable "github_repo_url" {
  description = "HTTPS URL of the Git repository cloned and deployed on the ECS."
  type        = string
  default     = "https://github.com/dcortesav/apm-cloud-project.git"
  nullable    = false

  validation {
    condition     = can(regex("^https://", var.github_repo_url))
    error_message = "The repository URL must start with https:// so it can be cloned through the NAT gateway on TCP 443."
  }
}

variable "github_branch" {
  description = "Git branch to clone and deploy on the ECS."
  type        = string
  default     = "main"
  nullable    = false

  validation {
    condition     = length(trimspace(var.github_branch)) > 0
    error_message = "The Git branch cannot be empty."
  }
}

variable "vpc_dns_servers" {
  description = "Huawei Cloud private DNS resolver addresses of the region. Used as the subnet DNS list and as the only allowed DNS egress destinations."
  type        = list(string)
  default     = ["100.125.1.250", "100.125.1.242"]
  nullable    = false

  validation {
    condition = (
      length(var.vpc_dns_servers) > 0 &&
      alltrue([for dns in var.vpc_dns_servers : can(cidrhost("${dns}/32", 0))])
    )
    error_message = "Each DNS server must be a valid IPv4 address, e.g. 100.125.1.250."
  }
}

variable "ecs_flavor" {
  description = "ECS flavor. Default: s7n.xlarge.2 (4 vCPUs, 8 GiB)."
  type        = string
  default     = "s7n.xlarge.2"
  nullable    = false
}

variable "system_disk_size" {
  description = "EVS system disk size of the ECS, in GB."
  type        = number
  default     = 60
  nullable    = false

  validation {
    condition     = var.system_disk_size >= 40 && var.system_disk_size <= 1024
    error_message = "The system disk size must be between 40 and 1024 GB."
  }
}

variable "bandwidth_size" {
  description = "Size of the EIP dedicated bandwidth, in Mbit/s (traffic billing mode). 100 Mbit/s speeds up the bootstrap image pulls; can be lowered again after deployment."
  type        = number
  default     = 100
  nullable    = false

  validation {
    condition     = var.bandwidth_size >= 1 && var.bandwidth_size <= 300
    error_message = "The bandwidth size must be between 1 and 300 Mbit/s."
  }
}

variable "availability_zone" {
  description = "Availability zone for the ECS. Leave empty ('') to automatically use the first available AZ of the region."
  type        = string
  default     = ""
  nullable    = false
}
