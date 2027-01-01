# Cluster setup

Provisioning the VPS and the base cluster (Terraform + Ansible), accessing
it afterward, and the admin login. For deploying apps onto an already-set-up
cluster, see [App setup](app-setup.md).

## One-time setup

These steps only need to be done once (or again from scratch on a new
machine, restoring the two secret files from your password manager).

### 1. Hetzner Cloud API token

Hetzner Cloud Console → your project → **Security → API Tokens** → generate a
token with **Read & Write** permission.

### 2. Cloudflare API token

Cloudflare dashboard → **My Profile → API Tokens → Create Token** (or an
account-owned token, `cfat_…`; both work), scoped to both `zeta-two.com` and
`zetatwo.dev` zones, with **Zone → DNS → Edit** (the "Edit zone DNS"
template) and **Zone → Zone → Read** (for `terraform/data.tf`'s zone
lookup). One token per zone also works, but `terraform/providers.tf` only
expects a single `cloudflare_api_token`.

Note the two zone IDs while you're there (zone overview page, right-hand
sidebar) — you'll need them for the `cloudflare_zones` map, e.g.
`zetatwo_com` (`zeta-two.com`) and `zetatwo_dev` (`zetatwo.dev`).

### 3. Hetzner Object Storage bucket (Terraform state)

Hetzner Cloud Console → **Object Storage** → create a bucket (e.g.
`zetatwo-infra-tfstate`, location `fsn1`) and generate an S3-compatible
access key + secret key for it. This step can't be done by Terraform itself
— the state bucket has to exist before Terraform has anywhere to store state.

### 4. Fill in the secrets files

Two files are gitignored and must exist locally before running Terraform.
Copy the committed `.example` templates and fill in real values:

```sh
cp terraform/secrets.auto.tfvars.example terraform/secrets.auto.tfvars
cp terraform/backend.hcl.example terraform/backend.hcl
```

- `terraform/secrets.auto.tfvars` — `hcloud_token`, `cloudflare_api_token`
  (from steps 1–2 above). Auto-loaded by Terraform.
- `terraform/backend.hcl` — Object Storage bucket name, endpoint, and the
  access/secret key from step 3. Only read at `terraform init` time.

**Never commit these two files.** Copy their contents into your password
manager as the source of truth — restoring them on a fresh checkout is just
copying from the password manager back into these two filenames.

You'll also need to set `cloudflare_zones` (from step 2) somewhere Terraform
picks up — either add it to `terraform/secrets.auto.tfvars` alongside the
tokens, or pass it with
`terraform plan -var 'cloudflare_zones={"zetatwo_com":"...","zetatwo_dev":"..."}'`.
Labels are arbitrary — they're just how DNS records (`terraform/dns.tf`) and
Ansible (`domains.<label>`) refer to a zone, not tied to any specific
purpose. Add a new zone, or point a new purpose at an existing one, by
adding or reusing a label in this map — no other Terraform changes needed.

## Day-to-day workflow

```sh
just tf-init        # first time only, or after changing backend.hcl
just tf-plan        # review infrastructure changes
just tf-apply       # create/update the servers, firewalls, DNS records
                    # (also regenerates ansible/inventory/hosts.yaml)
just ansible-apply  # install/configure k3s, cert-manager, and Flux CD
just ansible-apply aoe2_groups  # only the listed role(s)
```

