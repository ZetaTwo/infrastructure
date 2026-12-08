# var.server_node: SSH, plus HTTP(S) for ingress (every app DNS record
# points at it, dns.tf).
resource "hcloud_firewall" "cluster_primary" {
  name = "cluster-primary-firewall"

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "22"
    source_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "80"
    source_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "443"
    source_ips = ["0.0.0.0/0", "::/0"]
  }
}

moved {
  from = hcloud_firewall.cluster_node
  to   = hcloud_firewall.cluster_primary
}

# Every node but var.server_node: no public ingress, so SSH only. Cluster
# traffic between nodes uses the private network (server.tf), which Cloud
# Firewalls don't filter.
resource "hcloud_firewall" "cluster_agent" {
  name = "cluster-agent-firewall"

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "22"
    source_ips = ["0.0.0.0/0", "::/0"]
  }
}
