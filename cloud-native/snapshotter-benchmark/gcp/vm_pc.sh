#!/usr/bin/env bash
# GCP amd64 페이지 캐시 측정의 VM 쪽 진행(2026-10-23, 페이지 캐시와 Apptainer). root 로 실행한다. 시작 스크립트(vm_startup.sh)가 systemd-run 으로 부른다.
# 사용: vm_pc.sh all | setup | req2 | req3
#   setup: 런타임(node_runtime_amd64.sh: containerd 2.4.1, runc 1.5.2, crictl 1.37.0, erofs-utils 1.9.4), 스냅샷터 도구(xfsprogs, gdisk,
#          thin-provisioning-tools), Apptainer(GitHub 릴리스 deb, apptainer-suid 포함), 작업 디스크(device-name scratch) 마운트, docker.io 미러.
#   req2:  요청 2. 조건마다 snap2-disk-gcp 로 cache2 디스크를 만들고 이미지를 받은 뒤(3번까지 다시 시도) snap2-pccheck-gcp 를 REPS 번.
#          조건마다 받은 이미지의 인덱스와 amd64 매니페스트 다이제스트, 읽는 파일 목록의 sha256 을 남긴다.
#   req3:  요청 3. cache2 를 ext4 로 다시 만들고 SIF 를 docker:// 에서 바로 만든다(빌드 시간 상한 SIF_BUILD_S). 모드마다 apptainer-pc 를 REPS 번.
#   all:   setup, req2, req3(상한 5400초, 실패해도 요청 2 결과는 이미 버킷에 있다), 마지막 업로드, DONE, VM 스스로 삭제.
# 결과는 /root/pc 에 쓰고 셀이 끝날 때마다 버킷(GS, 메타데이터 gs)의 out/ 으로 올린다(판정 G5: 셀마다 VM 밖으로).
set -uo pipefail
export PATH="$PATH:/snap/bin:/usr/local/bin:/usr/local/sbin"
OUT=/root/pc; mkdir -p "$OUT"
MD=http://metadata.google.internal/computeMetadata/v1/instance
md() { curl -fs -H 'Metadata-Flavor: Google' "$MD/$1"; }
GS="${GS:-$(md attributes/gs)}"
CONDS="${CONDS:-overlayfs erofs blockfile devmapper}"; REPS="${REPS:-3}"; APT_MODES="${APT_MODES:-suid-shared suid-noshared userns}"
IMG="${IMG:-cuda:13.3.1-cudnn-devel}"; APPT_V="${APPT_V:-1.5.4}"; SIF_BUILD_S="${SIF_BUILD_S:-2700}"
case "$IMG" in
  cuda:13.3.1-cudnn-devel) REF=docker.io/nvidia/cuda:13.3.1-cudnn-devel-ubuntu24.04; DREF=docker://nvidia/cuda:13.3.1-cudnn-devel-ubuntu24.04 ;;
  nginx:alpine) REF=docker.io/library/nginx:alpine; DREF=docker://library/nginx:alpine ;;
  *) echo "이미지 오류 $IMG"; exit 2 ;;
esac
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; up "$OUT/progress.log"; }
up() { local f="$1" i; for i in 1 2 3; do gcloud storage cp -q "$f" "$GS/out/${f#$OUT/}" >/dev/null 2>&1 && return 0; sleep 10; done; echo "업로드 실패 $f" >> "$OUT/upload.err"; }
rt() { local n="$1" s="$2" i; shift 2; for i in $(seq 1 "$n"); do "$@" && return 0; [ "$i" -lt "$n" ] && sleep "$s"; done; return 1; }
# 읽는 파일 목록(경로 순 1GiB 규칙, snap2-pccheck 의 RD 와 같은 목록). 컨테이너 안에서 정렬한다
LIST='C=$(readlink -f /usr/local/cuda 2>/dev/null); if [ -d "$C/targets" ]; then find "$C/targets" -type f -name "*.so*" -printf "%s %p\n" | sort -k2 | awk "{s+=\$1; print \$2; if (s>=1073741824) exit}"; else find /usr/lib -type f | sort; fi'
lsum() { python3 -c 'import sys,hashlib;b=sys.stdin.buffer.read();print("%s %d" % (hashlib.sha256(b).hexdigest(), b.count(b"\n")))'; }

