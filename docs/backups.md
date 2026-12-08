# Backups

The general strategy for any stateful app in this cluster — not specific
to one app. There's no live storage redundancy here (see
[Storage](#storage) below), so backups are the *only* recovery mechanism
for app data, not a defense-in-depth layer on top of something else.

## Storage

Every PVC-backed workload but Postgres (Grafana, Loki, VictoriaMetrics, and
any future stateful app) uses k3s's default `local-path` StorageClass:
host-path, on the local disk of the node that first ran its pod. There's
no CSI driver for detachable Hetzner Volumes, so a volume can't follow its
pod to another node, and losing the node loses the data.

The cluster can have several nodes ([Nodes](cluster-setup.md#nodes)), so
every stateful workload except Postgres pins itself to the storage node,
node1, labelled `zetatwo.dev/storage=true`:

```yaml
nodeSelector:
  zetatwo.dev/storage: "true"
```

Without it, a new PVC binds to whichever node its pod lands on first,
agents included. A new stateful app needs the same `nodeSelector` (for a
Helm chart, in its values). Removing a node with a volume on it is refused
by `just remove-node`.

Postgres instead keeps a copy on each of two nodes, by replication, each
on a Hetzner Volume that Terraform attaches to its node
([Storage](app-setup.md#storage)), so losing one node loses no data, and
its Volume survives too. There's no CSI driver: it would need a Hetzner
API token in the cluster that can do anything in the project.

## Strategy

`pg_dump` (or whatever an app's equivalent consistent-snapshot command is)
produces the dump; `restic` transports it to S3-compatible storage with
encryption, deduplication, and retention pruning built in. Restic is the
part that generalizes — a future non-Postgres stateful app reuses the
exact same CronJob/Ansible pattern, only its dump command differs.

Each app's database gets a **nightly logical dump** this way. The shared
Postgres as a whole also has **continuous WAL archiving** with weekly base
backups ([Postgres](#postgres)), so losing both Postgres nodes loses about
a minute of writes, not a day, and any moment of the last 7 days can be
restored. aoe2-api has no dump yet, so archiving is its only backup. The dumps stay for what archiving does badly: restoring or
copying a single app's database.

## Bucket

A dedicated Hetzner Object Storage bucket, separate from the Terraform
state bucket (different retention/lifecycle, keeps arbitrary backup blobs
away from Terraform's state-locking traffic). Bootstrap steps:
[Cluster setup](cluster-setup.md#one-time-backups-bucket-bootstrap).

## Credentials

Two tiers, mirroring the existing "shared low-sensitivity credential +
per-app isolated secret" pattern already used for `ghcr_pull_token`:

- **Shared**: one S3 access/secret key pair for the bucket
  (`backups_s3_access_key`/`backups_s3_secret_key` in
  `ansible/group_vars/all/backups.yml`), reused by every app's backup CronJob.
- **Per-app**: each app gets its own restic repository (its own path
  prefix within the bucket) and its own unique `RESTIC_PASSWORD`. Even
  though every app shares bucket-level S3 access, apps can't read, restore,
  or prune each other's backups — different path, different encryption
  key.

Wiring: `ansible/roles/backups/tasks/main.yml` loops over `backup_targets`
(`ansible/group_vars/all/backups.yml`) and
applies one `<app>-backup-secrets` Secret per entry, containing
`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` (restic reads these natively
for its S3 backend), and `RESTIC_PASSWORD`. An entry with a `postgres:`
block (a database on the [shared Postgres](app-setup.md#shared-postgres))
also gets `PGHOST`, `PGUSER`, `PGDATABASE` and `PGPASSWORD`, so a plain
`pg_dump` connects as that database's `<db>_backup` role — read-only, not
the app's own runtime role — so no superuser credential, and no write
access, ever reaches an app namespace.

## Adding backups for a new stateful app

1. Generate a restic password (32 random bytes is plenty) and vault-encrypt
   it as `<app>_restic_password`:
   ```sh
   python3 -c "import secrets, base64; print(base64.urlsafe_b64encode(secrets.token_bytes(32)).decode())" \
     | ansible-vault encrypt_string --stdin-name <app>_restic_password \
       --vault-password-file ansible/.vault_pass
   ```
   Append the resulting block to the app's `ansible/group_vars/all/<app>.yml`.
2. Add an entry to `backup_targets`, pointing `postgres.user` at the
   database's `<db>_backup` role (from `postgres_databases` —
   [Shared Postgres](app-setup.md#shared-postgres)):
   ```yaml
   backup_targets:
     - name: <app>
       namespace: <namespace>
       restic_password: "{{ <app>_restic_password }}"
       postgres:                          # only for a shared-Postgres database
         database: <db>                   # its postgres_databases name
         user: <db>_backup                # that entry's read-only role
         password: "{{ <db>_backup_db_password }}"
   ```
3. `just ansible-apply` — creates `<app>-backup-secrets` in the app's
   namespace.
4. Add a CronJob to the app's own `k8s/<app>/` directory, adapted from the
   template below. `git push`; Flux reconciles it like anything else.

### CronJob template

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: <app>-backup
  namespace: <namespace>
spec:
  schedule: "0 3 * * *"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 1
      template:
        spec:
          restartPolicy: Never
          containers:
            - name: backup
              image: alpine:3.24
              envFrom:
                - secretRef:
                    name: <app>-backup-secrets
              env:
                - name: RESTIC_REPOSITORY
                  value: s3:https://fsn1.your-objectstorage.com/zetatwo-infra-backups/<app>
              command:
                - sh
                - -c
                - |
                  set -eu
                  # Matches Vector's parse_app_json transform (vector.yaml)
                  # so a failure posts to Discord through the existing
                  # log-based alerting path — no new alerting infra.
                  trap 'echo "{\"level\":\"ERROR\",\"message\":\"<app> backup failed\"}"' ERR

                  apk add --no-cache postgresql18-client restic >/dev/null

                  # Initializes the restic repository on the very first run.
                  restic cat config >/dev/null 2>&1 || restic init

                  # Connection details come from the PG* variables in
                  # <app>-backup-secrets.
                  pg_dump -Fc \
                    | restic backup --stdin --stdin-filename dump.dump --host <app>

                  restic forget --prune \
                    --keep-daily 14 --keep-weekly 8 --keep-monthly 6
                  restic check
```

Give the pod template a label `app: <app>-backup` (under
`jobTemplate.spec.template.metadata.labels`), so a failure's Discord alert
names it. `k8s/canst/overlays/staging/backup-cronjob.yaml` is a working
example. Adjust the `pg_dump` line (or replace it entirely) for whatever the app's
own consistent-snapshot command is — the restic/CronJob/Ansible plumbing
around it stays the same for any future stateful app.

## Postgres

The CloudNativePG cluster ([Shared Postgres](app-setup.md#shared-postgres))
archives itself through the Barman Cloud plugin (`ansible/roles/cnpg`), to
`s3://zetatwo-infra-backups/cnpg/pg/` (`k8s/postgres/cluster.yaml`'s
`ObjectStore`, with the shared bucket credentials as `pg-backup-s3`):

- **WAL:** every finished 16 MB WAL segment, or every 5 minutes when
  there are writes, gzipped.
- **Base backups:** a full copy of the data directory every Sunday
  (`ScheduledBackup` `pg-weekly`), taken from the primary while it runs.
- **Retention:** 7 days (`retentionPolicy`): any moment in the last
  week can be restored. Barman keeps the newest base backup older than
  that and all WAL after it, so the bucket holds 7–14 days. Shortened
  from 30 on 2026-12-08, when aoe2-api's backfill wrote several GB of
  WAL an hour.

Alerts: `PostgresWALArchivingFailing` and `PostgresBaseBackupStale`
([Monitoring](monitoring.md#alerting)). `k3s kubectl -n postgres get
backups` lists the base backups.

### Point-in-time restore

Restore into a **new** cluster, alongside the live one, then decide what
to do with it: copy data back, or point the `postgres` Service at it.
Apply on node1 (`k3s kubectl apply -f`), with the target time in UTC:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: pg-restore
  namespace: postgres
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie   # as in cluster.yaml
  storage:
    storageClass: local-path   # scratch, on the root disk: check it has room
    size: 10Gi
  affinity:
    nodeSelector:
      zetatwo.dev/postgres: "true"
  bootstrap:
    recovery:
      source: pg
      recoveryTarget:
        targetTime: "2026-12-08 12:00:00+00"   # omit to replay all archived WAL
  externalClusters:
    - name: pg
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: pg-backups
          serverName: pg
```

It has no `plugins:` WAL archiver, so it never writes into the live
cluster's archive. Roles, passwords, databases and grants come back as
they were at that time. Delete it when done
(`k3s kubectl -n postgres delete cluster pg-restore`, which deletes its
volume too). If both Postgres nodes are gone, the same works with the
restored cluster named `pg` (and `serverName: pg` kept as the source):
give it a different `ObjectStore` path, or archive under another
`serverName`, because the plugin refuses to archive into a non-empty one.

Not drilled yet (`docs/todo.md`).

## Restore

```sh
export RESTIC_REPOSITORY=s3:https://fsn1.your-objectstorage.com/zetatwo-infra-backups/<app>
export AWS_ACCESS_KEY_ID=...      # backups_s3_access_key
export AWS_SECRET_ACCESS_KEY=...  # backups_s3_secret_key
export RESTIC_PASSWORD=...        # <app>_restic_password

restic snapshots                       # list available backups
restic dump latest dump.dump > dump.dump
pg_restore -h <host> -U <user> -d <db> --clean dump.dump
```

For a database on the shared Postgres, reach it with
`kubectl port-forward -n postgres svc/postgres 5432:5432` and restore as
the database's owner (`-h 127.0.0.1 -U <db>_migrate -d <db>`). For a drill,
restore into a scratch database instead: create it with `psql` in the
primary ([Shared Postgres](app-setup.md#operating-the-cluster)),
`CREATE DATABASE <db>_restore_test OWNER <db>_migrate`, and drop it
afterwards.

First drilled 2026-10-04 against canst-staging: `restic dump latest`
from the bucket, `pg_restore` into a scratch database on the shared
Postgres, schema/migrations/collation matched the live database. Repeat
the drill periodically (`docs/todo.md`), ideally once the database holds
real data.
