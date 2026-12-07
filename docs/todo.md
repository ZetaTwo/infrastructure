# TODOs / deferred

A few things were deliberately dropped or deferred in the move from
Podman+Caddy to k3s, rather than carried over 1:1:

- **Finish the multi-node rollout.** node1 is migrated (2026-12-07): on
  the private network, on etcd, labelled as the storage and ServiceLB
  node, with Traefik pinned to it, and the stateful workloads pinned to
  it. Left: add node2 as an agent and check: its InternalIP is 10.0.1.x,
  a pod on it reaches `postgres.postgres.svc.cluster.local`,
  node-exporter and Vector run there, only port 22 is open publicly,
  Traefik and svclb stay on node1. Then drill `just remove-node node2`.
  node2 stays afterwards, as the second Postgres node (below).
- **Clustered Postgres.** CloudNativePG: one primary and a streaming
  replica, each on its own `local-path` volume on its own node (node1
  and node2, required anti-affinity, a label of their own rather than
  `zetatwo.dev/storage`). Replication is Postgres', so no volume ever
  needs to move: a lost replica is rebuilt on another node from the
  primary, a lost primary is replaced by promoting the replica, and a
  drain switches over first. Failover is done by the operator through
  the API, so it covers losing any node but node1; losing node1 needs
  the HA control plane (below). To settle: Barman Cloud WAL archiving to
  the backups bucket gives point-in-time recovery, and could replace the
  `pg_dump` CronJobs. `ansible/roles/postgres`' SQL becomes CNPG managed
  roles and `Database` resources, if they can express the three-role
  grants. Apps move to the `<cluster>-rw` Service. `just drain-node` and
  `remove-node` refuse while any `local-path` volume is on the node, so
  they need to let a CNPG instance through (or say to remove it first).
  Each replica costs a full copy of memory and disk. Then delete the old
  pre-Postgres-18 volume `postgres/data-postgres-0`, unused since the
  upgrade, if it hasn't gone already.
- **HA control plane and ingress.** Three servers on etcd (node1 is
  already on etcd, so the others join it), and a Hetzner Load Balancer or
  similar in front of Traefik, so losing one node isn't an outage.
  Monitoring can stay pinned to one node: it alerts about the cluster, so
  covering its loss is the off-cluster check's job
  ([Monitoring](monitoring.md#limitations)).
- **Rename node1's Kubernetes node from `cluster-node` to `node1`.** On
  2026-12-07 a config with `node-name: node1` registered a second node
  and caused an outage (fixed by reverting the name and deleting the ghost
  node, see [Nodes](cluster-setup.md#nodes)). `local-path` volumes are
  pinned to the node name, and the pin can't be edited, so: set every
  volume on node1 to Retain, delete its PVC and PV, and recreate both
  pinned to `node1` with the same host path. Then drop `node_name` from
  node1 in `var.nodes`, set the OS hostname to `node1`, apply, delete the
  old `cluster-node` Node (stripping its etcd label and annotations first,
  as on 2026-12-07, or k3s removes the etcd member), and expect every pod
  to restart. About ten minutes of downtime. k3s keeps the etcd member
  name `node1-0a6f3715`, which already matches.
- **Hetzner CSI, only if needed.** Not planned: nothing needs a volume
  that moves between nodes. Monitoring is pinned to node1 and Postgres
  replicates itself. Revisit if an app ever needs a single-instance
  volume that must survive its node (for example files kept on disk),
  though object storage is usually the better answer there.
- **Repeat backup restore drills.** First drilled 2026-10-04 on
  canst-staging ([Backups](backups.md#restore)), but against a database
  with no user data yet. Repeat periodically, and once real data exists.
- **aoe2tm production** (Gather Point, `setgatherpoint.com`), live since
  v0.1.0 (2026-11-24), in the closed beta; Postmark verified, first admin
  granted. Left: log in once with each provider.
- **canst production.** Only `k8s/canst/overlays/staging/` exists. Production
  needs an overlay (`canst.zeta-two.com`, public), a `canst` database and
  environment entry, and its own secrets and backup target. The canst repo's
  release workflow already promotes `:<sha>` images to `vX.Y.Z` tags.
