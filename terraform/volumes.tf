# The shared Postgres's data (k8s/postgres/cluster.yaml): one Hetzner
# Volume per zetatwo.dev/postgres node, mounted at /var/lib/pgdata by
# ansible/roles/postgres_volume and used through a static local PV
# (k8s/postgres/volumes.yaml). Terraform owns them, not a CSI driver, so no
# Hetzner token lives in the cluster.
#
# Growing one: raise postgres_volume_size, tf-apply, then
# `just ansible-apply postgres_volume` grows the filesystem. Both online.
# Volumes can't shrink.
locals {
  postgres_nodes = toset([
    for name, node in var.nodes : name
    if lookup(node.labels, "zetatwo.dev/postgres", "") == "true"
  ])
}

resource "hcloud_volume" "postgres" {
  for_each = local.postgres_nodes
  name     = "pg-${each.key}"
  size     = var.postgres_volume_size
  location = var.server_location
  format   = "ext4"
  # The database lives here: a destroy (a node renamed or unlabelled, a
  # stray terraform change) must fail until protection is lifted by hand.
  delete_protection = true
}

resource "hcloud_volume_attachment" "postgres" {
  for_each  = local.postgres_nodes
  volume_id = hcloud_volume.postgres[each.key].id
  server_id = hcloud_server.cluster_node[each.key].id
  # Mounted by Ansible at a fixed path, not by Hetzner's automount.
  automount = false
}
