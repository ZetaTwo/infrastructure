# infrastructure

[![CI](https://github.com/ZetaTwo/infrastructure/actions/workflows/ci.yml/badge.svg)](https://github.com/ZetaTwo/infrastructure/actions/workflows/ci.yml)

Deploy-and-forget hosting for hobby projects on Hetzner Cloud.
Terraform owns the servers, network, firewalls, and DNS. Ansible installs a
k3s cluster (three servers, optionally with agents), cert-manager, and Flux CD. Flux continuously reconciles
Kubernetes manifests — one directory per app under `k8s/` in this repo —
onto the cluster, so deploying an app is a `git push`, not an Ansible run.
Traefik (bundled with k3s) handles ingress, and cert-manager issues Let's
Encrypt certificates per app via HTTP-01. A shared Google-login gate
(`k8s/auth/`) protects non-public surfaces — Grafana and any app's staging
environment — with a single login, instead of per-app passwords.

## Documentation

- **[Cluster setup](docs/cluster-setup.md)** — provisioning the VPS from
  scratch (Hetzner/Cloudflare tokens, Terraform state bucket), the
  day-to-day `just tf-apply`/`just ansible-apply` workflow, accessing the
  cluster over SSH, adding and removing nodes, the admin login, and how
  domains map to Cloudflare zones.
- **[App setup](docs/app-setup.md)** — everything about deploying apps:
  what an app must provide (images, logs, health, migrations), the ordered
  new-app checklist, the GitOps workflow via Flux, the staging
  (`<app>.zetatwo.dev`) + production (`<app>.zeta-two.com`) pattern, the
  shared Postgres, checking and removing a deployment, per-app secrets
  bootstrap, and the shared Google-login (oauth2-proxy) auth gate.
- **[Monitoring](docs/monitoring.md)** — the observability stack (Vector,
  VictoriaMetrics, Loki, Grafana, Alertmanager), how logs and metrics flow,
  the two alerting paths to Discord, and what isn't monitored yet.
- **[Backups](docs/backups.md)** — the general backup strategy for stateful
  apps (restic to S3-compatible storage), and how a new app adopts it.
- **[TODOs / deferred](docs/todo.md)** — known gaps and things deliberately
  left for later.

Start with [Cluster setup](docs/cluster-setup.md) if you're bootstrapping
this from nothing; start with [App setup](docs/app-setup.md) if the cluster
already exists and you're deploying or changing an app.
