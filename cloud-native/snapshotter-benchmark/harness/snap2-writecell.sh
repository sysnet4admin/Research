#!/usr/bin/env bash
# 쓰기 비용 셀(2026-10-28, 5차). 사용: snap2-writecell <조건> <image>. 설계는 _INTERNAL_NOTES/focus5-1028/design.md 의 E4 와 판정 10.
# 스냅샷터에 쓸 때 드는 비용을 본다. 컨테이너가 끝나면 활성 스냅샷이 지워져 디스크를 측정할 수 없으므로 `ctr images mount --rw` 로 활성 스냅샷을
# 노드(/mnt/snapbench-w/c<PID>, 스냅샷터 루트 밖)에 마운트하고 노드에서 쓴다. 쓰기는 컨테이너 안과 같은 스냅샷터 경로(overlay, dm thin 위 ext4 등)를 지난다.
#   (a) 새 파일: 4KiB 파일 WRITE_FILES(기본 20,000)개를 디렉터리 20개에 나눠 쓰고 끝에 sync 한 번.
#   (b) 덮어쓰기: 이미지 안 가장 큰 .so 파일에 4KiB 를 WRITE_OVERWRITES(기본 1,000)번, 시드 WRITE_SEED(기본 20261028)로 비복원 추출한 4KiB 페이지에
#       덮어쓰고 쓰기마다 fdatasync. 첫 쓰기 시간(파일을 쓰기로 여는 시간 포함, overlayfs 의 copy-up)과 나머지의 중앙값, 최댓값을 따로 남긴다.
# 주 지표는 구간의 스냅샷터 장치(sdd) 쓰기와 읽기 바이트, 풀 사용 블록 증가다(판정 10). 디스크 사용량과 풀 상태는 언팩 뒤, 마운트 직후, (a) 뒤, (b) 뒤,
# 마운트 해제 뒤, 이미지 삭제 뒤의 6시점에 남긴다. 덮어쓰기 위치가 64, 128, 256, 512, 1024KiB 경계로 몇 블록에 걸치는지(chunks_touched_*)도 남긴다.
# 셀이 도중에 끝나도(EXIT, TERM, INT, HUP) 마운트를 풀고 활성 스냅샷과 이미지를 지운다. 성공이면 "ok": true, 실패면 "error" 를 낸다.
set -uo pipefail
COND="$1"; CAND="${COND%%-*}"; IMG="$2"
REF="192.168.1.154:5000/$IMG"; NS=k8s.io; MNT=/var/lib/snaproot; WTB=/mnt/snapbench-w; WT=$WTB/c$$   # 셀마다 다른 경로(마운트 관리자가 이름을 기억한다)
NF="${WRITE_FILES:-20000}"; NW="${WRITE_OVERWRITES:-1000}"; SEED="${WRITE_SEED:-20261028}"
snap2-mode "$COND" 1 >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\",\"detail\":\"$(tr '\n"' ' ' < /tmp/snapmode.out | cut -c1-200)\"}"; exit 1; }
SNAP=$CAND
now() { date +%s.%N; }
SDEV=$(basename "$(readlink -f /dev/disk/by-path/pci-0000:00:03.0-scsi-0:0:3:0)")
dst() { awk -v d="$SDEV" '$3==d{print $4, $6*512, $8, $10*512}' /proc/diskstats; }   # 읽기 요청, 읽기 바이트, 쓰기 요청, 쓰기 바이트
devused() { case "$CAND" in
  zfs) zfs get -Hp -o value used ctrdz ;;
  devmapper) bs=$(dmsetup table containerd-pool | awk '{print $6}'); dmsetup status containerd-pool | awk -v bs="${bs:-128}" '{split($6,a,"/"); print a[1]*bs*512}' ;;
  *) df -B1 --output=used "$MNT" | tail -1 | tr -d ' ' ;; esac; }