do_setup() {
  export DEBIAN_FRONTEND=noninteractive
  d=/dev/disk/by-id/google-scratch; blkid "$d" >/dev/null 2>&1 || mkfs.ext4 -q -L containerd "$d"
  mkdir -p /var/lib/containerd; mountpoint -q /var/lib/containerd || mount -o noatime "$d" /var/lib/containerd
  bash /tmp/pc/node_runtime_amd64.sh > "$OUT/runtime.log" 2>&1 || { log "런타임 설치 실패 $(tail -c 300 "$OUT/runtime.log" | tr '\n' ' ')"; return 1; }
  apt-get install -y -qq xfsprogs gdisk thin-provisioning-tools fuse3 squashfuse >/dev/null 2>"$OUT/apt.err" || log "경고: 보조 패키지 일부 실패 $(tail -c 200 "$OUT/apt.err")"
  for p in apptainer apptainer-suid; do
    rt 3 10 curl -fsSL -o "/tmp/${p}_${APPT_V}_amd64.deb" "https://github.com/apptainer/apptainer/releases/download/v${APPT_V}/${p}_${APPT_V}_amd64.deb" \
      || { log "Apptainer 받기 실패 $p"; return 1; }
  done
  apt-get install -y -qq "/tmp/apptainer_${APPT_V}_amd64.deb" "/tmp/apptainer-suid_${APPT_V}_amd64.deb" >/dev/null 2>>"$OUT/apt.err" || log "경고: Apptainer 설치 실패(요청 3 은 실패로 남는다)"
  id pc >/dev/null 2>&1 || useradd -m -s /bin/bash pc
  # Ubuntu 24.04 는 비특권 user namespace 를 AppArmor 로 막는다. Apptainer deb 의 프로필을 다시 읽힌다(userns 모드)
  [ -f /etc/apparmor.d/apptainer ] && apparmor_parser -r /etc/apparmor.d/apptainer >/dev/null 2>&1
  [ "${USERNS_SYSCTL0:-0}" = 1 ] && sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 >/dev/null
  # docker.io 는 mirror.gcr.io 를 먼저 묻고 없으면 Docker Hub 로 간다(내용은 다이제스트로 검증되므로 같다)
  mkdir -p /etc/containerd/certs.d/docker.io
  printf 'server = "https://registry-1.docker.io"\n[host."https://mirror.gcr.io"]\n  capabilities = ["pull", "resolve"]\n' > /etc/containerd/certs.d/docker.io/hosts.toml
  for s in snap2-disk-gcp snap2-mode-gcp snap2-pccheck-gcp apptainer-pc; do install -m 0755 "/tmp/pc/$s.sh" "/usr/local/bin/$s"; done
  mkdir -p /var/lib/containerd/apptmp
  { echo "machine $(md machine-type | awk -F/ '{print $NF}'), zone $(md zone | awk -F/ '{print $NF}'), kernel $(uname -r), $(nproc) cpu, $(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo) MiB"
    containerd --version; runc --version | head -1; crictl --version; mkfs.erofs --version 2>&1 | head -1; apptainer --version
    grep -E '^(allow setuid|shared loop devices|max loop devices) ' /etc/apptainer/apptainer.conf
    sysctl kernel.apparmor_restrict_unprivileged_userns 2>/dev/null; ls /etc/apparmor.d/ | grep -i apptainer; echo "loops before: $(losetup -a | wc -l)"; lsblk -dno NAME,SIZE,MODEL; ls -l /dev/disk/by-id/ | grep google-; } > "$OUT/env.txt" 2>&1
  up "$OUT/env.txt"; up "$OUT/runtime.log"
  log "setup 끝: $(tr '\n' ';' < "$OUT/env.txt" | cut -c1-500)"
}

do_req2() {
  log "== 요청 2: 조건 [$CONDS] x $REPS, 이미지 $REF"
  for cond in $CONDS; do
    r=$(snap2-disk-gcp "$cond" 2>&1 | tail -1); log "  $cond 디스크: $r"
    case "$r" in *"snap-disk: ok"*) ;; *) log "  $cond 디스크 준비 실패, 건너뜀"; continue ;; esac
    snap2-mode-gcp "$cond" > "$OUT/mode-$cond.txt" 2>&1 || { log "  $cond 모드 실패 $(tail -c 200 "$OUT/mode-$cond.txt")"; continue; }
    t0=$(date +%s); rt 3 30 crictl pull "$REF" > "$OUT/pull-$cond.txt" 2>&1 || { log "  $cond pull 3번 실패 $(tail -c 200 "$OUT/pull-$cond.txt")"; continue; }
    idx=$(ctr -n k8s.io images ls 2>/dev/null | awk -v r="$REF" '$1==r{print $3}')
    amd=$(ctr -n k8s.io content get "$idx" 2>/dev/null | python3 -c 'import json,sys
d=json.load(sys.stdin); m=[x["digest"] for x in d.get("manifests",[]) if x.get("platform",{}).get("architecture")=="amd64"]; print(m[0] if m else "single-manifest")' 2>/dev/null)
    echo "{\"cond\":\"$cond\",\"ref\":\"$REF\",\"index_digest\":\"$idx\",\"amd64_manifest\":\"$amd\",\"pull_s\":$(( $(date +%s) - t0 ))}" > "$OUT/image-$cond.json"; up "$OUT/image-$cond.json"
    log "  $cond 이미지 index=$idx amd64=$amd"
    for k in $(seq 1 "$REPS"); do
      f="$OUT/pc/$cond-r$k.json"; mkdir -p "$OUT/pc"
      timeout 1800 snap2-pccheck-gcp "$cond" "$IMG" | tail -1 > "$f"; up "$f"
      log "  $cond r$k $(python3 -c 'import json,sys
d=json.load(open(sys.argv[1])); a=d.get("first_read_kb"); b=d.get("second_read_kb"); n=d.get("read_bytes_a") or 0
print({"read_bytes_a":n,"first_x":round(a*1024/n,3) if n and a is not None else None,"second_x":round(b*1024/n,3) if n and b is not None else None,"dev_read_a":d.get("dev_read_a"),"loops":d.get("loops_running"),"err":(d.get("err") or d.get("error") or "")[-120:]})' "$f" 2>&1 | tail -1 | cut -c1-300)"
    done
    ctr -n k8s.io run --rm --snapshotter "${cond%%-*}" "$REF" rl sh -c "$LIST" 2>/dev/null > "$OUT/readlist-$cond.txt"
    echo "$cond $(lsum < "$OUT/readlist-$cond.txt")" >> "$OUT/readset.txt"; up "$OUT/readset.txt"
  done
  log "== 요청 2 끝"
}

