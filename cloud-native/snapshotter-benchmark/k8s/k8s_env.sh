#!/usr/bin/env bash
# 두 노드 공통(2026-10-13). agentic-ai/agentgateway-study/test-cluster/k8s_env_build.sh 를 이 클러스터 주소로 옮긴 것.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
swapoff -a; sed -i.bak -r 's/(.+swap.+)/#\1/' /etc/fstab
mkdir -p /etc/apt/keyrings
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /" > /etc/apt/sources.list.d/kubernetes.list
printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-k8s.conf; sysctl -q --system
echo br_netfilter > /etc/modules-load.d/k8s.conf; modprobe br_netfilter
echo "127.0.0.1 localhost" > /etc/hosts
echo "192.168.1.156 cp-erofs-k8s" >> /etc/hosts
echo "192.168.1.157 w1-erofs-k8s" >> /etc/hosts