tp() { dmsetup status containerd-pool 2>/dev/null | cut -c1-120; }
nsnap() { ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1' | wc -l; }
bgfree() { case "$CAND" in zfs) for i in $(seq 1 300); do [ "$(zpool get -Hp -o value freeing ctrdz 2>/dev/null)" = 0 ] && break; sleep 1; done ;; esac; }
cold() { for m in $(findmnt -rn -o TARGET 2>/dev/null | grep "^$WTB" | sort -r); do ctr -n $NS images unmount --rm "$m" >/dev/null 2>&1 || umount -l "$m" 2>/dev/null; done
  crictl rmi --all >/dev/null 2>&1; ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
  for i in 1 2 3; do ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $NS snapshots --snapshotter $SNAP rm >/dev/null 2>&1; done
  ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1; sync; }
DONE=0
cleanup() { [ "$DONE" = 1 ] && return 0; DONE=1; cold >/dev/null 2>&1; }
trap cleanup EXIT; trap 'cleanup; exit 3' TERM INT HUP
fail() { echo "{\"error\":\"$1\",\"detail\":\"$(echo "${2:-}" | tr '\n"' ' ' | cut -c1-200)\"}"; exit 1; }

cold; left0=$(nsnap); sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2; dub=$(devused)
t0=$(now); ctr -n $NS content fetch --hosts-dir /etc/containerd/certs.d --platform linux/arm64 "$REF" >/dev/null 2>/tmp/wfetch.err; frc=$?; t1=$(now)
[ "$frc" = 0 ] || fail fetch "$(tail -c 200 /tmp/wfetch.err)"
crictl pull "$REF" >/dev/null 2>/tmp/wpull.err; prc=$?; t2=$(now)
[ "$prc" = 0 ] || fail pull "$(tail -c 200 /tmp/wpull.err)"
sync; d0=$(devused); tp0=$(tp); nsu=$(nsnap)
mkdir -p "$WT"
ctr -n $NS images mount --snapshotter $SNAP --rw "$REF" "$WT" >/tmp/wmount.out 2>&1; mrc=$?
[ "$mrc" = 0 ] || fail mount "$(cat /tmp/wmount.out)"
mfs=$(findmnt -n -o FSTYPE "$WT" 2>/dev/null); msrc=$(findmnt -n -o SOURCE "$WT" 2>/dev/null)
sync; d1=$(devused); tp1=$(tp)
SO=$(find "$WT" -xdev -type f -name '*.so*' -printf '%s %p\n' 2>/dev/null | sort -n -k1,1 -k2 | tail -1 | cut -d' ' -f2-)
SOB=$(stat -c %s "$SO" 2>/dev/null || echo 0)
[ "$SOB" -gt 0 ] || fail target "no .so"
# 덮어쓸 페이지 번호(비복원 추출)와 블록 크기별 걸치는 블록 수
python3 - "$SOB" "$NW" "$SEED" > /tmp/wpages.json <<'P'
import json,sys,random
sz,n,seed=int(sys.argv[1]),int(sys.argv[2]),int(sys.argv[3]); pages=random.Random(seed).sample(range(max(sz//4096,1)),n)
print(json.dumps({"pages":pages,"chunks":{str(k):len({p*4096//(k*1024) for p in pages}) for k in (64,128,256,512,1024)}}))
P
# (a) 앞 10초 동안 sdd 쓰기(배경 쓰기가 섞이는지)
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1
read _ _ iw0 iwb0 < <(dst); sleep 10; read _ _ iw1 iwb1 < <(dst)
read ar0 arb0 aw0 awb0 < <(dst); ta0=$(now)
python3 - "$WT/wt" "$NF" <<'P'
import os,sys
d,n=sys.argv[1],int(sys.argv[2]); b=b'\x5a'*4096
for j in range(20): os.makedirs(f"{d}/d{j:02d}",exist_ok=True)
for i in range(n):
    with open(f"{d}/d{i%20:02d}/f{i:05d}","wb") as f: f.write(b)
P
sync; ta1=$(now); sleep 2; read ar1 arb1 aw1 awb1 < <(dst); d2=$(devused); tp2=$(tp)
# (b)
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1
read br0 brb0 bw0 bwb0 < <(dst); tb0=$(now)
python3 - "$SO" /tmp/wpages.json > /tmp/wtimes.json <<'P'
import os,sys,json,time,statistics as st
p=sys.argv[1]; pages=json.load(open(sys.argv[2]))["pages"]; b=b'\xa5'*4096; ts=[]
t=time.monotonic(); fd=os.open(p,os.O_WRONLY); topen=time.monotonic()-t   # overlayfs 는 쓰기로 열 때 파일 전체를 위로 복사한다(copy-up). 첫 쓰기 시간에 넣는다
for pg in pages:
    t=time.monotonic(); os.pwrite(fd,b,pg*4096); os.fdatasync(fd); ts.append(time.monotonic()-t)
os.close(fd); ts[0]+=topen
rest=ts[1:] or [0]
print(json.dumps({"first":round(ts[0],6),"open":round(topen,6),"median":round(st.median(rest),6),"max":round(max(rest),6),"sum":round(sum(ts),3)}))
P
sync; tb1=$(now); sleep 2; read br1 brb1 bw1 bwb1 < <(dst); d3=$(devused); tp3=$(tp)
ctr -n $NS images unmount --rm "$WT" >/tmp/wumount.out 2>&1; urc=$?
bgfree; sync; lm=0; findmnt -n "$WT" >/dev/null 2>&1 && lm=1
lsnap=$(nsnap); d4=$(devused); tp4=$(tp)
DONE=1; cold; bgfree; d5=$(devused); tp5=$(tp); left1=$(nsnap)
ok=false; [ "$urc" = 0 ] && [ "$lm" = 0 ] && ok=true
python3 - <<P
import json
pg=json.load(open("/tmp/wpages.json")); bt=json.load(open("/tmp/wtimes.json"))
print(json.dumps({"ok":$( [ "$ok" = true ] && echo True || echo False ),"cond":"$COND","snapshotter":"$CAND","image":"$IMG","fetch_s":round($t1-$t0,3),"pull_s":round($t2-$t1,3),
 "mount_rc":$mrc,"unmount_rc":$urc,"mount_fstype":"$mfs","mount_source":"$msrc","so_path":"${SO#$WT}","so_bytes":$SOB,
 **{f"chunks_touched_{k}":v for k,v in pg["chunks"].items()},
 "a_files":$NF,"a_s":round($ta1-$ta0,3),"a_sdd_write_bytes":$awb1-$awb0,"a_sdd_writes":$aw1-$aw0,"a_sdd_read_bytes":$arb1-$arb0,
 "b_n":$NW,"b_seed":$SEED,"b_s":round($tb1-$tb0,3),"b_first_s":bt["first"],"b_open_s":bt["open"],"b_median_s":bt["median"],"b_max_s":bt["max"],
 "b_sdd_write_bytes":$bwb1-$bwb0,"b_sdd_writes":$bw1-$bw0,"b_sdd_read_bytes":$brb1-$brb0,
 "idle_write_bytes_10s":$iwb1-$iwb0,
 "disk_bytes_unpacked":$d0-$dub,"disk_bytes_mounted":$d1-$dub,"disk_bytes_after_a":$d2-$dub,"disk_bytes_after_b":$d3-$dub,"disk_bytes_unmounted":$d4-$dub,"disk_bytes_deleted":$d5-$dub,
 "thinpool_unpacked":"$tp0","thinpool_mounted":"$tp1","thinpool_after_a":"$tp2","thinpool_after_b":"$tp3","thinpool_unmounted":"$tp4","thinpool_deleted":"$tp5",
 "leftover_snapshots":$lsnap-$nsu,"snapshots_unpacked":$nsu,"leftover_mount":$lm,"snapshots_before":$left0,"snapshots_after_cold":$left1,
 "kernel":"$(uname -r)","containerd":"$(containerd --version | awk '{print $3}')"}))
P
