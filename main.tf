# ==============================================================================
# Data sources: availability zones and public Ubuntu images
# ==============================================================================

# Available AZs in la-north-2.
data "huaweicloud_availability_zones" "available" {
  state = "available"
}

# Public Ubuntu server images (x86), newest first.
data "huaweicloud_images_images" "ubuntu" {
  visibility     = "public"
  os             = "Ubuntu"
  architecture   = "x86"
  name_regex     = "Ubuntu [0-9]+\\.04"
  sort_key       = "created_at"
  sort_direction = "desc"
}

locals {
  # First available AZ, unless overridden through a variable.
  availability_zone = var.availability_zone != "" ? var.availability_zone : data.huaweicloud_availability_zones.available.names[0]

  # Image selection: prefer Ubuntu 24.04, fall back to Ubuntu 22.04, then to
  # any other Ubuntu version available in the region.
  ubuntu_images = [
    for img in data.huaweicloud_images_images.ubuntu.images : img
    if !can(regex("ARM", upper(img.name)))
  ]
  ubuntu_2404 = [for img in local.ubuntu_images : img if can(regex("^Ubuntu 24\\.04", img.name))]
  ubuntu_2204 = [for img in local.ubuntu_images : img if can(regex("^Ubuntu 22\\.04", img.name))]

  selected_image = (
    length(local.ubuntu_2404) > 0 ? local.ubuntu_2404[0] :
    length(local.ubuntu_2204) > 0 ? local.ubuntu_2204[0] :
    local.ubuntu_images[0]
  )

  # allowed_source_ip normalized to CIDR notation (append /32 to a bare IP).
  allowed_source_cidr = can(cidrhost(var.allowed_source_ip, 0)) ? var.allowed_source_ip : "${var.allowed_source_ip}/32"

  app_directory = "/opt/apm-cloud-project"
  bootstrap_log = "/var/log/apm-cloud-bootstrap.log"
}

# ==============================================================================
# Network: VPC and subnet
# ==============================================================================

resource "huaweicloud_vpc" "vpc" {
  name = "apm-cloud-vpc"
  cidr = "172.16.0.0/16"
}

resource "huaweicloud_vpc_subnet" "subnet" {
  name              = "apm-cloud-subnet"
  cidr              = "172.16.1.0/24"
  gateway_ip        = "172.16.1.1"
  vpc_id            = huaweicloud_vpc.vpc.id
  availability_zone = local.availability_zone

  # Huawei Cloud private DNS resolvers of the region. They are also used by the
  # security group rules that allow DNS egress.
  dns_list = var.vpc_dns_servers
}

# ==============================================================================
# Security group: apm-cloud-sg
#   Inbound:
#     - TCP 22 (SSH) from the single allowed source IP only.
#     No inbound rules for 1880, 1883 or 8080: Node-RED, MQTT and the MES are
#     reached through an SSH tunnel, and the MQTT client only connects outbound.
#   Outbound:
#     - TCP 1883 to 0.0.0.0/0 for the MQTT client (publish/subscribe).
#     - UDP/TCP 53 to the VPC DNS resolvers.
#     - TCP 443 to 0.0.0.0/0 for Docker, Git and OS updates.
#     - TCP 80 to 169.254.0.0/16 so Cloud-Init can read the ECS metadata.
#   Security groups are stateful, so reply traffic of allowed flows is
#   automatically permitted.
# ==============================================================================

resource "huaweicloud_networking_secgroup" "apm_sg" {
  name                 = "apm-cloud-sg"
  description          = "Security group for the APM Cloud ECS behind the public NAT gateway"
  delete_default_rules = true
}

resource "huaweicloud_networking_secgroup_rule" "allow_ssh" {
  security_group_id = huaweicloud_networking_secgroup.apm_sg.id
  description       = "Allow SSH (TCP 22) from the allowed source IP only"
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  ports             = "22"
  remote_ip_prefix  = local.allowed_source_cidr
}

resource "huaweicloud_networking_secgroup_rule" "allow_mqtt_egress" {
  security_group_id = huaweicloud_networking_secgroup.apm_sg.id
  description       = "Allow MQTT publish/subscribe (TCP 1883) to the broker"
  direction         = "egress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  ports             = "1883"
  remote_ip_prefix  = "0.0.0.0/0"
}

resource "huaweicloud_networking_secgroup_rule" "allow_dns_udp_egress" {
  for_each = toset(var.vpc_dns_servers)

  security_group_id = huaweicloud_networking_secgroup.apm_sg.id
  description       = "Allow DNS (UDP 53) to the VPC resolver ${each.value}"
  direction         = "egress"
  ethertype         = "IPv4"
  protocol          = "udp"
  ports             = "53"
  remote_ip_prefix  = "${each.value}/32"
}

resource "huaweicloud_networking_secgroup_rule" "allow_dns_tcp_egress" {
  for_each = toset(var.vpc_dns_servers)

  security_group_id = huaweicloud_networking_secgroup.apm_sg.id
  description       = "Allow DNS (TCP 53) to the VPC resolver ${each.value}"
  direction         = "egress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  ports             = "53"
  remote_ip_prefix  = "${each.value}/32"
}

