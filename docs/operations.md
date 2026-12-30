# Operations and prerequisites

## Network rules

Use your existing Proxmox/cloud firewall (this repo does not flush or replace firewall rules). Permit traffic only as needed, never expose the lab directly to the Internet. Verify Ubuntu firewalls as well.

| Protocol / port | Source → destination | Purpose |
|---|---|---|
| TCP 22 | laptop → each VM | Ansible and SSH tunnels |
| IP protocol 112 | all three masters ↔ each other | Keepalived unicast VRRP |
| TCP 8443 | K8s nodes, admin, Argo, monitoring → VIP | Highly available workload API |
| TCP 6443 | master peers, control plane, monitoring → all three masters | API backend / API metrics |
| TCP 2379 | all three masters → all four etcd members | Mutual TLS etcd client |
| TCP 2380 | all four etcd members ↔ each other | Mutual TLS etcd peer |
| TCP 10250 | main control plane → all main nodes | Kubelet API |
| UDP 8472 | all main K8s nodes ↔ each other | Cilium VXLAN |
| TCP 4240 | main K8s nodes ↔ each other | Cilium health |
| TCP 2049 | all five main K8s VMs → storage-01 | NFSv4.1 |
| TCP 443 | K8s VM / authorized clients → Harbor | HTTPS registry |
| TCP 9100 | monitoring-01 → all inventory VMs | Host metrics exporter (unauthenticated, restrict access) |
| TCP 80/443 | trusted app clients → VIP | Application HAProxy frontend |
| TCP 30080/30443 | all three masters → main worker VMs | App ingress NodePorts |

Kubernetes uses additional component and cluster-internal traffic. Permit trusted bidirectional traffic between the five workload Kubernetes VMs. The management Kubernetes node needs its own local cluster networking and remote API reachability to the workload cluster.
Allow DNS/NTP and outbound HTTPS to APT, release, chart, and image sources. Use tunnels for ports 3000 and 9090 and for Argo's internal services. NFS is root-squashed and restricted to the five workload Kubernetes nodes. Configure per-workload permissions and encryption for sensitive data.

## Add the third master to an existing lab

Confirm that `k8s-master-03` is reachable at `192.168.1.111` and trust its SSH host key after comparing the fingerprint from the VM console. Verify the existing etcd members are healthy and save and verify an etcd snapshot using the backup procedure below. Then run the stages from `orderly-ansible`.

```bash
make common
make kubernetes
make storage
make monitoring
make verify
```

The Kubernetes stage enrolls the new etcd peer as a learner, starts it with the existing cluster configuration, and promotes it after it catches up. It then joins the new master to Kubernetes and configures its default kubeconfig. Storage and monitoring pick up the additional node when those stages run. [etcd runtime reconfiguration](https://etcd.io/docs/v3.6/op-guide/runtime-configuration/)

## Verify and troubleshoot

```bash
make verify
# On each master
sudo systemctl status haproxy keepalived etcd --no-pager
sudo ip -br address
sudo haproxy -c -f /etc/haproxy/haproxy.cfg
sudo journalctl -u haproxy -u keepalived -u etcd -n 100 --no-pager
# Workload Kubernetes
sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf get nodes
sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf get --raw=/readyz
sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf get events -A --sort-by=.lastTimestamp
sudo journalctl -u kubelet -n 100 --no-pager
# Check external etcd members from a healthy master
sudo etcdctl --endpoints=https://192.168.1.101:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/apiserver-etcd-client.crt --key=/etc/kubernetes/pki/apiserver-etcd-client.key endpoint status --cluster --write-out=table
# On storage-01
sudo exportfs -v
# On harbor-01
cd /opt/orderly/harbor && sudo docker compose ps
# On monitoring-01
cd /opt/orderly-monitoring && sudo docker compose ps
```

If kubeadm partially initialized a node, diagnose containerd/kubelet logs and existing static Pod manifests. Do not automatically run kubeadm reset, remove /var/lib/etcd or restore an arbitrary snapshot. Never recreate the CA independently.

## Controlled API VIP failover test

1. From laptop, verify current context points to the workload cluster and use `KUBECONFIG=artifacts/main.kubeconfig kubectl get nodes`.
2. Confirm all four etcd members are healthy and all three masters are Ready. Identify the existing VIP owner with `ip -br addr` on each master.
3. Start repeated readiness checks in a terminal:
   `while true; do date; KUBECONFIG=artifacts/main.kubeconfig kubectl --request-timeout=5s get --raw=/readyz; sleep 2; done`
4. On the current owner only, run `sudo systemctl stop keepalived`. Confirm that the VIP appears on another master and readiness recovers. Restore with `sudo systemctl start keepalived`.
5. Once all four etcd members are healthy again, stop one master VM through Proxmox to test a VM failure. Observe API readiness and surviving nodes, then restart it. Verify etcd, VIP ownership, and pods again before testing another VM. A short reconnection is possible.
6. Application failover requires replicas across workers, suitable anti-affinity, readiness probes, and healthy Ingress pods. Two workers alone don't guarantee that your six service workloads are redundant.

## Backups

- Take encrypted etcd snapshots from one healthy external member with etcdctl and copy them off the physical Proxmox server:
  `sudo etcdctl --endpoints=https://192.168.1.101:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/apiserver-etcd-client.crt --key=/etc/kubernetes/pki/apiserver-etcd-client.key snapshot save /root/orderly-etcd.db`
- Verify snapshots with etcdutl snapshot status. Protect the external CA/signing key at /root/orderly-etcd-pki, and both clusters' /etc/kubernetes/pki directories. The management cluster's local etcd needs its own backup. Back up cluster manifests/secrets with access control.
- Use supported Harbor backup procedures (database and registry data, config, CA), independent NFS data backups, and Grafana/Prometheus volume backups. Keep encrypted copies away from the single Proxmox host. No automated destructive restore is supplied.
- Rotate the Argo and metrics service account token Secrets through Kubernetes and rerun their respective stages to refresh copies; revoke old tokens only after verifying access. For certificates, plan rotation **before** expiry. These bootstrap certs are not an automated certificate lifecycle.
