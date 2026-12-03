#!/usr/bin/env bash
# Apptainer 페이지 캐시 확인(2026-10-23, HPSF 요청 3, README 밖 부록). 사용: apptainer-pc <모드> <sif>
#   모드: suid-shared(SUID, shared loop devices = yes), suid-noshared(SUID, = no), userns(비SUID, --userns 로 squashfuse)
#   SUID 두 모드는 allow setuid-mount squashfs = yes 로 둔다. 기본값(iflimited)이면 SUID 에서도 squashfuse 로 SIF 를 띄워 loop 장치를 쓰지 않는다
#   (10-23 2차 리허설에서 SUID 두 모드 모두 loop 증가 0, squashfuse 2개였다). userns 모드는 기본값 iflimited 로 되돌린다.
# snap2-pccheck-gcp 와 같은 방법이다. 같은 SIF 로 인스턴스 2개(pcA, pcB)를 차례로 띄우고 CUDA 라이브러리(.so, 경로 순 1GiB)를 읽힌다.
# A 는 B 가 읽는 동안 실행 중이다. 읽기마다 노드 Cached 증가, SIF 가 있는 디스크(device-name cache2)에서 실제로 읽은 바이트, idle 대조,
# pgsteal 과 pswpout 증가를 남긴다. 인스턴스는 일반 사용자 pc 로 띄운다(root 는 SUID 경로를 타지 않는다).
# 인스턴스가 떠 있는 동안 loop 장치 수, direct I/O 가 켜진 loop 수, squashfuse 프로세스 수, fuse 마운트 수와 옵션(direct_io, kernel_cache 등)을
# 남겨 실제 경로를 확인한다. 모드마다 apptainer --version 과 설정 줄(allow setuid, shared loop devices)도 남긴다(판정 G4).
# 분류는 (두 번째 읽기 증가 / 첫 읽기 증가)가 0 이면 S, 1 이면 N1, 2 이면 N2 이고 첫 읽기 배수는 따로 본다(판독에서 계산).
set -uo pipefail
MODE="$1"; SIF="$2"; U=pc; CONF=/etc/apptainer/apptainer.conf
cd /tmp   # 10-23 1차 리허설: /root 에서 sudo -u pc 로 띄우면 작업 디렉터리 권한 오류로 starter 가 실패했다
case "$MODE" in
  suid-shared) SH=yes; SM=yes; FL="" ;;
  suid-noshared) SH=no; SM=yes; FL="" ;;
  userns) SH=no; SM=iflimited; FL="--userns" ;;
  *) echo '{"error":"mode"}'; exit 1 ;;
esac
sed -i -E "s/^shared loop devices = .*/shared loop devices = $SH/" "$CONF"
grep -q "^shared loop devices = $SH$" "$CONF" || { echo '{"error":"conf"}'; exit 1; }
if grep -q '^allow setuid-mount squashfs = ' "$CONF"; then sed -i -E "s/^allow setuid-mount squashfs = .*/allow setuid-mount squashfs = $SM/" "$CONF"; else echo "allow setuid-mount squashfs = $SM" >> "$CONF"; fi
cached() { awk '/^Cached:/{print $2}' /proc/meminfo; }
SDEV=$(basename "$(readlink -f /dev/disk/by-id/google-cache2)")
devrd() { awk -v d="$SDEV" '$3==d{print $6*512}' /proc/diskstats; }
vmst() { awk '$1 ~ /^pgsteal_/ {s+=$2} $1=="pswpout"{w=$2} END{print s+0, w+0}' /proc/vmstat; }
ap() { sudo -u "$U" -H apptainer "$@"; }
clean() { for c in pcA pcB; do ap instance stop "$c" >/dev/null 2>&1; done; ap instance stop --all >/dev/null 2>&1; pkill -9 -u "$U" -f squashfuse >/dev/null 2>&1; sleep 1; }
RD='C=$(readlink -f /usr/local/cuda 2>/dev/null); if [ -d "$C/targets" ]; then find "$C/targets" -type f -name "*.so*" -printf "%s %p\n" | sort -k2 | awk "{s+=\$1; print \$2; if (s>=1073741824) exit}" | xargs cat | wc -c; else find /usr/lib -type f -print0 | xargs -0 cat | wc -c; fi'
: > /tmp/ap.err
clean
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
c0=$(cached); read v0s v0w < <(vmst)
ap instance start $FL "$SIF" pcA >/dev/null 2>>/tmp/ap.err; sleep 2; cs0=$(cached); sleep 10; ci0=$(cached)
r0=$(devrd); ta0=$(date +%s.%N); bA=$(ap exec $FL instance://pcA sh -c "$RD" </dev/null 2>>/tmp/ap.err | tail -1); ta1=$(date +%s.%N); r1=$(devrd)
sync; sleep 1; c1=$(cached)
ap instance start $FL "$SIF" pcB >/dev/null 2>>/tmp/ap.err; sleep 2; cs1=$(cached)
nloop=$(losetup -a 2>/dev/null | wc -l); ndio=$(losetup -l -n -O DIO 2>/dev/null | grep -c 1 || true)
nsqf=$(pgrep -c -f squashfuse || true); nfuse=$(grep -c ' fuse' /proc/mounts || true)
# squashfuse 마운트는 컨테이너 마운트 네임스페이스에만 보이므로 squashfuse 프로세스의 mounts 에서 읽는다
fopt=$(for p in $(pgrep -f squashfuse); do awk '$3 ~ /^fuse\./ {print $3" "$4}' /proc/$p/mounts 2>/dev/null; done | sort -u | tr '\n' ';' | tr -d '"' | cut -c1-600)
lop=$(losetup -l -n -O NAME,BACK-FILE,DIO,RO 2>/dev/null | grep -v /var/lib/snapd/ | tr -s ' ' | tr '\n' ';' | cut -c1-400)
ver=$(apptainer --version 2>/dev/null); cfg=$(grep -E '^(allow setuid|allow setuid-mount squashfs|shared loop devices|max loop devices) ' "$CONF" | tr '\n' ';')
r2=$(devrd); tb0=$(date +%s.%N); bB=$(ap exec $FL instance://pcB sh -c "$RD" </dev/null 2>>/tmp/ap.err | tail -1); tb1=$(date +%s.%N); r3=$(devrd)
sync; sleep 1; c2=$(cached); read v2s v2w < <(vmst)
clean
python3 - <<P
import json
print(json.dumps({"cond":"apptainer-$MODE","shared_loop":"$SH","flags":"$FL","sif":"$SIF","idle_kb":$ci0-$cs0,"read_s_a":round($ta1-$ta0,3),"read_s_b":round($tb1-$tb0,3),
 "dev_read_a":$r1-$r0,"dev_read_b":$r3-$r2,"loops_running":$nloop,"loops_dio_on":$ndio,"squashfuse_procs":$nsqf,"fuse_mounts":$nfuse,"fuse_opts":"$fopt","loops_detail":"$lop","apptainer":"$ver","conf":"$cfg","kernel":"$(uname -r)",
 "pgsteal_delta":$v2s-$v0s,"pswpout_delta":$v2w-$v0w,"read_bytes_a":int("${bA:-0}" or 0),"read_bytes_b":int("${bB:-0}" or 0),
 "cached_kb":[$c0,$cs0,$c1,$cs1,$c2],"first_read_kb":$c1-$cs0,"second_read_kb":$c2-$cs1,"first_total_kb":$c1-$c0,"second_total_kb":$c2-$c1,
 "err":open("/tmp/ap.err").read()[-300:]}))
P
