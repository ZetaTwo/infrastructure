# Hosts come from the Terraform-generated Ansible inventory.

set working-directory := 'ansible'

# The primary k3s server (terraform/variables.tf's server_node), for kubectl.
# Expanded by the recipe's shell, so only recipes that use it run ansible.
primary := "$(ansible k3s_primary --list-hosts | sed -n 2p | tr -d ' ')"

# List available recipes
default:
    @just --list

# Initialize Terraform; first time only, or after changing backend.hcl
[working-directory('../terraform')]
tf-init:
    terraform init -backend-config=backend.hcl

# Show the infrastructure changes tf-apply would make
[working-directory('../terraform')]
tf-plan *args:
    terraform plan {{ args }}

# Create or update servers, network, firewalls and DNS, and regenerate the Ansible inventory
[working-directory('../terraform')]
tf-apply *args:
    terraform apply {{ args }}

# Run the playbook; tags=<role>[,<role>...] runs only those roles (each role in site.yaml is tagged with its own name)
ansible-apply tags='':
    ansible-playbook site.yaml --vault-password-file .vault_pass {{ if tags != '' { '--tags ' + tags } else { '' } }}

# Lint the Ansible roles and playbooks
lint:
    uvx --from ansible-core ansible-galaxy collection install -r requirements.yml
    uvx ansible-lint

# Reboot nodes one at a time, draining all but the primary first (default: all)
[confirm('Reboot the node(s)? [y/N]')]
reboot hosts='all':
    ansible-playbook reboot.yaml --limit '{{ hosts }}'

# List versions pinned in the repo that have newer upstream releases (--all: list current ones too)
outdated *args:
    @uv run --quiet --script ../scripts/outdated.py {{ args }}

# Install all pending package updates (apt full-upgrade), one node at a time; doesn't reboot (default: all)
[confirm('Upgrade all packages on the node(s)? [y/N]')]
upgrade hosts='all':
    ansible-playbook upgrade.yaml --limit '{{ hosts }}'

# Show pending apt upgrades, kernel and reboot state on the nodes (default: all)
node-updates hosts='all':
    @ansible '{{ hosts }}' -m ansible.builtin.shell -a 'echo "kernel: running $(uname -r), newest installed $(ls /boot/vmlinuz-* | sed "s#/boot/vmlinuz-##" | sort -V | tail -1)"; test -f /var/run/reboot-required && echo "reboot required: $(sort -u /var/run/reboot-required.pkgs 2>/dev/null | tr "\n" " ")"; echo "upgradable packages:"; apt list --upgradable 2>/dev/null | tail -n +2' | sed 's/ | CHANGED | rc=0 >>//'

# Show pods in all namespaces
pods:
    @ssh root@{{ primary }} k3s kubectl get pods -A -o wide

# Show the cluster's nodes
nodes:
    @ssh root@{{ primary }} k3s kubectl get nodes -o wide

# Join a node that Terraform just created (its name, e.g. node2) to the cluster
add-node name:
    ansible-playbook site.yaml --vault-password-file .vault_pass --limit 'k3s_primary:{{ name }}.*'

# Turn an agent into a server, after setting its role in Terraform and tf-apply: drain it, uninstall the agent, join it as a server
[confirm('Drain the node, uninstall its k3s agent and rejoin it as a server? [y/N]')]
convert-to-server name:
    ansible-playbook convert-to-server.yaml --limit '{{ name }}.*'
    ansible-playbook site.yaml --vault-password-file .vault_pass --limit 'k3s_primary:{{ name }}.*'

# Move every pod off a node. Pods with a local-path volume there wait for it to come back.
drain-node name:
    ssh root@{{ primary }} k3s kubectl drain {{ name }} --ignore-daemonsets --delete-emptydir-data --timeout=5m

# Drain a node and remove it from the cluster, refusing while a PV (local-path data, its Postgres PV) is bound to it; then remove it from Terraform's nodes and tf-apply
[confirm('Drain the node and delete it from the cluster? [y/N]')]
remove-node name:
    #!/usr/bin/env bash
    set -euo pipefail
    primary={{ primary }}
    pvs=$(ssh root@$primary "k3s kubectl get pv --no-headers -o custom-columns='NAME:.metadata.name,NS:.spec.claimRef.namespace,CLAIM:.spec.claimRef.name,NODE:.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]'" | awk '$4 == "{{ name }}"')
    if [ -n "$pvs" ]; then
        echo "These volumes live on {{ name }} and would be lost with it:"
        echo "$pvs"
        echo "A Postgres instance (pg-N) is rebuilt elsewhere once its claim is deleted: docs/app-setup.md#shared-postgres."
        exit 1
    fi
    ssh root@$primary k3s kubectl drain {{ name }} --ignore-daemonsets --delete-emptydir-data --timeout=5m
    ssh root@$primary k3s kubectl delete node {{ name }}
