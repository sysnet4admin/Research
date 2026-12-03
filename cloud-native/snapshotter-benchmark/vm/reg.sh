#!/usr/bin/env bash
# 레지스트리 VM: distribution(registry) v3.1.2 바이너리를 systemd 로 띄운다. 저장소는 /var/lib/registry(추가 디스크).
set -euo pipefail
V=3.1.2
cd /tmp
curl -fsSLO "https://github.com/distribution/distribution/releases/download/v${V}/registry_${V}_linux_arm64.tar.gz"
tar -xzf "registry_${V}_linux_arm64.tar.gz" registry
install -m 755 registry /usr/local/bin/registry
mkdir -p /etc/registry
cat > /etc/registry/config.yml <<CFG
version: 0.1
log:
  level: info
storage:
  filesystem:
    rootdirectory: /var/lib/registry
  delete:
    enabled: true
http:
  addr: :5000
CFG
cat > /etc/systemd/system/registry.service <<UNIT
[Unit]
Description=distribution registry
After=network-online.target
[Service]
ExecStart=/usr/local/bin/registry serve /etc/registry/config.yml
Restart=always
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now registry
sleep 2
curl -fsS http://127.0.0.1:5000/v2/ && echo " registry ok $(/usr/local/bin/registry --version 2>&1 | head -1)"
