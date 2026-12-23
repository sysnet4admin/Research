#!/usr/bin/env bash
# 컨트롤 플레인(2026-10-13). 측정 대상이 아니라 apt 의 containerd.io 를 쓴다. agentic-ai/agentgateway-study/test-cluster 와 같은 Calico.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
apt-get update -qq
apt-get install -y -qq kubelet=$1 kubectl=$1 kubeadm=$1 containerd.io=$2 >/dev/null
containerd config default > /etc/containerd/config.toml
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml
printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\nimage-endpoint: unix:///run/containerd/containerd.sock\n' > /etc/crictl.yaml
systemctl restart containerd; systemctl enable --now kubelet
kubeadm init --token 123456.1234567890123456 --token-ttl 0 --pod-network-cidr=172.16.0.0/16 \
  --apiserver-advertise-address=192.168.1.156 --cri-socket=unix:///run/containerd/containerd.sock
mkdir -p /root/.kube; cp /etc/kubernetes/admin.conf /root/.kube/config
kubectl --kubeconfig /etc/kubernetes/admin.conf apply -f https://raw.githubusercontent.com/sysnet4admin/IaC/main/k8s/CNI/calico-quay-v3.31.2.yaml
