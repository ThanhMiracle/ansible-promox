# Orderly — Proxmox lab platform with Ansible

Install the infrastructure **after Terraform has created the nine Ubuntu VMs**. No K3s is used. The workload Kubernetes cluster is independent of Argo CD and monitoring.

## Topology

| VM | IP | Role |
|---|---|---|
| k8s-master-01 | 192.168.1.101 | Kubernetes control plane, external etcd member, HAProxy + Keepalived (preferred VIP owner) |
| k8s-master-02 | 192.168.1.102 | Kubernetes control plane, external etcd member, HAProxy + Keepalived (backup VIP owner) |
| k8s-worker-01 | 192.168.1.103 | Kubernetes worker |
| k8s-worker-02 | 192.168.1.104 | Kubernetes worker |
| harbor-01 | 192.168.1.105 | Standalone Harbor over HTTPS with Docker Compose |
| storage-01 | 192.168.1.106 | NFS storage + third external etcd member |
| argocd-01 | 192.168.1.107 | **Independent upstream Kubernetes/kubeadm cluster**; Argo CD via Helm |
| monitoring-01 | 192.168.1.108 | Standalone Docker Compose: Prometheus and Grafana |
| postgresql-01 | 192.168.1.109 | Standalone PostgreSQL |

```mermaid
flowchart TB
  VIP["192.168.1.100 · API :8443 · apps :80/443"]
  M1["master-01 .101<br/>HAProxy / Keepalived / API / etcd"]
  M2["master-02 .102<br/>HAProxy / Keepalived / API / etcd"]
  W1["worker-01 .103"]
  W2["worker-02 .104"]
  S["storage-01 .106<br/>NFS + etcd"]
  H["harbor-01 .105<br/>HTTPS registry"]
  A["argocd-01 .107<br/>separate kubeadm K8s + Argo CD"]
  P["monitoring-01 .108<br/>Prometheus + Grafana"]
  DB["postgresql-01 .109<br/>PostgreSQL"]
  VIP --> M1 & M2
  M1 <--> M2
  M1 & M2 <--> S
  M1 & M2 --> W1 & W2
  W1 & W2 --> S
  W1 & W2 --> H
  A --> VIP
  P --> VIP
  P --> M1 & M2 & W1 & W2 & H & S & A & DB
```

The API frontend on both masters listens on TCP 8443, not 6443, because kube-apiserver already owns 6443. Keepalived moves a single VIP between the two VMs. App HTTP/HTTPS frontends connect to the Helm-installed HAProxy Ingress Controller on worker NodePorts 30080/30443. TLS termination for applications belongs to the Ingress, not the host HAProxy. If `install_haproxy_ingress: false`, both the app frontends and the chart installation are skipped.

Three external etcd members use mutual TLS and majority quorum. The CA signing key remains on the first master. Losing one etcd member is tolerable; losing two is not. Kubernetes doesn't run on the storage or Harbor VMs. Monitoring has only one lightweight kube-state-metrics collector inside the workload cluster; Prometheus and Grafana themselves are outside it.

**This is a lab architecture**, not production HA. All VMs share one physical Proxmox host; registry, storage, Argo CD and monitoring are single points of failure. Two K8s masters can tolerate one master VM failure only while two etcd members and a reachable API LB remain available. NFS is not a safe universal database storage backend.

## Prerequisites

- Recommended Ubuntu Server 24.04 LTS amd64 clean cloud-init templates (22.04 may also work with the required apt packages available).
- Every VM has its inventory static IP, unique machine ID/SSH host keys, working DNS, internet egress, SSH key authentication, and passwordless sudo for `ubuntu` (or use `--ask-become-pass`).
- The VIP 192.168.1.100 is unused, excluded from DHCP, and on the same L2 LAN as both masters. Allow VRRP IP protocol 112 between the masters and gratuitous ARP. Check Proxmox IP filter/VLAN settings; VIP move must not be blocked. The default IPv4 interface is assumed to be this LAN; override `vrrp_interface` per host if needed.
- Main cluster pod CIDR 10.244.0.0/16, services 10.96.0.0/12. Management cluster pod CIDR 10.245.0.0/16 and services 10.112.0.0/12. Confirm no overlap with any VPN or routed network.
- Do not use this repo on already initialized clusters or an existing Harbor instance unless reviewed. It creates/reconfigures host packages and services, disables swap on K8s nodes and changes hostnames. It never performs kubeadm reset, deletes disks, or wipes etcd.
- Verify the VMs have sufficient RAM and disk. The Terraform totals are 30 GiB RAM, 22 vCPU, and 250 GiB of disk. Harbor needs around 4 GiB RAM. For standalone kubeadm and Argo CD, 4 GiB is tight. Prometheus retention is 7 days or 5 GB, whichever limit applies first. Docker image pulls and PostgreSQL data can fill disks quickly.
- Before first execution verify upstream version/security support and chart availability; pinned versions are initial lab baselines, not a guarantee of current patched versions. Kubernetes uses the latest available patch in the configured minor on a clean install and then holds the packages.

## 1. Prepare your laptop

```bash
cd orderly-ansible
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
make deps
```

Verify the exact IPs in `inventories/lab/hosts.ini`. The additional groups are derived for cleaner playbooks. The nine inventory hosts retain the IPs and names you supplied.

Trust each new VM's SSH host key only after comparing the fingerprint from the VM console. Do not globally disable host-key checking. If your cloud-init SSH private key is not the default, pass `--private-key ~/.ssh/YOUR_KEY` in ANSIBLE_ARGS.

