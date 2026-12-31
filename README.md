# Orderly — Proxmox lab platform with Ansible

Install the infrastructure **after Terraform has created the eleven Ubuntu VMs**. No K3s is used. The workload Kubernetes cluster is independent of Argo CD and Jenkins.

## Topology

| VM | IP | Role |
|---|---|---|
| k8s-master-01 | 192.168.1.101 | Kubernetes control plane, external etcd member, HAProxy + Keepalived (preferred VIP owner) |
| k8s-master-02 | 192.168.1.102 | Kubernetes control plane, external etcd member, HAProxy + Keepalived (first backup VIP owner) |
| k8s-master-03 | 192.168.1.111 | Kubernetes control plane, external etcd member, HAProxy + Keepalived (second backup VIP owner) |
| k8s-worker-01 | 192.168.1.103 | Kubernetes worker |
| k8s-worker-02 | 192.168.1.104 | Kubernetes worker |
| harbor-01 | 192.168.1.105 | Standalone Harbor over HTTPS with Docker Compose |
| storage-01 | 192.168.1.106 | NFS storage + external etcd member |
| argocd-01 | 192.168.1.107 | **Independent upstream Kubernetes/kubeadm cluster**; Argo CD via Helm |
| jenkins-01 | 192.168.1.108 | Jenkins controller on Docker Compose, 4 GiB RAM |
| postgresql-01 | 192.168.1.109 | Standalone PostgreSQL |
| redis-01 | 192.168.1.110 | Standalone Redis |

```mermaid
flowchart TB
  VIP["192.168.1.100 · API :8443 · apps :80/443"]
  M1["master-01 .101<br/>HAProxy / Keepalived / API / etcd"]
  M2["master-02 .102<br/>HAProxy / Keepalived / API / etcd"]
  M3["master-03 .111<br/>HAProxy / Keepalived / API / etcd"]
  W1["worker-01 .103"]
  W2["worker-02 .104"]
  S["storage-01 .106<br/>NFS + etcd"]
  H["harbor-01 .105<br/>HTTPS registry"]
  A["argocd-01 .107<br/>separate kubeadm K8s + Argo CD"]
  J["jenkins-01 .108<br/>Jenkins · 4 GiB"]
  DB["postgresql-01 .109<br/>PostgreSQL"]
  R["redis-01 .110<br/>Redis"]
  VIP --> M1 & M2 & M3
  M1 <--> M2
  M3 <--> M1 & M2
  M1 & M2 & M3 <--> S
  M1 & M2 & M3 --> W1 & W2
  M1 & M2 & M3 & W1 & W2 --> S
  W1 & W2 --> H
  A --> VIP
```

The API frontend listens on TCP 8443 on all three masters. Each kube-apiserver listens on 6443. Keepalived moves the VIP between the masters. App HTTP/HTTPS frontends connect to the Helm-installed HAProxy Ingress Controller on worker NodePorts 30080/30443. TLS termination for applications belongs to the Ingress, not the host HAProxy. If `install_haproxy_ingress: false`, both the app frontends and the chart installation are skipped.