resource "huaweicloud_networking_secgroup_rule" "allow_https_egress" {
  security_group_id = huaweicloud_networking_secgroup.apm_sg.id
  description       = "Allow HTTPS (TCP 443) for Docker, Git and OS updates"
  direction         = "egress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  ports             = "443"
  remote_ip_prefix  = "0.0.0.0/0"
}

resource "huaweicloud_networking_secgroup_rule" "allow_metadata_egress" {
  security_group_id = huaweicloud_networking_secgroup.apm_sg.id
  description       = "Allow Cloud-Init to read ECS metadata (TCP 80 to the link-local metadata service)"
  direction         = "egress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  ports             = "80"
  remote_ip_prefix  = "169.254.0.0/16"
}

# ==============================================================================
# EIP: dedicated bandwidth (PER), dynamic BGP (5_bgp), billed by traffic,
# pay-per-use. The EIP belongs to the NAT gateway (SNAT/DNAT rules), not to the
# ECS: the ECS only has a private IP.
# ==============================================================================

resource "huaweicloud_vpc_eip" "eip" {
  name          = "apm-cloud-eip"
  charging_mode = "postPaid" # pay-per-use

  publicip {
    type = "5_bgp" # dynamic BGP
  }

  bandwidth {
    name        = "apm-cloud-bw"
    share_type  = "PER" # dedicated bandwidth
    size        = var.bandwidth_size
    charge_mode = "traffic" # billed by traffic (pay-per-use)
  }
}

# ==============================================================================
# Public NAT gateway: Small spec, pay-per-use
#   - SNAT lets the ECS (private IP only) reach MQTT brokers, Docker Hub,
#     GitHub and the Ubuntu repositories through the EIP.
#   - The only DNAT rule forwards SSH (TCP 22) to the ECS; no other inbound
#     ports are published.
# ==============================================================================

resource "huaweicloud_nat_gateway" "nat" {
  name          = "apm-cloud-nat"
  description   = "Public NAT gateway in front of the APM Cloud ECS"
  spec          = "1" # Small
  vpc_id        = huaweicloud_vpc.vpc.id
  subnet_id     = huaweicloud_vpc_subnet.subnet.id
  charging_mode = "postPaid" # pay-per-use
}

# SNAT: all traffic from the ECS subnet leaves through the NAT EIP.
resource "huaweicloud_nat_snat_rule" "snat" {
  nat_gateway_id = huaweicloud_nat_gateway.nat.id
  floating_ip_id = huaweicloud_vpc_eip.eip.id
  source_type    = 0 # VPC scenario: the ECS subnet is the SNAT source
  subnet_id      = huaweicloud_vpc_subnet.subnet.id
  description    = "SNAT for the APM Cloud ECS outbound traffic"
}

# ==============================================================================
# Route table: the subnet uses the VPC default route table. When the first
# public NAT gateway of a VPC is created, Huawei Cloud automatically adds the
# 0.0.0.0/0 route pointing to that NAT gateway to the default route table.
# No huaweicloud_vpc_route resource is declared on purpose: the route is
# managed by the NAT gateway service and creating it again would fail with
# VPC.2812 ("route destination already exists"). The data source and the check
# below make the implicit route visible and verify it after NAT creation.
# ==============================================================================

data "huaweicloud_vpc_route_table" "default" {
  vpc_id = huaweicloud_vpc.vpc.id

  depends_on = [huaweicloud_nat_gateway.nat]
}

check "nat_default_route" {
  assert {
    condition = (
      contains(data.huaweicloud_vpc_route_table.default.subnets, huaweicloud_vpc_subnet.subnet.id) &&
      anytrue([
        for route in data.huaweicloud_vpc_route_table.default.route :
        route.destination == "0.0.0.0/0" && route.type == "nat" && route.nexthop == huaweicloud_nat_gateway.nat.id
      ])
    )
    error_message = "The subnet is not associated with the VPC default route table, or the table lacks the 0.0.0.0/0 route to the public NAT gateway."
  }
}

# ==============================================================================
# ECS: s7n.xlarge.2 (4 vCPUs, 8 GiB), 60 GB system disk, Ubuntu public image,
# password login, pay-per-use. The ECS has only a private IP. Its user_data
# installs Docker Engine + Docker Compose, clones the main branch of the APM
# Cloud repository and starts the application with docker compose.
# ==============================================================================

