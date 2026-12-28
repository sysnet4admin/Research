#!/usr/bin/env bash
# 2026-10-21 btrfs NeMo 실패 원인 진단(측정 아님). CRI pull 진행 타임아웃을 3h 로 늘리고(0s 는 pull 이 멈춰서 바꿨다, diag-zero/) 레이어 진행과 containerd 고루틴을 샘플링한다.
# 사용: sudo btrfs-diag.sh <상한 초>
set -uo pipefail
DL="${1:-6000}"
O=/var/tmp/btrfs-diag; rm -rf $O; mkdir -p $O/gr
REF=192.168.1.154:5000/nemo:26.08; NS=k8s.io; MNT=/var/lib/snaproot
snap-disk btrfs > $O/disk.out 2>&1 || { echo "disk fail" > $O/status; exit 1; }
snap-mode btrfs > $O/mode.out 2>&1 || { echo "mode fail" > $O/status; exit 1; }
python3 - <<'P'
p='/etc/containerd/config.toml'; s=open(p).read()
a='  snapshotter = "btrfs"\n'
assert a in s
s=s.replace(a, a+'  image_pull_progress_timeout = "3h"\n',1)
s+='\n[debug]\n  address = "/run/containerd/debug.sock"\n'
open(p,'w').write(s)
P
systemctl restart containerd; for i in $(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done
containerd config dump 2>/dev/null | grep -E 'image_pull_progress_timeout' > $O/config-check.txt
ctr plugins ls | awk '$2=="btrfs"' >> $O/config-check.txt
crictl rmi --all >/dev/null 2>&1; ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
( i=0; while [ ! -f $O/done ]; do t=$(date +%s)
  ls=$(ctr -n $NS snapshots --snapshotter btrfs ls 2>/dev/null)
  nc=$(echo "$ls" | awk 'NR>1 && $3=="Committed"' | wc -l); na=$(echo "$ls" | awk 'NR>1 && $3=="Active"' | wc -l)
  echo "$t $nc $na $(cat /sys/class/net/eth1/statistics/rx_bytes) $(df -B1 --output=used $MNT | tail -1 | tr -d ' ')" >> $O/samples.txt
  [ $((i % 2)) = 0 ] && ctr pprof goroutines > $O/gr/$t.txt 2>/dev/null
  i=$((i+1)); sleep 15; done ) &
SP=$!
t0=$(date +%s.%N); echo "start $t0" > $O/status
timeout "$DL" crictl pull $REF > $O/pull.out 2>&1; rc=$?
t1=$(date +%s.%N); echo "end $t1 rc=$rc dur=$(python3 -c "print(round($t1-$t0,1))")" >> $O/status
touch $O/done; wait $SP 2>/dev/null
ctr -n $NS snapshots --snapshotter btrfs ls > $O/snaps.txt 2>&1
for k in $(awk 'NR>1{print $1}' $O/snaps.txt); do ctr -n $NS snapshots --snapshotter btrfs info "$k"; done > $O/snapinfo.json 2>&1
journalctl -u containerd --since "@${t0%.*}" --no-pager | grep -v level=debug > $O/journal.txt
echo finished >> $O/status
