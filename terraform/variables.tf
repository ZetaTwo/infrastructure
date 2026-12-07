variable "hcloud_token" {
  description = "Hetzner Cloud API token (Read & Write). Provided via secrets.auto.tfvars, never committed."
  type        = string
  sensitive   = true
}

variable "cloudflare_api_token" {
  description = "Cloudflare API token scoped to every zone referenced in cloudflare_zones. Provided via secrets.auto.tfvars, never committed."
  type        = string
  sensitive   = true
}

variable "cloudflare_zones" {
  description = "Cloudflare zone IDs, keyed by an arbitrary label used to reference each zone elsewhere (DNS records, Ansible inventory vars). Domain names are looked up from the Cloudflare API via data.cloudflare_zone, not stored here. e.g. { zetatwo_com = \"...\", zetatwo_dev = \"...\" }."
  type        = map(string)
}

variable "nodes" {
  description = "Cluster nodes, by name (also the hostname, k3s node name and <name>.zetatwo.dev DNS record). role is \"server\" or \"agent\" (docs/cluster-setup.md#nodes). server_type overrides var.server_type for that node. node_name overrides the Kubernetes node name (docs/cluster-setup.md#nodes). labels and taints are Kubernetes node labels (key = value) and taints (\"key=value:Effect\"), applied by ansible/roles/k3s."
  type = map(object({
    role        = string
    server_type = optional(string)
    node_name   = optional(string)
    labels      = optional(map(string), {})
    taints      = optional(list(string), [])
  }))
  # zetatwo.dev/postgres: the nodes a CloudNativePG instance may run on, one
  # per node (k8s/postgres/cluster.yaml).
  default = {
    node1 = {
      role = "server"
      # Registered in Kubernetes before nodes were named after var.nodes.
      node_name = "cluster-node"
      labels    = { "zetatwo.dev/postgres" = "true" }
    }
    node2 = {
      role   = "agent"
      labels = { "zetatwo.dev/postgres" = "true" }
    }
  }

  validation {
    condition     = alltrue([for node in values(var.nodes) : contains(["server", "agent"], node.role)])
    error_message = "Each node's role must be \"server\" or \"agent\"."
  }
}

variable "server_node" {
  description = "The k3s server that is the cluster's API, ingress and storage node: every app DNS record points at it, and Ansible's cluster-wide roles run on it. Must be a node with role \"server\"."
  type        = string
  default     = "node1"
}

variable "server_type" {
  description = "Hetzner Cloud server type."
  type        = string
  default     = "cpx22"
}

variable "server_location" {
  description = "Hetzner Cloud datacenter location."
  type        = string
  default     = "fsn1"
}

variable "server_image" {
  description = "Hetzner Cloud OS image. Verify current slug with `hcloud image list --type system`."
  type        = string
  default     = "ubuntu-26.04"
}
