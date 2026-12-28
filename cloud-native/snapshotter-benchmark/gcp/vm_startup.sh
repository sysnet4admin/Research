#!/bin/bash
# GCP VM 시작 스크립트(2026-10-23, 페이지 캐시와 Apptainer). run_gcp_snapbench.sh 가 메타데이터 startup-script 로 넣는다.
# 메타데이터(gs, conds, reps, modes, img, appt_v)를 읽고 버킷의 scripts/ 를 받아 vm_pc.sh all 을 systemd-run 으로 띄운다.
# 재부팅되면 다시 돌지 않는다(/root/pc/STARTED). 측정이 끝나면 vm_pc.sh 가 VM 을 지운다.
MD=http://metadata.google.internal/computeMetadata/v1/instance/attributes
md() { curl -fs -H 'Metadata-Flavor: Google' "$MD/$1"; }
export PATH="$PATH:/snap/bin:/usr/local/bin"
[ -f /root/pc/STARTED ] && exit 0
mkdir -p /root/pc /tmp/pc; date > /root/pc/STARTED
GS=$(md gs); CONDS=$(md conds); REPS=$(md reps); APT_MODES=$(md modes); IMG=$(md img); APPT_V=$(md appt_v)
for i in 1 2 3 4 5; do gcloud storage cp -q "$GS/scripts/*" /tmp/pc/ >/dev/null 2>&1 && break; sleep 15; done
systemd-run --unit=snapbench-pc --no-block \
  --setenv=GS="$GS" --setenv=CONDS="$CONDS" --setenv=REPS="$REPS" --setenv=APT_MODES="$APT_MODES" --setenv=IMG="$IMG" --setenv=APPT_V="$APPT_V" \
  --setenv=PATH="$PATH" bash -c 'bash /tmp/pc/vm_pc.sh all > /root/pc/driver.log 2>&1'
