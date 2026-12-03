#!/usr/bin/env bash
# 측정 워커(2026-10-13). node_runtime.sh 가 깐 containerd 2.4.1 을 그대로 쓴다(apt containerd.io 를 깔지 않는다).
# kubelet 은 systemd cgroup 이라 containerd 설정은 erofs-mode-k(runc SystemdCgroup=true 를 더한 erofs-mode-c 사본)로 쓴다.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq kubelet=$1 kubectl=$1 kubeadm=$1 >/dev/null
printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\nimage-endpoint: unix:///run/containerd/containerd.sock\ntimeout: 3600\n' > /etc/crictl.yaml
mkdir -p /var/lib/erofs-cache
grep -q LABEL=erofs-cache /etc/fstab || echo "LABEL=erofs-cache /var/lib/erofs-cache ext4 defaults,noatime,nofail,x-systemd.device-timeout=10s 0 2" >> /etc/fstab
install -m755 /tmp/erofs-mode-k /usr/local/bin/erofs-mode-k; install -m755 /tmp/erofs-mode-c /usr/local/bin/erofs-mode-c
/usr/local/bin/erofs-mode-k overlayfs off
systemctl enable --now kubelet
kubeadm join --token 123456.1234567890123456 --discovery-token-unsafe-skip-ca-verification 192.168.1.156:6443 \
  --cri-socket=unix:///run/containerd/containerd.sock
