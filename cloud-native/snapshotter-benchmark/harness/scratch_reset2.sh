#!/usr/bin/env bash
# scratch_reset.sh 의 사본(2026-10-22, 3차 러너용). 2차 필터(10-22 밤)가 원본을 쓰므로 원본은 고치지 않는다.
# 바뀐 것(재실행 규칙 판정 J14, R6):
#   (1) VM 상태가 running 이 아니어도(paused, stuck 등) poweroff 가 아니면 전원을 끄고 poweroff 가 될 때까지 확인한다.
#       VBox 는 호스트 I/O 오류 때 VM 을 paused 로 둔다(10-02 는 stopping 에서 멈췄다).
#   (2) 지우기 전 VDI 크기를 결과 줄에 남긴다(조건 1개 동안 작업 VDI 가 얼마나 커지는지 보려고).
# 원래 설명: 측정 노드의 작업 디스크(VDI)를 빈 디스크로 다시 만든다(호스트 M4 에서 실행). 게스트가 지운 블록을 VDI 가 돌려주지 않아
# 한 회차에 100GB 넘게 커진다(10-06 상한 시험). VM 정지 -> VDI 삭제와 재생성(writethrough, 400GB) -> 기동 -> ssh 와 마운트 확인.
# 게스트의 erofs-scratch.service(vm/scratch_format.sh)가 부팅 때 빈 디스크를 ext4 로 만들어 마운트한다.
set -uo pipefail
VM=w1-erofs; CTL="VirtIO Controller"; PORT=1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; VMDIR="$DIR/../vm"
VDI="$HOME/VirtualBox VMs/erofs-benchmark/w1-erofs-scratch.vdi"
KEY="$VMDIR/.vagrant/machines/$VM/virtualbox/private_key"
w1() { ssh -n -i "$KEY" -p 60281 -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR vagrant@127.0.0.1 "$@"; }
state() { VBoxManage showvminfo "$VM" --machinereadable 2>/dev/null | awk -F'"' '/^VMState=/{print $2}'; }

# 정지: running 이면 정상 종료를 기다리고, 그래도 poweroff 가 아니면(paused 포함) 전원 차단
st0=$(state)
if [ "$st0" = running ]; then
  timeout 30 ssh -n -i "$KEY" -p 60281 -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    vagrant@127.0.0.1 "sudo systemctl poweroff" >/dev/null 2>&1 || true
  for i in $(seq 1 30); do [ "$(state)" = running ] || break; sleep 4; done
fi
for i in 1 2 3; do
  case "$(state)" in poweroff|aborted) break ;; esac
  VBoxManage controlvm "$VM" poweroff >/dev/null 2>&1; sleep 5
done
case "$(state)" in poweroff|aborted) ;; *) echo "scratch_reset: VM 이 꺼지지 않음(처음 $st0, 지금 $(state))"; exit 1 ;; esac

pre=$([ -f "$VDI" ] && ls -l "$VDI" | awk '{printf "%.1fGB", $5/1e9}' || echo none)
VBoxManage storageattach "$VM" --storagectl "$CTL" --port $PORT --device 0 --medium none >/dev/null 2>&1 || true
[ -f "$VDI" ] && { VBoxManage closemedium disk "$VDI" --delete >/dev/null 2>&1 || rm -f "$VDI"; }
VBoxManage createmedium disk --filename "$VDI" --size $((400*1024)) --format VDI >/dev/null || { echo "scratch_reset: 생성 실패(지우기 전 $pre)"; exit 1; }
VBoxManage modifymedium disk "$VDI" --type writethrough
VBoxManage storageattach "$VM" --storagectl "$CTL" --port $PORT --device 0 --type hdd --medium "$VDI" \
  --discard on --nonrotational on || { echo "scratch_reset: 연결 실패(지우기 전 $pre)"; exit 1; }

for try in 1 2; do
  VBoxManage startvm "$VM" --type headless >/dev/null 2>&1
  for i in $(seq 1 36); do w1 true 2>/dev/null && break; sleep 5; done
  if w1 "mountpoint -q /var/lib/containerd && systemctl is-active -q containerd && test \$(df -B1G --output=used /var/lib/containerd | tail -1) -lt 2"; then
    echo "scratch_reset: ok ($(ls -lh "$VDI" | awk '{print $5}'), 지우기 전 $pre, 처음 상태 $st0)"; exit 0
  fi
  echo "scratch_reset: 기동 확인 실패(시도 $try). 다시 켠다"
  VBoxManage controlvm "$VM" poweroff >/dev/null 2>&1; sleep 5
done
echo "scratch_reset: 기동 확인 실패(지우기 전 $pre)"
exit 1