`just` lists every recipe, including the node and maintenance ones.
Every role in `ansible/site.yaml` is tagged with its own name. The tags
argument takes a comma-separated list and skips every other role, so include any
role the change depends on (for a new app's namespace, `ghcr_pull_secret`
as well as the app's own role).

If the cluster ever needs to be rebuilt from nothing: `just tf-apply` then
`just ansible-apply` fully restores it, agents included ([Nodes](#nodes)). Apps themselves are **not**
deployed by `just ansible-apply` — see [App setup](app-setup.md#gitops-flux-cd).

`ansible/roles/k3s` installs k3s (pinned via `k3s_version` in
`ansible/group_vars/all/cluster.yml`) and cert-manager (pinned via
`cert_manager_version`), and deploys a `ClusterIssuer` for Let's Encrypt.
`ansible/roles/flux` installs Flux CD (pinned via `flux_version`) the same
way. Bumping any of these versions in `cluster.yml` and re-running
`just ansible-apply` performs a controlled upgrade; re-running with no
version change is a no-op.

`ansible/roles/unattended_upgrades` keeps the host OS patched: Ubuntu
security updates install daily, and automatic reboots are off. When an
upgrade needs a reboot, a systemd timer from
`ansible/roles/reboot_required_metric` writes `node_reboot_required` as a
node-exporter textfile metric. vmalert's `RebootRequired` rule then alerts
to Discord, repeating every 3 hours until you reboot
(`just reboot`).

unattended-upgrades only installs security updates. `just upgrade`
(`ansible/upgrade.yaml`) installs everything else that's pending, the
equivalent of `apt full-upgrade`, one node at a time and without rebooting.

Dependabot opens monthly PRs for the Terraform providers, GitHub Actions and
the images in `k8s/auth`, `k8s/notify` and `k8s/postgres`. Merging an image PR
rolls it out; a provider one only updates the lock file (then `just tf-init`).
Nothing bumps the other pinned versions automatically. `just outdated`
(`scripts/outdated.py`) lists everything that has a newer upstream release: the
versions in `cluster.yml`, the Ansible collections in
`ansible/requirements.yml`, Helm chart versions, third-party image tags
under `k8s/`, GitHub Actions under `.github/`, and Terraform providers. App
images aren't included; the deploy workflow keeps those current. `just node-updates` shows pending apt
upgrades, the running versus newest installed kernel, and whether a reboot
is pending.

Flux's release bundles 7 controllers; only 4 are installed
(`source-controller`, `kustomize-controller`, `helm-controller`,
`notification-controller`) — the other 3 (`image-reflector-controller`,
`image-automation-controller`, `source-watcher`) are explicitly pruned,
since nothing here uses Flux-managed image automation or
`ArtifactGenerator`s (see [App setup](app-setup.md#gitops-flux-cd) for why).

notification-controller posts Flux reconciliation errors (failed
`GitRepository` fetches, Kustomization builds/applies, Helm installs and
upgrades) directly to the same Discord webhook as Alertmanager
(`ansible/roles/flux/templates/notifications.yaml.j2`). These alerts don't
go through Alertmanager, so they aren't grouped, silenced or repeated. The
`apps` Kustomization has no health checks, so a workload that applies fine
but then crash-loops won't trigger a Flux alert. The metrics and log alerts
cover that case.

## Accessing the cluster

There is no public route to the Kubernetes API (port 6443 is not opened in
`terraform/firewall.tf`). Run `kubectl` on the primary server over SSH
(`var.server_node`, node1 unless changed, see [Nodes](#nodes)), using its
DNS name (`terraform/dns.tf`'s `cluster_node` records, one per node in
`var.nodes`, see [Domains](#domains) below) rather than its raw IP:

```sh
ssh root@node1.zetatwo.dev k3s kubectl get nodes
```

or tunnel the API port and use a local `kubectl` with the node's kubeconfig
(`/etc/rancher/k3s/k3s.yaml`, fetched over SSH):

```sh
ssh -L 6443:localhost:6443 root@node1.zetatwo.dev
```

Flux's own status is worth checking too:

```sh
k3s kubectl get pods -n flux-system
k3s kubectl get gitrepository,kustomization -n flux-system
```

### One-time Flux bootstrap

1. Generate an ed25519 deploy-key pair directly into the role's `files/`:
   ```sh
   ssh-keygen -t ed25519 -f ansible/roles/flux/files/flux-infrastructure-deploy-key \
     -C "flux@infrastructure" -N ""
   ```
2. Register the **public** half
   (`ansible/roles/flux/files/flux-infrastructure-deploy-key.pub`) as a
   read-only GitHub Deploy Key on this repo (Settings → Deploy keys → Add
   deploy key) — leave "Allow write access" unchecked. The `.pub` file is
   fine to commit as plain text (not a secret), same as
   `terraform/files/zetatwo.pub`.
3. Vault-encrypt the private half in place:
   ```sh
   ansible-vault encrypt ansible/roles/flux/files/flux-infrastructure-deploy-key \
     --vault-password-file ansible/.vault_pass
   ```
4. `just ansible-apply`.

GitHub's SSH host keys (the third piece of Flux's git auth secret) don't
need a bootstrap step: `ansible/roles/flux` fetches them live from
`https://api.github.com/meta` at apply time, the same way
`ansible/roles/users` already fetches `zetatwo`'s SSH key from
`https://github.com/zetatwo.keys`.

### One-time GHCR pull secret bootstrap

1. Create a **classic** GitHub Personal Access Token with just the
   `read:packages` scope, belonging to an account with access to the
   private packages (the one that pushes them from CI is sufficient).
   GHCR's own docs state it only supports classic PATs for pulling
   container images — fine-grained tokens aren't a documented/guaranteed
   option here, despite being generally preferred elsewhere.
2. Vault-encrypt it into `ghcr_pull_token`:
   ```sh
   ansible-vault encrypt_string '<the token>' \
     --name ghcr_pull_token --vault-password-file ansible/.vault_pass
   ```
   Append the resulting block to `ansible/group_vars/all/cluster.yml`.
3. Confirm `ghcr_pull_username` in the same file matches the account
   that owns the token.
4. `just ansible-apply`.

### One-time backups bucket bootstrap

Same pattern as the Terraform state bucket (step 3 above), but a separate
bucket — see [Backups](backups.md) for why.

1. Hetzner Cloud Console → **Object Storage** → create a bucket (e.g.
   `zetatwo-infra-backups`, same `fsn1` region as the state bucket) and
   generate an S3-compatible access key + secret key for it.
2. Vault-encrypt both:
   ```sh
   ansible-vault encrypt_string '<access key>' \
     --name backups_s3_access_key --vault-password-file ansible/.vault_pass
   ansible-vault encrypt_string '<secret key>' \
     --name backups_s3_secret_key --vault-password-file ansible/.vault_pass
   ```
   Append the resulting blocks to `ansible/group_vars/all/backups.yml`.
3. `just ansible-apply`. The bucket's name and endpoint are written
   directly in each backup CronJob and in `k8s/postgres/cluster.yaml`.

This only provisions the shared bucket credentials — see
[Backups](backups.md#adding-backups-for-a-new-stateful-app) for adding an
actual app to `backup_targets`.

## Nodes

The cluster is three k3s **servers** (node1, node3, node4) plus any number
of **agents** (workers). Servers run workloads too.
`var.nodes` in `terraform/variables.tf` lists them by name, and the name is
also the hostname, the Kubernetes node name and the
`<name>.zetatwo.dev` record. `var.server_node` (default `node1`) names the **primary**: the server that
carries the cluster.

Never just change a running node's name in its k3s config: k3s registers
it as a new node, the kubelet kills every pod of the old one, and
`local-path` volumes stay pinned to the old name. That was an outage on
2026-12-07. Renaming takes the steps under [Rename a node](#rename-a-node).

- **Control plane.** Every server runs the API and a member of the
  embedded etcd. etcd needs a majority, two of three, so the cluster
  survives losing any one server, the primary included. Never take two
  down at once: `just reboot` and `just ansible-apply` go one at a time
  and wait for each to be healthy. Keep the number of servers odd: with
  two, losing either one stops the API. The primary is only special for
  ingress, storage and Ansible, so its loss is still an outage for the
  apps' sites.
- **Ingress.** Every app DNS record points at the primary
  (`local.ingress_ip`, `terraform/server.tf`), and only the primary has
  80/443 open. `ansible/roles/k3s` labels it
  `svccontroller.k3s.cattle.io/enablelb=true`, which limits ServiceLB to
  it, and pins Traefik there with a `HelmChartConfig`. Agents have a
  firewall that allows only SSH.
- **Storage.** `local-path` volumes live on the disk of the node that
  first ran their pod. The primary is labelled `zetatwo.dev/storage=true`,
  and every stateful workload but Postgres selects that label (see
  [Backups](backups.md#storage)). Postgres runs one instance on each
  node labelled `zetatwo.dev/postgres`, each on that node's Hetzner
  Volume, and replicates between them
  ([Shared Postgres](app-setup.md#storage)). Anything without a
  volume schedules on any node.
- **Network.** Nodes talk over a Hetzner private network
  (`hcloud_network.cluster`, 10.0.1.0/24): k3s's `node-ip` and
  `flannel-iface` are the private interface, so the API, kubelet and
  flannel VXLAN never touch the public interface. Cloud Firewalls don't
  filter private traffic, so these ports aren't in `firewall.tf`. If a
  node's OS hasn't configured the interface, `ansible/roles/k3s` writes
  `/etc/netplan/60-cluster-network.yaml` for it.
- **Joining.** Agents (and any extra server) join with the primary's
  token, which Ansible reads from `/var/lib/rancher/k3s/server/node-token`
  at apply time. Nothing about it is vaulted.
- **Playbook.** `ansible/site.yaml` runs one play per kind of host: base
  roles on every node, k3s on the servers and then the agents (one at a
  time, so an agent never runs a newer k3s than the server), and every
  role that only talks to the Kubernetes API once, on the primary. The
  inventory groups (`k3s_primary`, `k3s_servers`, `k3s_agents`) come
  from Terraform.

Each entry in `var.nodes` can set its own machine type, labels and taints,
for example in `terraform/secrets.auto.tfvars`:

```hcl
nodes = {
  node1 = { role = "server" }
  node2 = { role = "agent" }
  node3 = {
    role        = "agent"
    server_type = "ccx23"
    labels      = { "zetatwo.dev/hardware" = "dedicated-cpu" }
    taints      = ["zetatwo.dev/hardware=dedicated-cpu:NoSchedule"]
  }
}
```

A label lets a workload ask for a node (`nodeSelector`). A taint keeps
everything else off it, so only pods with a matching toleration run there,
which is what special hardware usually wants. Labels and taints are added
and updated by `just ansible-apply`, but not removed: remove one with
`k3s kubectl label node <node> <key>-` or
`k3s kubectl taint node <node> <key>-`. Every node has to be in the private
network's zone (`eu-central`: fsn1, nbg1, hel1). ARM types (`cax*`) only
work for images built for arm64; pin the rest with
`kubernetes.io/arch: amd64`.

`just nodes` lists the nodes and `just pods` the pods on each.

### Add a node

1. Add it to `var.nodes` with role `agent`, then `just tf-apply`. This
   creates the server, its DNS record and its private network
   attachment, and regenerates the inventory.
2. `just add-node <name>` runs the playbook on the primary and the new
   node, which joins the cluster.
3. `just nodes` shows it `Ready`. DaemonSets (node-exporter, Vector)
   start on it, and new pods can schedule there.

### Turn an agent into a server

Uninstalling the agent deletes `/var/lib/rancher/k3s` on the node, so this
refuses while a PV is bound to it.

1. Set its role to `server` in `var.nodes`, then `just tf-apply`. Only the
   inventory changes. Until the next step is done, `just ansible-apply`
   refuses to touch the node.
2. `just convert-to-server <name>` takes an etcd snapshot, drains the
   node, removes the agent and joins it again as a server.
3. `just nodes` shows it `Ready` with the `etcd` role.

Going from one server to three, do both nodes back to back.

### Remove a node

1. `just remove-node <name>` refuses while a PV is bound to the node: a
   `local-path` volume (its data would go with it) or its Postgres PV.
   Otherwise it drains the node and deletes it from the cluster. For a
   Postgres node, move its instance off first
   ([Shared Postgres](app-setup.md#operating-the-cluster)) and delete its
   PV from `k8s/postgres/volumes.yaml`.
2. Remove it from `var.nodes`, then `just tf-apply`. A Postgres node's
   Volume has delete protection, so this fails until it's lifted
   (`hcloud volume disable-protection pg-<name> delete`, or in the
   console). Leave it on to keep the data.

### Change a node's machine type

- **In place:** change its `server_type` and `just tf-apply`. Hetzner
  powers the server off, rescales it and starts it again, so drain an
  agent first (`just drain-node <name>`, and `k3s kubectl uncordon
  <name>` afterwards). On the primary this is an outage. `keep_disk` is
  set, so the disk isn't grown and a later downgrade stays possible.
- **By replacement:** add a new node, then remove the old one. This has
  no downtime for anything that has no volume.

### Rename a node

Done once, on 2026-12-08, for node1 (registered as `cluster-node`): about
three minutes of downtime for node1's pods. In order:

1. Move the Postgres primary off the node
   ([Shared Postgres](app-setup.md#operating-the-cluster)), and take an
   etcd snapshot (`k3s etcd-snapshot save`) on the primary.
2. Set every `local-path` PV on the node to `Retain` and save it
   (`k3s kubectl get pv <pv> -o json`). Retain keeps the provisioner from
   deleting the directory when the PV object goes.
3. `hostnamectl set-hostname <new>`, change `node-name` in
   `/etc/rancher/k3s/config.yaml`, restart k3s. The node registers under
   the new name.
4. On a server, remove the etcd role label, the `etcd.k3s.cattle.io/*`
   annotations and the finalizer from the old Node, check they're gone,
   then delete it. With them, k3s removes the node's etcd member, and
   with one server that's the whole cluster.
5. Flannel gives the new node a new pod subnet, but `cni0` keeps the old
   address: `ip link delete cni0`, and delete any pod still on the old
   subnet. The bridge comes back with the right address.
6. For each saved PV: delete it (removing its finalizer), and create it
   again under the same name with the new node name in its
   `nodeAffinity` and without `uid`, `resourceVersion` and `status`. Its
   claim goes `Lost`, then binds again, data in place. Set the reclaim
   policy back to `Delete`.
7. Point `var.nodes` and the inventory at the new name (`just tf-apply`),
   and check that `just ansible-apply k3s` changes nothing.

### Replace the primary

Planned, with the old primary still up:

1. Add the new node to `var.nodes` with role `server`, then `just tf-apply`
   and `just add-node <name>`. It joins etcd as another member, with
   the same CA, so agents don't notice. An existing server works too:
   skip this step.
2. Point `var.server_node` at it and `just tf-apply`. App DNS records,
   the firewalls and the inventory's `k3s_primary` move to it. Ingress is
   down from here until Traefik has moved in the next step, so run them
   back to back.
3. `just ansible-apply`. This labels the new primary
   (storage, ServiceLB), moves Traefik there, and points agents at it.
   Remove the two labels from the old primary by hand
   (`k3s kubectl label node <old> zetatwo.dev/storage- svccontroller.k3s.cattle.io/enablelb-`).
4. Move the stateful workloads. Their volumes stay on the old node, so
   for each: back it up, delete the PVC and its pod, and restore once the
   new volume is up on the new primary
   ([Backups](backups.md#restore)). For monitoring, losing history is
   usually fine. Expect downtime for these workloads.
5. `just remove-node <old>` (`kubectl delete node` also removes its etcd
   member), then remove it from `var.nodes` and `just tf-apply`.

Unplanned, with the primary gone but the other servers up: the cluster
keeps running, without ingress and the primary's `local-path` data. Do
steps 2 to 5 above with a surviving server, restoring the volumes from
backups. Don't rebuild the lost node while it's still `var.server_node`:
an empty primary starts a new cluster instead of joining this one.

With every server gone: rebuild the primary the from-scratch way
(`just tf-apply`, `just ansible-apply`, then restore from backups). It's a
new cluster with a new CA and token, so every agent has to rejoin: run
`/usr/local/bin/k3s-agent-uninstall.sh` on each, then `just ansible-apply`.

### Reboots

`just reboot [hosts]` reboots one node at a time. Agents are drained
first and uncordoned once they're `Ready` again; with the Postgres
primary on one, CNPG switches over first. The primary isn't drained,
because its pods are pinned to it, so its reboot is an outage. Move the
Postgres primary off it first
([Shared Postgres](app-setup.md#operating-the-cluster)) so Postgres isn't
part of it.

## Admin login (zetatwo)

The `users` role creates a single non-root admin account, `zetatwo`, in the
`sudo` group. Its SSH key is pulled at apply time from
`https://github.com/zetatwo.keys`. Its login password is a pre-hashed
(crypt/shadow-style) vaulted variable:

```sh
mkpasswd --method=yescrypt
ansible-vault encrypt_string '<the hash>' --name zetatwo_password_hash \
  --vault-password-file ansible/.vault_pass
```

Append the resulting block to `ansible/group_vars/all/cluster.yml`.

Ansible itself still connects and manages the box as `root` over SSH
(`ansible_user: root` in the generated inventory) — `zetatwo` is for
interactive SSH login, not for Ansible's own access.

`ansible/roles/sshd` disables SSH password authentication entirely
(`PasswordAuthentication no`) — only key-based login works (root's
Hetzner-provisioned key, and `zetatwo`'s key from
`https://github.com/zetatwo.keys`). `zetatwo_password_hash` is only ever
used for local `sudo`, never for remote login.

## Domains

Cloudflare zones are declared as a label → zone ID map,
`var.cloudflare_zones` (`terraform/secrets.auto.tfvars`), and aren't tied to
any specific purpose — any DNS record or app can use any label. Currently:

- `zetatwo_com` → `zeta-two.com` — production hobby apps, e.g.
  `aoe2-groups.zeta-two.com`.
- `zetatwo_dev` → `zetatwo.dev` — hosts each node's own DNS name
  (`node1.zetatwo.dev`, `node2.zetatwo.dev`, ... one per node in `var.nodes`,
  used as the SSH/Ansible target instead of a raw IP, see `terraform/dns.tf`
  and `terraform/inventory.tf`), admin/management surfaces
  (`grafana.zetatwo.dev` and `auth.zetatwo.dev`, the shared Google-login
  gate — see [App setup](app-setup.md#one-time-auth-google-login-via-oauth2-proxy-bootstrap)),
  and staging deploys of apps that have one (e.g. `aoe2-groups.zetatwo.dev`
  — see [App setup](app-setup.md#staging-and-production)), also gated
  behind that same OAuth gate.

- `setgatherpoint_com` → `setgatherpoint.com` — Gather Point (aoe2tm)
  production, on its own domain.

The convention going forward: `<app>.zetatwo.dev` = staging (auth-gated),
`<app>.zeta-two.com` = production (public). Nothing stops the zone being
used for something else too.

The zone IDs are the single source of truth: Terraform looks up each zone's
domain name via a `for_each`'d `cloudflare_zone` data source
(`terraform/data.tf`) and writes the whole label → domain map into the
generated `ansible/inventory/hosts.yaml` as `domains`, so Ansible never
hardcodes domain names itself, and a new zone only needs to be added in one
place (tfvars) to become available everywhere.
