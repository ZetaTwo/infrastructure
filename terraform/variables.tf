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
  description = "Cluster nodes, by name (also the hostname, k3s node name and <name>.zetatwo.dev DNS record). role is \"server\" or \"agent\" (docs/cluster-setup.md#nodes). server_type overrides var.server_type for that node. labels and taints are Kubernetes node labels (key = value) and taints (\"key=value:Effect\"), applied by ansible/roles/k3s."
  type = map(object({
    role        = string
    server_type = optional(string)
    labels      = optional(map(string), {})
    taints      = optional(list(string), [])
  }))
  # zetatwo.dev/postgres: the nodes a CloudNativePG instance may run on, one
  # per node (k8s/postgres/cluster.yaml).
  # zetatwo.dev/aoe2-api: where aoe2-api's processes may run (k8s/aoe2-api).
  # zetatwo.dev/aoe2-api-replay-fetch: one replay downloader per node, each
  # adding one egress IP's worth of downloads
  # (k8s/aoe2-api/components/work-split/work-replay-fetch.yaml).
  # zetatwo.dev/aoe2-api-replay-process: where replays are parsed, the
  # CPU-heavy part, kept off the Postgres nodes
  # (k8s/aoe2-api/components/work-split/work-replay-process.yaml).
  # zetatwo.dev/aoe2-api-scan: one match id scanner per node, each using its
  # own egress IP; never on node2, whose IP the poller uses
  # (k8s/aoe2-api/components/work-split/scan.yaml).
  # zetatwo.dev/cpu-saturation-expected: batch work keeps the CPU busy, so
  # HighCPUUsage leaves the node out and ContainerCPUStarved watches it
  # instead (docs/monitoring.md#cpu-alerts).
  default = {
    node1 = {
      role        = "server"
      server_type = "cpx42"
      labels      = { "zetatwo.dev/postgres" = "true" }
    }
    node2 = {
      role        = "agent"
      server_type = "cpx42"
      labels = {
        "zetatwo.dev/postgres"                = "true"
        "zetatwo.dev/aoe2-api"                = "true"
        "zetatwo.dev/aoe2-api-replay-fetch"   = "true"
        "zetatwo.dev/cpu-saturation-expected" = "true"
      }
    }
    # Replay workers, added 2026-12-11: each downloads through its own
    # egress IP and parses what it can. They keep replay parsing off node2,
    # which holds the Postgres primary.
    # node3 and node4 are also servers, for a 3-member etcd with node1
    # (docs/cluster-setup.md#nodes): they hold no volumes.
    node3 = {
      role = "server"
      labels = {
        "zetatwo.dev/aoe2-api-scan"           = "true"
        "zetatwo.dev/aoe2-api-replay-fetch"   = "true"
        "zetatwo.dev/aoe2-api-replay-process" = "true"
        "zetatwo.dev/cpu-saturation-expected" = "true"
      }
    }
    node4 = {
      role = "server"
      labels = {
        "zetatwo.dev/aoe2-api-scan"           = "true"
        "zetatwo.dev/aoe2-api-replay-fetch"   = "true"
        "zetatwo.dev/aoe2-api-replay-process" = "true"
        "zetatwo.dev/cpu-saturation-expected" = "true"
      }
    }
    node5 = {
      role = "agent"
      labels = {
        "zetatwo.dev/aoe2-api-scan"           = "true"
        "zetatwo.dev/aoe2-api-replay-fetch"   = "true"
        "zetatwo.dev/aoe2-api-replay-process" = "true"
        "zetatwo.dev/cpu-saturation-expected" = "true"
      }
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

variable "postgres_volume_size" {
  description = "Size in GB of each zetatwo.dev/postgres node's Postgres Volume (volumes.tf). Grow only: Hetzner Volumes can't shrink."
  type        = number
  default     = 200
}

variable "server_image" {
  description = "Hetzner Cloud OS image. Verify current slug with `hcloud image list --type system`."
  type        = string
  default     = "ubuntu-26.04"
}