do_req3() {
  command -v apptainer >/dev/null || { log "요청 3: apptainer 없음, 건너뜀"; return 1; }
  log "== 요청 3: Apptainer [$APT_MODES] x $REPS, $DREF"
  r=$(snap2-disk-gcp overlayfs 2>&1 | tail -1); log "  SIF 디스크(cache2, ext4): $r"
  case "$r" in *"snap-disk: ok"*) ;; *) log "  SIF 디스크 준비 실패"; return 1 ;; esac
  A=/var/lib/containerd/apptmp; SIF=/var/lib/snaproot/img.sif; mkdir -p "$A"
  t1=$(date +%s); APPTAINER_TMPDIR=$A APPTAINER_CACHEDIR=$A/cache timeout "$SIF_BUILD_S" apptainer build --force "$SIF" "$DREF" > "$OUT/sif-build.log" 2>&1 \
    || { log "  SIF 빌드 실패(rc=$?) $(tail -c 300 "$OUT/sif-build.log" | tr '\n' ' ')"; up "$OUT/sif-build.log"; return 1; }
  t2=$(date +%s); chmod 0644 "$SIF"; rm -rf "$A/cache"; up "$OUT/sif-build.log"
  apptainer sif list "$SIF" > "$OUT/sif-list.txt" 2>&1; up "$OUT/sif-list.txt"
  apptainer exec "$SIF" sh -c "$LIST" 2>/dev/null > "$OUT/readlist-apptainer.txt"; echo "apptainer $(lsum < "$OUT/readlist-apptainer.txt")" >> "$OUT/readset.txt"; up "$OUT/readset.txt"
  log "  SIF $(du -b "$SIF" | cut -f1) 바이트, 빌드 $((t2-t1))초"
  for m in $APT_MODES; do for k in $(seq 1 "$REPS"); do
    f="$OUT/apptainer/$m-r$k.json"; mkdir -p "$OUT/apptainer"
    timeout 1200 apptainer-pc "$m" "$SIF" | tail -1 > "$f"; up "$f"
    log "  $m r$k $(python3 -c 'import json,sys
d=json.load(open(sys.argv[1])); a=d.get("first_read_kb"); b=d.get("second_read_kb"); n=d.get("read_bytes_a") or 0
print({"read_bytes_a":n,"first_x":round(a*1024/n,3) if n and a is not None else None,"second_x":round(b*1024/n,3) if n and b is not None else None,"loops":d.get("loops_running"),"dio":d.get("loops_dio_on"),"sqf":d.get("squashfuse_procs"),"err":(d.get("err") or d.get("error") or "")[-120:]})' "$f" 2>&1 | tail -1 | cut -c1-300)"
  done; done
  log "== 요청 3 끝"
}

case "${1:-}" in
  setup) do_setup ;;
  req2) do_req2 ;;
  req3) do_req3 ;;
  all)
    st=ok
    if do_setup; then
      do_req2
      timeout 5400 bash "$0" req3; rc=$?; [ "$rc" = 0 ] || { log "요청 3 rc=$rc(124 면 5400초 상한)"; st=req3-failed; }
    else st=setup-failed; fi
    for f in "$OUT"/*.txt "$OUT"/*.log; do [ -f "$f" ] && up "$f"; done
    echo "$st $(date '+%m-%d %H:%M:%S')" > "$OUT/DONE"; up "$OUT/DONE"
    log "끝($st). VM 을 스스로 지운다"
    gcloud compute instances delete "$(md name)" --zone "$(md zone | awk -F/ '{print $NF}')" --quiet >> "$OUT/selfdelete.log" 2>&1 ;;
  *) echo "사용: vm_pc.sh all|setup|req2|req3"; exit 2 ;;
esac
