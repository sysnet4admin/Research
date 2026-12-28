#!/usr/bin/env bash
# 2차 필터 G4(2026-10-21): zfs 콜드 절차 확인. 측정 노드에서 root 로 실행. 사용: snap2-zfscold <zfs|zfs-arc4g> <image>
# 이미지가 이미 받아져 있을 때 부른다(snap2-pccheck 뒤). drop_caches 만 한 뒤와, containerd 를 멈추고 pool 을 export/import 한 뒤의
# ARC 데이터 크기를 남기고, import 뒤에도 그 이미지로 컨테이너를 만들고 지울 수 있는지 본다. 3차의 zfs 읽기 전 절차로 쓸지 정하는 데 쓴다.
set -uo pipefail
COND="$1"; IMG="$2"; REF="192.168.1.154:5000/$IMG"; NS=k8s.io; POOL=ctrdz
arcd() { awk '$1=="data_size"{print int($3/1024)}' /proc/spl/kstat/zfs/arcstats; }
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2; a_drop=$(arcd)
t0=$(date +%s.%N)
systemctl stop containerd
zpool export "$POOL"; erc=$?
zpool import -o cachefile=none -d /dev "$POOL"; irc=$?
systemctl start containerd; for i in $(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done
t1=$(date +%s.%N); a_imp=$(arcd)
ctr -n $NS run --rm --snapshotter zfs "$REF" zc$RANDOM true >/dev/null 2>/tmp/zc.err; rrc=$?
mounted=$(zfs get -H -o value mounted "$POOL/snap")
ok=false; [ "$erc" = 0 ] && [ "$irc" = 0 ] && [ "$rrc" = 0 ] && ok=true
echo "{\"cond\":\"$COND\",\"image\":\"$IMG\",\"ok\": $ok,\"arc_data_kb_after_drop\":$a_drop,\"arc_data_kb_after_import\":$a_imp,\"export_rc\":$erc,\"import_rc\":$irc,\"run_rc\":$rrc,\"snap_mounted\":\"$mounted\",\"cycle_s\":$(python3 -c "print(round($t1-$t0,1))"),\"err\":\"$(tail -c 200 /tmp/zc.err | tr '\n"' ' ')\"}"
