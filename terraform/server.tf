resource "hcloud_ssh_key" "zetatwo" {
  name       = "zetatwo"
  public_key = file("${path.module}/files/zetatwo.pub")
}

resource "hcloud_server" "cluster_node" {
  for_each    = var.nodes
  name        = each.key
  server_type = coalesce(each.value.server_type, var.server_type)
  # Changing server_type rescales the server in place (powered off while it
  # runs). Keeping the disk leaves a later downgrade possible.
  keep_disk    = true
  location     = var.server_location
  image        = var.server_image
  ssh_keys     = [hcloud_ssh_key.zetatwo.id]
  firewall_ids = [each.key == var.server_node ? hcloud_firewall.cluster_primary.id : hcloud_firewall.cluster_agent.id]

  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
  }

  lifecycle {
    precondition {
      condition     = try(var.nodes[var.server_node].role, "") == "server"
      error_message = "var.server_node must name a node in var.nodes with role \"server\"."
    }
  }
}

moved {
  from = hcloud_server.cluster_node[0]
  to   = hcloud_server.cluster_node["node1"]
}

# Node-to-node traffic (k3s API, kubelet, flannel VXLAN) stays on this
# network. Hetzner Cloud Firewalls only filter public traffic, so nothing in
# firewall.tf opens these ports. Every node must be in this network zone.
resource "hcloud_network" "cluster" {
  name     = "cluster"
  ip_range = "10.0.0.0/16"
}

resource "hcloud_network_subnet" "cluster" {
  network_id   = hcloud_network.cluster.id
  type         = "cloud"
  network_zone = "eu-central"
  ip_range     = "10.0.1.0/24"
}

# A separate resource, not a network block on the server, so attaching an
# existing node never touches the server itself. The IP is auto-assigned and
# stays fixed while the attachment exists; ansible/roles/k3s brings the
# interface up if the OS hasn't.
resource "hcloud_server_network" "cluster_node" {
  for_each  = var.nodes
  server_id = hcloud_server.cluster_node[each.key].id
  subnet_id = hcloud_network_subnet.cluster.id
}

locals {
  # Every app DNS record points here (dns.tf): ingress enters through the
  # server node's Traefik.
  ingress_ip = hcloud_server.cluster_node[var.server_node].ipv4_address
}