resource "huaweicloud_compute_instance" "ecs" {
  name                        = "apm-cloud-ecs"
  image_id                    = local.selected_image.id
  flavor_id                   = var.ecs_flavor
  availability_zone           = local.availability_zone
  security_group_ids          = [huaweicloud_networking_secgroup.apm_sg.id]
  system_disk_type            = "SSD"
  system_disk_size            = var.system_disk_size
  admin_pass                  = var.ecs_password
  delete_disks_on_termination = true
  agent_list                  = "ces"      # Cloud Eye monitoring only; HSS disabled
  charging_mode               = "postPaid" # pay-per-use

  network {
    uuid = huaweicloud_vpc_subnet.subnet.id
  }

  tags = {
    app = "apm-cloud"
  }

  user_data = <<-EOT
  #!/bin/bash
  set -euo pipefail

  # NOTE: when user_data is injected, Cloud-Init ignores the admin_pass of the
  # ECS API, so the login password is (re)applied here. The password is
  # base64-encoded by Terraform so special characters survive the injection.
  ROOT_PASSWORD="$(printf '%s' '${base64encode(var.ecs_password)}' | base64 -d)"
  echo "root:$ROOT_PASSWORD" | chpasswd

  LOG="${local.bootstrap_log}"
  exec > >(tee -a "$LOG") 2>&1

  echo "[$(date)] APM Cloud bootstrap: start"

  export DEBIAN_FRONTEND=noninteractive

  # The security group only allows TCP 443 for OS traffic, so force the Ubuntu
  # apt repositories to HTTPS before the first apt-get update.
  find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) -exec sed -i 's|http://|https://|g' {} +

  # ---- Base packages ----
  apt-get update -y
  apt-get install -y ca-certificates curl gnupg git openssl

  # ---- Install Docker Engine and the Docker Compose plugin ----
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg
  UBUNTU_CODENAME=$(. /etc/os-release && echo "$VERSION_CODENAME")
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $UBUNTU_CODENAME stable" > /etc/apt/sources.list.d/docker.list
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker

  echo "[$(date)] Docker installed: $(docker --version)"
  echo "[$(date)] Docker Compose installed: $(docker compose version)"

  # ---- Clone the main branch of the APM Cloud repository ----
  APP_DIR="${local.app_directory}"
  rm -rf "$APP_DIR"
  git clone --branch "${var.github_branch}" --depth 1 "${var.github_repo_url}" "$APP_DIR"
  cd "$APP_DIR"

  # ---- Per-machine .env (secrets generated locally, never committed) ----
  # Keep an existing .env untouched on reruns: changing POSTGRES_PASSWORD after
  # the database volume was initialized would break the database connection.
  if [ ! -f .env ]; then
  cat > .env << ENVEOF
  TZ=America/Bogota
  NODE_RED_CREDENTIAL_SECRET=$(openssl rand -base64 32)
  POSTGRES_DB=apm
  POSTGRES_USER=apm
  POSTGRES_PASSWORD=$(openssl rand -hex 24)
  JWT_SECRET=$(openssl rand -hex 48)
  ADMIN_EMAIL=admin@hacienda.local
  ADMIN_PASSWORD=$(openssl rand -hex 16)
  DEMO_ACCESS=false
  MQTT_URL=mqtt://mqtt-dashboard.com:1883
  VITE_API_URL=
  CORS_ORIGINS=http://localhost:8080,http://127.0.0.1:8080
  MES_BIND_ADDR=127.0.0.1
  ENVEOF
  chmod 600 .env
  fi

  # Node-RED runs as UID 1000 and writes to its bind mount.
  if [ -d node-red-data ]; then
    chown -R 1000:1000 node-red-data
  fi

  # ---- Build and start the stack with retries ----
  MAX_RETRIES=5
  COUNT=0
  deploy_ok=0

  until [ $COUNT -ge $MAX_RETRIES ]; do
    if docker compose up -d --build; then
      deploy_ok=1
      break
    fi
    COUNT=$((COUNT + 1))
    echo "[$(date)] docker compose failed (attempt $COUNT/$MAX_RETRIES), retrying in 30s..."
    sleep 30
  done

  if [ $deploy_ok -eq 0 ]; then
    echo "[$(date)] FATAL: docker compose failed after $MAX_RETRIES attempts"
    docker compose ps -a || true
    docker compose logs --tail=100 || true
    exit 1
  fi

  echo "--- Container status ---"
  docker compose ps

  echo "[$(date)] APM Cloud bootstrap: done"
  EOT

  # The bootstrap needs the NAT path (SNAT + the default 0.0.0.0/0 route that
  # the NAT gateway registers in the VPC default route table) to install
  # packages and clone the repository, so those resources must exist first.
  depends_on = [
    huaweicloud_nat_gateway.nat,
    huaweicloud_nat_snat_rule.snat,
  ]
}

# ==============================================================================
# DNAT: the only inbound rule required. SSH (TCP 22) to the NAT EIP is
# forwarded to the private-only ECS; the security group restricts the source
# to the allowed IP. MQTT is outbound-only, so there is no MQTT DNAT rule.
# ==============================================================================

resource "huaweicloud_nat_dnat_rule" "ssh" {
  nat_gateway_id        = huaweicloud_nat_gateway.nat.id
  floating_ip_id        = huaweicloud_vpc_eip.eip.id
  port_id               = huaweicloud_compute_instance.ecs.network[0].port
  protocol              = "tcp"
  internal_service_port = 22
  external_service_port = 22
  description           = "SSH access to the APM Cloud ECS (TCP 22)"
}
