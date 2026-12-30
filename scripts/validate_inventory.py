#!/usr/bin/env python3
"""Dependency-free consistency validation of the supplied lab inventory."""
from pathlib import Path
import re, ipaddress
path = Path(__file__).resolve().parents[1] / "inventories/lab/hosts.ini"
groups = {}
current = None
for line in path.read_text().splitlines():
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    if line.startswith("["):
        current = line.strip("[]")
        groups[current] = {}
        continue
    if ":" in current:
        continue
    name, *attributes = line.split()
    groups[current][name] = dict(a.split("=", 1) for a in attributes)
expected = {
    "control_plane": {
        "k8s-master-01": "192.168.1.101",
        "k8s-master-02": "192.168.1.102",
        "k8s-master-03": "192.168.1.111",
    },
    "worker": {"k8s-worker-01": "192.168.1.103", "k8s-worker-02": "192.168.1.104"},
    "harbor": {"harbor-01": "192.168.1.105"},
    "storage": {"storage-01": "192.168.1.106"},
    "argocd": {"argocd-01": "192.168.1.107"},
    "monitoring": {"monitoring-01": "192.168.1.108"},
    "postgresql": {"postgresql-01": "192.168.1.109"},
    "redis": {"redis-01": "192.168.1.110"},
}
for group, members in expected.items():
    assert {n: a["ansible_host"] for n, a in groups[group].items()} == members, group
assert set(groups["etcd"]) == set(expected["control_plane"]) | set(expected["storage"])
assert "[kubernetes:children]\ncontrol_plane\nworker" in path.read_text()
assert "kube_api_vip=192.168.1.100" in path.read_text()
assert "ansible_user=ubuntu" in path.read_text()
print("Validated the eleven hosts, IPs, etcd membership, main K8s group, and API VIP.")
