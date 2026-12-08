output "eip_address" {
  description = "Public EIP address of the NAT gateway (SSH entry point of the deployment)."
  value       = huaweicloud_vpc_eip.eip.address
}

output "ecs_private_ip" {
  description = "Private IP address of the ECS running the APM Cloud stack."
  value       = huaweicloud_compute_instance.ecs.network[0].fixed_ip_v4
}

output "ecs_availability_zone" {
  description = "Availability zone where the ECS was deployed."
  value       = local.availability_zone
}

output "ecs_image" {
  description = "Ubuntu public image used by the ECS."
  value       = local.selected_image.name
}

output "nat_gateway_id" {
  description = "ID of the public NAT gateway."
  value       = huaweicloud_nat_gateway.nat.id
}

output "route_table_id" {
  description = "ID of the VPC default route table associated with the ECS subnet (contains the 0.0.0.0/0 route to the NAT gateway)."
  value       = data.huaweicloud_vpc_route_table.default.id
}

output "default_route" {
  description = "Default route of the VPC route table (should point 0.0.0.0/0 to the NAT gateway)."
  value = [
    for route in data.huaweicloud_vpc_route_table.default.route :
    route if route.destination == "0.0.0.0/0"
  ]
}

output "ssh_command" {
  description = "SSH command for the ECS, using the NAT gateway EIP (allowed only from var.allowed_source_ip)."
  value       = "ssh root@${huaweicloud_vpc_eip.eip.address}"
}

output "access_info" {
  description = "Endpoints and first steps once the deployment is ready."
  value       = <<-EOT
  Wait ~5-10 minutes for the bootstrap to complete (log on the ECS: ${local.bootstrap_log}).

  SSH (only from allowed IP): ssh root@${huaweicloud_vpc_eip.eip.address}

  Once connected:
    cd ${local.app_directory}
    docker compose ps
    docker compose logs -f

  The application ports are bound to localhost inside the ECS; open them through SSH tunnels:
    Node-RED editor: ssh -L 1880:localhost:1880 root@${huaweicloud_vpc_eip.eip.address}  -> http://localhost:1880
    MES frontend:    ssh -L 8080:localhost:8080 root@${huaweicloud_vpc_eip.eip.address}  -> http://localhost:8080
    MES API docs:    ssh -L 8000:localhost:8000 root@${huaweicloud_vpc_eip.eip.address}  -> http://localhost:8000/docs
    Connect SSH tunnel: ssh -L 8080:localhost:8080 -L 8000:localhost:8000 -L 1880:localhost:1880 root@${huaweicloud_vpc_eip.eip.address}

  MES initial admin: admin@hacienda.local
  MES admin password: grep '^ADMIN_PASSWORD=' ${local.app_directory}/.env

  Traffic flow:
    ECS -> NAT gateway (SNAT, EIP ${huaweicloud_vpc_eip.eip.address}) -> MQTT broker / Docker Hub / GitHub / Ubuntu repositories
    SSH client -> EIP ${huaweicloud_vpc_eip.eip.address} -> NAT gateway (DNAT, TCP 22) -> ECS

  No inbound MQTT, Node-RED or MES ports are published.
  Bootstrap log: ${local.bootstrap_log}
  Application directory: ${local.app_directory}
  EOT
}
