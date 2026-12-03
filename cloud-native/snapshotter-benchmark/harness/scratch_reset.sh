#!/usr/bin/env bash
# 측정 노드의 작업 디스크(VDI)를 빈 디스크로 다시 만든다(호스트 M4 에서 실행).
# 2026-10-06: 게스트가 지운 블록을 VDI 가 돌려주지 않아 한 회차에 100GB 넘게 커진다(상한 시험).
# 러너가 회차마다 부른다. VM 정지 -> VDI 삭제와 재생성(writethrough, 400GB) -> 기동 -> ssh 와 마운트 확인.
# 게스트의 erofs-scratch.service(vm/scratch_format.sh)가 부팅 때 빈 디스크를 ext4 로 만들어 마운트한다.
set -uo pipefail
VM=w1-erofs; CTL="VirtIO Controller"; PORT=1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; VMDIR="$DIR/../vm"
VDI="$HOME/VirtualBox VMs/erofs-benchmark/w1-erofs-scratch.vdi"
KEY="$VMDIR/.vagrant/machines/$VM/virtualbox/private_key"
w1() { ssh -n -i "$KEY" -p 60281 -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR vagrant@127.0.0.1 "$@"; }
running() { VBoxManage showvminfo "$VM" --machinereadable | grep -q '^VMState="running"'; }

# 정지: 정상 종료를 기다리고 안 되면 전원 차단
if running; then
  w1 "sudo systemctl poweroff" >/dev/null 2>&1 || true
  for i in $(seq 1 30); do running || break; sleep 4; done
  running && { VBoxManage controlvm "$VM" poweroff >/dev/null 2>&1; sleep 5; }
fi
running && { echo "scratch_reset: VM 이 꺼지지 않음"; exit 1; }

VBoxManage storageattach "$VM" --storagectl "$CTL" --port $PORT --device 0 --medium none >/dev/null 2>&1 || true
[ -f "$VDI" ] && { VBoxManage closemedium disk "$VDI" --delete >/dev/null 2>&1 || rm -f "$VDI"; }
VBoxManage createmedium disk --filename "$VDI" --size $((400*1024)) --format VDI >/dev/null || { echo "scratch_reset: 생성 실패"; exit 1; }
VBoxManage modifymedium disk "$VDI" --type writethrough
VBoxManage storageattach "$VM" --storagectl "$CTL" --port $PORT --device 0 --type hdd --medium "$VDI" \
  --discard on --nonrotational on || { echo "scratch_reset: 연결 실패"; exit 1; }

for try in 1 2; do
  VBoxManage startvm "$VM" --type headless >/dev/null 2>&1
  for i in $(seq 1 36); do w1 true 2>/dev/null && break; sleep 5; done
  if w1 "mountpoint -q /var/lib/containerd && systemctl is-active -q containerd && test \$(df -B1G --output=used /var/lib/containerd | tail -1) -lt 2"; then
    echo "scratch_reset: ok ($(ls -lh "$VDI" | awk '{print $5}'))"; exit 0
  fi
  echo "scratch_reset: 기동 확인 실패(시도 $try). 다시 켠다"
  VBoxManage controlvm "$VM" poweroff >/dev/null 2>&1; sleep 5
done
exit 1
