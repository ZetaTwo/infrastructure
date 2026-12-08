# TODOs / deferred

A few things were deliberately dropped or deferred in the move from
Podman+Caddy to k3s, rather than carried over 1:1:

- **Finish the move to CloudNativePG.** Cut over 2026-12-08: the `pg`
  cluster (`k8s/postgres/cluster.yaml`) serves every app through the
  `postgres` Service, with WAL archiving, and a drain of the primary's
  node switched over in seconds. Left:
  1. From about 2026-12-11, once nothing points back at it: remove the old
     StatefulSet (`k8s/postgres/statefulset.yaml`), the `postgres-legacy`
     Service and its NetworkPolicy, the `bootstrap.initdb.import` and
     `externalClusters` from `cluster.yaml` (CNPG ignores them after the
     first bootstrap), and the `postgres-superuser` Secret and its vaulted
     password. Then delete the old volumes, `postgres/data-pg18-postgres-0`
     and the pre-Postgres-18 `postgres/data-postgres-0` (their reclaim
     policy is Delete, so deleting the claim deletes the files).
  2. Drill a point-in-time restore ([Backups](backups.md#point-in-time-restore))
     into a scratch cluster, and compare it against the live databases.
  3. Drill `just remove-node`'s path for a lost Postgres node
     ([Shared Postgres](app-setup.md#operating-the-cluster)), if node3 ever
     exists to rebuild on.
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
