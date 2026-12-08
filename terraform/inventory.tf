locals {
  # The server node first, so plays over all hosts start with it.
  inventory_order = concat([var.server_node], sort([for name in keys(var.nodes) : name if name != var.server_node]))
}

resource "local_file" "ansible_inventory" {
  filename = "${path.module}/../ansible/inventory/hosts.yaml"
  content = templatefile("${path.module}/templates/hosts.yaml.tftpl", {
    nodes = [
      for name in local.inventory_order : {
        host        = "${name}.${data.cloudflare_zone.this["zetatwo_dev"].name}"
        name        = name
        role        = var.nodes[name].role
        public_ip   = hcloud_server.cluster_node[name].ipv4_address
        private_ip  = hcloud_server_network.cluster_node[name].ip
        private_mac = hcloud_server_network.cluster_node[name].mac_address
        labels      = var.nodes[name].labels
        taints      = var.nodes[name].taints
        # Only on zetatwo.dev/postgres nodes (volumes.tf).
        postgres_volume_device = try(hcloud_volume.postgres[name].linux_device, null)
      }
    ]
    server_node = var.server_node
    domains     = { for label, zone in data.cloudflare_zone.this : label => zone.name }
  })
}
