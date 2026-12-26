# TODOs / deferred

Known gaps, and work that is planned but not started.

- **Finish the move to CloudNativePG.** Cut over 2026-12-08: the `pg`
  cluster (`k8s/postgres/cluster.yaml`) serves every app through the
  `postgres` Service, with WAL archiving, and a drain of the primary's
  node switched over in seconds, and the old StatefulSet is gone. Left:
  1. Drill a point-in-time restore ([Backups](backups.md#point-in-time-restore))
     into a scratch cluster, and compare it against the live databases.
  2. Drill `just remove-node`'s path for a lost Postgres node
     ([Shared Postgres](app-setup.md#operating-the-cluster)), if node3 ever
     exists to rebuild on.
- **HA ingress.** The control plane has three servers, but every site
  enters through node1's Traefik. A Hetzner Load Balancer or similar in
  front of Traefik on several nodes, so losing one node isn't an outage.
  Monitoring can stay pinned to one node: it alerts about the cluster, so
  covering its loss is the off-cluster check's job
  ([Monitoring](monitoring.md#limitations)).
- **Hetzner CSI, only if needed.** Not planned: nothing needs a volume
  that moves between nodes, and its API token could do anything in the
  project. Postgres uses Terraform-attached Volumes instead
  ([Storage](app-setup.md#storage)), and monitoring is pinned to node1.
  Revisit if an app ever needs a single-instance volume that must follow
  its pod (for example files kept on disk), though object storage is
  usually the better answer there.
- **Repeat backup restore drills.** First drilled 2026-10-04 on
  canst-staging ([Backups](backups.md#restore)), but against a database
  with no user data yet. Repeat periodically, and once real data exists.
- **canst production.** Only `k8s/canst/overlays/staging/` exists. Production
  needs an overlay (`canst.zeta-two.com`, public), a `canst` database and
  environment entry, and its own secrets and backup target. The canst repo's
  release workflow already promotes `:<sha>` images to `vX.Y.Z` tags.
- **obfuscation-challenge production.** `k8s/obfuscation-challenge/overlays/production/`
  (app and sandbox namespaces, Ingress, backup CronJob) exists but isn't
  deployed. Missing: its entries in `k8s/kustomization.yaml` and
  `deploy-targets.toml`, an `obfuscation_challenge_production` database
  in `postgres_databases` with its vaulted passwords, its environment and
  secrets in `ansible/roles/obfuscation_challenge`, a `backup_targets`
  entry and restic password, its namespaces in
  `ghcr_pull_secret_namespaces`, and a DNS record.