## 2. Set secrets

```bash
cp inventories/lab/group_vars/all/vault.yml.example inventories/lab/group_vars/all/vault.yml
# Replace all CHANGE_ME values with unique, strong passwords before encrypting.
nano inventories/lab/group_vars/all/vault.yml
ansible-vault encrypt inventories/lab/group_vars/all/vault.yml
```

The vault file, local kubeconfigs, and a vault password file are ignored by Git. Do not commit plaintext credentials.
Harbor's admin/database and Grafana's admin passwords are initial provisioning credentials; changing Vault variables alone does not rotate existing database/admin credentials. Rotate them through the services' supported workflows.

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
make monitoring
make postgresql
make verify
```

`make install` imports the same plays. Re-run a failed stage after addressing its cause; first bootstrap is guarded using existing config files. If kubeadm fails partway, inspect the node rather than deleting config or rerunning reset. Rerunning after a partially completed join may require explicit repair. Version changes, CA renewal, etcd membership changes, and Kubernetes upgrades require a separate reviewed maintenance procedure — do not simply change pinned variables. Never run an HA bootstrap with an arbitrary `--limit`; cross-host steps rely on the full inventory.

## 4. Access services

### Main Kubernetes and ingress
```bash
ssh ubuntu@192.168.1.101
sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf get nodes -o wide
sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf get pods -A
sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf get ingressclass,storageclass
```
The main cluster must list **only the two masters and two workers**.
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
Open a secure SSH tunnel:
```bash
ssh -L 8081:127.0.0.1:8081 -t ubuntu@192.168.1.107 \
  'sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf -n argocd port-forward svc/argocd-server 8081:443'
```
Open `https://localhost:8081` (Argo CD's own initial self-signed certificate; verify the host/channel). Username `admin`. Obtain the initial password from a private terminal:
```bash
ssh ubuntu@192.168.1.107 'sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo'
```
Change it immediately through Argo CD. Argo CD already has a TLS-verified remote cluster registration for `https://192.168.1.100:8443`; it is scoped to the `orderly` namespace. It cannot manage cluster-wide CRDs or ClusterRoles by default. Create each Application using your actual service Git repo/path and destination namespace orderly. No application code, Git credentials, or Jenkins pipeline are fabricated. A multi-service application example is under `examples/`.

The Argo CD VM has its own local stacked etcd and one K8s node. Its admin kubeconfig is not the main cluster kubeconfig. Argo CD uses a long-lived namespace admin service-account token, not cluster-admin; secure and rotate it. If you add namespaces, create equivalent scoped permissions and update registration after reviewing access.

### Monitoring — no K8s install
```bash
ssh -N -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 ubuntu@192.168.1.108
```
- Grafana: http://localhost:3000 — admin, Vault password; Prometheus preconfigured as datasource.
- Prometheus: http://localhost:9090 — queries and Targets UI.
- Metrics: all nine VMs via Node Exporter, each main Kubernetes API server, Kubernetes object state via kube-state-metrics. This minimal stack does not collect kubelet/cAdvisor container CPU/memory metrics, app-specific metrics or logs automatically; extend only using scoped metrics access. The external metrics token has read access to the API metrics endpoint and service proxy in the dedicated metrics namespace. Both monitoring data volumes are local to monitoring-01.

### PostgreSQL

`make postgresql` installs the Ubuntu PostgreSQL package on `postgresql-01`, enables the service, and verifies it with a local SQL query. The stage uses Ubuntu's default database configuration. Use SSH to open an administrative session.

```bash
ssh -t ubuntu@192.168.1.109 'sudo -u postgres psql'
```

## 5. Test failover

Follow [docs/operations.md](docs/operations.md). A single physical Proxmox outage still takes all VMs offline. Never shut down both masters together as a test.

## Repo layout
```
inventories/lab/               # hosts.ini and grouped configuration/Vault example
playbooks/                     # sequential installation and verification stages
roles/common/                  # hostname, time sync, node exporter
roles/docker/                  # Docker and Compose
roles/harbor/                  # private CA, HTTPS Harbor
roles/kube_node/               # containerd, kernel, packages, registry trust
roles/api_lb/                  # HAProxy + Keepalived on BOTH masters
roles/etcd_pki/                # CA and certificates
roles/etcd/                    # TLS external etcd
roles/etcd_client/             # API server credentials
roles/helm/                    # pinned Helm binary
roles/kube_init/               # upstream kubeadm+Cilium for both clusters
roles/nfs_server/              # NFS export
roles/argocd_access/           # namespace RBAC in workload cluster
roles/argocd/                  # Helm + remote cluster registration
roles/monitoring_access/       # scoped metrics identity and KSM
roles/monitoring/              # external Grafana and Prometheus Compose
roles/postgresql/              # standalone PostgreSQL and SQL health check
docs/                          # firewall, verification, backups, failover
examples/                      # sample Argo CD Application and PVC
site.yml                       # full orchestration entrypoint
Makefile                       # simple stage commands
```

This package has been statically checked for YAML and the supplied inventory. It has not been installed or integration-tested on your Proxmox VMs; use the staged approach. The build environment did not have Ansible/Helm or their dependencies available, so run `make check` after installing requirements.



for i in {101..109}; do
    echo "Connecting to 192.168.1.$i"
    ssh -i ~/.ssh/id_ed25519 \
        -o StrictHostKeyChecking=ask \
        ubuntu@192.168.1.$i hostname
done
