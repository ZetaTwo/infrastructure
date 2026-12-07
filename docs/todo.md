# TODOs / deferred

A few things were deliberately dropped or deferred in the move from
Podman+Caddy to k3s, rather than carried over 1:1:

- **Finish the multi-node rollout.** node1 is migrated (2026-12-07): on
  the private network, on etcd, labelled as the storage and ServiceLB
  node, with Traefik pinned to it. Left:
  1. Push the `nodeSelector` changes (`k8s/postgres/`, `k8s/monitoring/`)
     and check that Postgres, Grafana, Loki and VictoriaMetrics restart
     on `cluster-node`.
  2. Add node2 as an agent and check: its InternalIP is 10.0.1.x, a pod on
     it reaches `postgres.postgres.svc.cluster.local`, node-exporter and
     Vector run there, only port 22 is open publicly, Traefik and svclb
     stay on node1. Then drill `just remove-node node2` and `make tf-apply`.
- **Rename node1's Kubernetes node from `cluster-node` to `node1`.** On
  2026-12-07 a config with `node-name: node1` registered a second node
  and caused an outage (fixed by reverting the name and deleting the ghost
  node, see [Nodes](cluster-setup.md#nodes)). Easiest after the Hetzner
  CSI stage, once no `local-path` volume is pinned to `cluster-node`.
  Before that it means recreating each volume pinned to `node1` (Retain
  first, same host path). Either way: drop `node_name` from node1 in
  `var.nodes` and expect every pod to restart. k3s keeps the etcd member
  name `node1-0a6f3715` (it already matches).
- **Detachable storage (Hetzner CSI).** A stand-alone stage, before and
  independent of an HA control plane. Install the Hetzner CSI driver
  (Flux HelmRelease, API token as a vaulted Secret) so volumes are Hetzner
  Volumes that follow their pod to any node in the same location. That
  drops the `zetatwo.dev/storage` pin, lets stateful pods survive a drain
  or a lost node, and takes the data step out of replacing the primary.
  To settle: migrating each existing `local-path` volume (restore from
  backup or rsync, with downtime per workload); every node that runs
  stateful pods must be in the Volumes' location (fsn1); cost (billed per
  GB, 10 GB minimum, a per-server attach limit) and sizing, since a
  Volume's size is a hard cap unlike `local-path`; setting the
  StorageClass per workload rather than changing the default, so scratch
  PVCs can stay on `local-path`.
- **Clustered Postgres.** CloudNativePG: one primary and streaming
  replicas spread across nodes, each on its own local volume (CNPG prefers
  local storage, so Postgres may stay on `local-path` after the CSI stage).
  To settle: failover is done by the operator through the API, so it only
  gives availability with an HA control plane; before that it gives
  replicas and faster rebuilds. Barman Cloud WAL archiving to the backups
  bucket gives point-in-time recovery, and could replace the `pg_dump`
  CronJobs. `ansible/roles/postgres`' SQL becomes CNPG managed roles and
  `Database` resources, if they can express the three-role grants. Apps
  move to the `<cluster>-rw` Service. Each replica costs a full copy of
  memory and disk.
- **HA control plane and ingress.** Three servers on etcd (node1 is
  already on etcd, so the others join it), and a Hetzner Load Balancer or
  similar in front of Traefik, so losing one node isn't an outage.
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