Four external etcd members use mutual TLS. The cluster needs three voting members for quorum and tolerates one member failure. The CA signing key remains on the first master. Storage, Harbor and Jenkins run outside Kubernetes. [etcd cluster sizing](https://etcd.io/docs/v3.6/faq/#why-an-odd-number-of-cluster-members)

All VMs share one physical Proxmox host. Registry, storage, Argo CD, and Jenkins are single points of failure. The Kubernetes API can tolerate one master VM failure while the three remaining etcd members and a VIP owner are available. Review storage requirements before placing databases on the shared NFS volume.

## Prerequisites

- Recommended Ubuntu Server 24.04 LTS amd64 clean cloud-init templates (22.04 may also work with the required apt packages available).
- Every VM has its inventory static IP, unique machine ID/SSH host keys, working DNS, internet egress, SSH key authentication, and passwordless sudo for `ubuntu` (or use `--ask-become-pass`).
- The VIP 192.168.1.100 is unused, excluded from DHCP, and on the same L2 LAN as all three masters. Allow VRRP IP protocol 112 between the masters and gratuitous ARP. Check Proxmox IP filter and VLAN settings for VIP movement. Override `vrrp_interface` per host if the default IPv4 interface is on a different LAN.
- Main cluster pod CIDR 10.244.0.0/16, services 10.96.0.0/12. Management cluster pod CIDR 10.245.0.0/16 and services 10.112.0.0/12. Confirm no overlap with any VPN or routed network.
- Do not use this repo on already initialized clusters or an existing Harbor instance unless reviewed. It creates/reconfigures host packages and services, disables swap on K8s nodes and changes hostnames. It never performs kubeadm reset, deletes disks, or wipes etcd.
- The supplied Terraform configuration allocates 28 GiB RAM, 24 vCPUs, and 280 GiB of disk. Harbor needs around 4 GiB RAM. For standalone kubeadm and Argo CD, 4 GiB is tight. The Jenkins controller has a 3 GiB container memory limit and a 2 GiB maximum JVM heap. Docker image pulls and PostgreSQL data can fill disks quickly.
- Before first execution verify upstream version/security support and chart availability; pinned versions are initial lab baselines, not a guarantee of current patched versions. Kubernetes uses the latest available patch in the configured minor on a clean install and then holds the packages.

## 1. Prepare your laptop

```bash
cd orderly-ansible
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
make deps
```

Verify the exact IPs in `inventories/lab/hosts.ini`. The additional groups are derived for cleaner playbooks. The inventory uses `192.168.1.110` for `redis-01` to match the lab's VM ID and IP pattern.

Trust each new VM's SSH host key only after comparing the fingerprint from the VM console. Do not globally disable host-key checking. If your cloud-init SSH private key is not the default, pass `--private-key ~/.ssh/YOUR_KEY` in ANSIBLE_ARGS.

## 2. Set secrets

```bash
cp inventories/lab/group_vars/all/vault.yml.example inventories/lab/group_vars/all/vault.yml
# Replace all CHANGE_ME values with unique, strong passwords before encrypting.
nano inventories/lab/group_vars/all/vault.yml
ansible-vault encrypt inventories/lab/group_vars/all/vault.yml
```

The vault file, local kubeconfigs, and a vault password file are ignored by Git. Do not commit plaintext credentials.
Harbor uses the Vault passwords for initial provisioning. Rotate them through the services' supported workflows.

## 3. Install

```bash
make inventory
make ping
make check
make install
```

Each make command prompts for the Vault password by default. For a non-default SSH key:
```bash
make install ANSIBLE_ARGS='--ask-vault-pass --private-key ~/.ssh/id_ed25519'
```

You may run stages in this **dependency order** instead (recommended for first deployment):
```bash
make preflight
make common
make harbor
make kubernetes
make storage
make argocd
make jenkins
make postgresql
make redis
make verify
```

`make install` imports the same plays. For the existing two-master lab, follow the [third-master expansion procedure](docs/operations.md#add-the-third-master-to-an-existing-lab). Re-run a failed stage after addressing its cause. If kubeadm fails partway, inspect the node and its existing configuration before attempting repairs. Version changes, CA renewal, and Kubernetes upgrades require a separate maintenance procedure. Run the Kubernetes stage against the full inventory so its cross-host steps can reach all members.

## 4. Access services

### Main Kubernetes and ingress

On each main control-plane node, the Kubernetes stage sets up `~/.kube/config` for the inventory SSH user. Run these commands as `ubuntu` with the default inventory.

```bash
kubectl get nodes -o wide
kubectl get pods -A
kubectl get ingressclass,storageclass
```
The main cluster lists three masters and two workers.
API: `https://192.168.1.100:8443`. Use an application host DNS name pointing to the VIP; set your workload IngressClass to the class returned by kubectl. Example host `orderly.lab`: add local DNS or hosts entry for 192.168.1.100, then create an application Ingress matching that host. HTTPS requires an application TLS Secret.

`make kubernetes` and `make install` save `/etc/kubernetes/admin.conf` from the first control-plane node to `artifacts/main.kubeconfig` in this repo after the Kubernetes stage finishes. The file contains cluster-admin credentials and is written with mode `0600`.

From the repo directory on the Ansible controller:
```bash
KUBECONFIG=artifacts/main.kubeconfig kubectl get nodes
```

### Harbor
Open `https://192.168.1.105`. Initial username: `admin`; password is your Vault value. The server has a lab CA and an IP-SAN certificate; trust the CA on your laptop/CI systems after verifying its fingerprint from the Harbor console. K8s hosts automatically trust it via system CA and containerd.
```bash
mkdir -p artifacts
ssh ubuntu@192.168.1.105 'sudo cat /etc/orderly-harbor/pki/ca.crt' > artifacts/harbor-ca.crt
openssl x509 -in artifacts/harbor-ca.crt -noout -fingerprint -sha256
# After verifying, install CA for local Docker:
sudo mkdir -p /etc/docker/certs.d/192.168.1.105
sudo cp artifacts/harbor-ca.crt /etc/docker/certs.d/192.168.1.105/ca.crt
docker login 192.168.1.105
```
Create project `orderly` and a scoped robot account in Harbor. Use a Kubernetes imagePullSecret in the target namespace; don't use the Harbor admin account for workloads. Do not mark the registry insecure or bypass TLS.

### Argo CD — separate Kubernetes

On `argocd-01`, run `kubectl get nodes`, `kubectl get namespaces`, or `kubectl -n argocd get pods` as `ubuntu` to inspect the management cluster. The Argo CD stage sets up `~/.kube/config` with read-only access to nodes, namespaces, and pods.

Open a secure SSH tunnel:
```bash
ssh -L 8081:127.0.0.1:8081 -t ubuntu@192.168.1.107 \
  'sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf -n argocd port-forward svc/argocd-server 8081:443'
```
Open `https://localhost:8081` (Argo CD's own initial self-signed certificate; verify the host/channel). Username `admin`. Obtain the initial password from a private terminal:
```bash
ssh ubuntu@192.168.1.107 'sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo'
```
Change it immediately through Argo CD. Argo CD already has a TLS-verified remote cluster registration for `https://192.168.1.100:8443`; it is scoped to the `orderly` namespace. It cannot manage cluster-wide CRDs or ClusterRoles by default. Create each Application using your actual service Git repo/path and destination namespace orderly. For the Orderly deployment, use the Application from `orderly-micro/orderly-infra/argocd/`. The file in `examples/` is a generic placeholder.

The Argo CD VM has its own local stacked etcd and one K8s node. Its admin kubeconfig is not the main cluster kubeconfig. Argo CD uses a long-lived namespace admin service-account token, not cluster-admin; secure and rotate it. If you add namespaces, create equivalent scoped permissions and update registration after reviewing access.

### Jenkins

For an existing lab, first apply the Terraform rename and memory change for VM 108. Verify that the guest sees the new memory. From the Ansible virtual environment, run these stages to migrate the lab.

```bash
make deps
make common
make jenkins
```

`make common` updates hostnames and managed host entries and removes Node Exporter across the lab. `make jenkins` starts the [Jenkins controller](https://github.com/jenkinsci/docker) on `jenkins-01`. After the login check passes, it removes the previous Prometheus and Grafana containers, configuration and credentials. It keeps their Docker data volumes. On the first workload master it revokes the old metrics permissions and removes the kube-state-metrics release. You can remove the unused `vault_grafana_admin_password` from your own Vault file.

Open an SSH tunnel and keep it running.

```bash
ssh -N -L 8080:127.0.0.1:8080 ubuntu@192.168.1.108
```

Open **http://127.0.0.1:8080**. On first use, get the unlock password in a separate private terminal and finish the setup wizard.

```bash
ssh ubuntu@192.168.1.108 'sudo docker compose -f /opt/orderly-jenkins/compose.yml exec -T jenkins cat /var/jenkins_home/secrets/initialAdminPassword'
```

The controller keeps its configuration, credentials and jobs in the `jenkins_home` volume. Follow the [Orderly Jenkins and Argo CD setup](https://github.com/ThanhMiracle/orderly-micro/blob/master/orderly-infra/JENKINS-ARGOCD.md) for the agent, Harbor, credentials and jobs.

`make orderly` runs the optional `playbooks/85-orderly.yml` after the normal stages. It creates the empty database, changes PostgreSQL and Redis listeners on the dedicated lab VMs, restarts them on configuration changes and writes the `orderly-redis` Secret on the workload cluster. Set `vault_orderly_redis_password` to a quoted 64-character random hex string in Vault first. After this step use `make verify` for the authenticated Redis check. The optional stage is excluded from `make install`.

### PostgreSQL

`make postgresql` installs the Ubuntu PostgreSQL package on `postgresql-01`, enables the service, and verifies it with a local SQL query. On a fresh install, the `postgres` database role has no password and local administration uses the `postgres` operating-system account.

To set a database password, add the following entry to `inventories/lab/group_vars/all/vault.yml`. Use `ansible-vault edit inventories/lab/group_vars/all/vault.yml` for an existing encrypted file. Replace `CHANGE_ME` with your chosen password, then run `make deps` and `make postgresql` from the repo directory. Updating the value and rerunning the stage rotates the password.

```yaml
vault_postgresql_password: "CHANGE_ME"
```

To test the password through the VM's local TCP connection, use the prompt from this command.

```bash
ssh -t ubuntu@192.168.1.109 'psql -h 127.0.0.1 -U postgres -d postgres -W'
```

Use SSH to open a local peer-authenticated administrative session.

```bash
ssh -t ubuntu@192.168.1.109 'sudo -u postgres psql'
```

### Redis

`make redis` installs and enables Redis on `redis-01` with Ubuntu's default configuration. Check the local Redis listener over SSH and expect `PONG`.

```bash
ssh ubuntu@192.168.1.110 'redis-cli -h 127.0.0.1 ping'
```

## 5. Test failover

Follow [docs/operations.md](docs/operations.md). Test one master failure at a time to keep etcd quorum. A physical Proxmox outage takes all VMs offline.

## Repo layout
```
inventories/lab/               # hosts.ini and grouped configuration/Vault example
playbooks/                     # sequential installation and verification stages
roles/common/                  # hostname, host entries and time sync
roles/docker/                  # Docker and Compose
roles/harbor/                  # private CA, HTTPS Harbor
roles/kube_node/               # containerd, kernel, packages, registry trust
roles/api_lb/                  # HAProxy + Keepalived on all main masters
roles/etcd_pki/                # CA and certificates
roles/etcd/                    # TLS external etcd
roles/etcd_client/             # API server credentials
roles/helm/                    # pinned Helm binary
roles/kube_init/               # upstream kubeadm+Cilium for both clusters
roles/nfs_server/              # NFS export
roles/argocd_access/           # namespace RBAC in workload cluster
roles/argocd/                  # Helm + remote cluster registration
roles/jenkins/                 # Jenkins Compose deployment and login check
roles/postgresql/              # standalone PostgreSQL and SQL health check
roles/redis/                   # standalone Redis and PING health check
docs/                          # firewall, verification, backups, failover
examples/                      # sample Argo CD Application and PVC
site.yml                       # full orchestration entrypoint
Makefile                       # simple stage commands
```

This package has been statically checked for YAML and the supplied inventory. It has not been installed or integration-tested on your Proxmox VMs; use the staged approach. The build environment did not have Ansible/Helm or their dependencies available, so run `make check` after installing requirements.



for i in {101..111}; do
    echo "Connecting to 192.168.1.$i"
    ssh -i ~/.ssh/id_ed25519 \
        -o StrictHostKeyChecking=ask \
        ubuntu@192.168.1.$i hostname
done
