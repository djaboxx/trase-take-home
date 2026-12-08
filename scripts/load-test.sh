#!/usr/bin/env bash
# Generates in-cluster HTTP load, samples HPA/pods/availability every INTERVAL seconds,
# then removes the load and keeps sampling until replicas return to the minimum.
# Each generator pod is capped at 500m CPU, so several are needed to push nginx past the HPA target.
# Usage: LOAD_SECONDS=240 WORKERS=16 GENERATORS=4 scripts/load-test.sh
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

LOAD_SECONDS="${LOAD_SECONDS:-240}"
WORKERS="${WORKERS:-16}"
GENERATORS="${GENERATORS:-4}"
INTERVAL="${INTERVAL:-15}"
MAX_COOLDOWN="${MAX_COOLDOWN:-600}"
OUT="$EVIDENCE_DIR/load-test.tsv"

min_replicas=$(kubectl -n "$NS" get hpa demo-app -o jsonpath='{.spec.minReplicas}')
printf 'time_utc\tphase\telapsed_s\tcpu_current\tcpu_target\tready_replicas\tdesired\tprobe_http\n' | tee "$OUT"

# Availability probe: runs from a pod allowed by the NetworkPolicy, through the Service.
probe_http() {
  kubectl -n "$NS" exec load-probe -- wget -T 3 -q -O /dev/null http://demo-app 2>/dev/null && echo 200 || echo FAIL
}

sample() { # $1=phase
  local hpa cur tgt ready des
  hpa=$(kubectl -n "$NS" get hpa demo-app -o json)
  cur=$(jq -r '.status.currentMetrics[0].resource.current.averageUtilization // "n/a"' <<<"$hpa")
  tgt=$(jq -r '.spec.metrics[0].resource.target.averageUtilization' <<<"$hpa")
  ready=$(kubectl -n "$NS" get deploy demo-app -o jsonpath='{.status.readyReplicas}')
  des=$(jq -r '.status.desiredReplicas' <<<"$hpa")
  printf '%s\t%s\t%s\t%s%%\t%s%%\t%s\t%s\t%s\n' "$(ts)" "$1" "$(( $(date +%s) - T0 ))" "$cur" "$tgt" "${ready:-0}" "$des" "$(probe_http)" | tee -a "$OUT"
}

cleanup() { kubectl -n "$NS" delete pod load-probe $(seq -f "load-gen-%g" "$GENERATORS") --ignore-not-found --wait=false >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup; sleep 2

create_pod load-probe demo-app 'sleep 3600'
kubectl -n "$NS" wait --for=condition=Ready pod/load-probe --timeout=90s >/dev/null

T0=$(date +%s)
sample baseline

loops=""; for _ in $(seq "$WORKERS"); do loops="$loops (while true; do wget -q -O /dev/null http://demo-app; done) &"; done
for g in $(seq "$GENERATORS"); do create_pod "load-gen-$g" demo-app "$loops wait"; done

while (( $(date +%s) - T0 < LOAD_SECONDS )); do sleep "$INTERVAL"; sample load; done

kubectl -n "$NS" delete pod $(seq -f "load-gen-%g" "$GENERATORS") --wait=false >/dev/null
T_STOP=$(date +%s)
while (( $(date +%s) - T_STOP < MAX_COOLDOWN )); do
  sleep "$INTERVAL"; sample cooldown
  [[ "$(kubectl -n "$NS" get deploy demo-app -o jsonpath='{.status.replicas}')" == "$min_replicas" ]] && break
done

kubectl -n "$NS" describe hpa demo-app | sed -n '/Events:/,$p' | tee "$EVIDENCE_DIR/hpa-events.txt"
