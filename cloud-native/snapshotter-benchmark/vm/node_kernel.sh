#!/usr/bin/env bash
# 측정 노드에 HWE 커널(7.0)을 설치한다. 설치 뒤 재부팅은 호출하는 쪽이 한다.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq linux-generic-hwe-24.04 >/dev/null
ls /boot/vmlinuz-7.* && echo "HWE 커널 설치됨"
