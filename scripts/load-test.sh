#!/usr/bin/env bash
# Generates in-cluster HTTP load, samples HPA/pods/availability every INTERVAL seconds,
# then removes the load and keeps sampling until replicas return to the minimum.
# Usage: LOAD_SECONDS=240 WORKERS=16 scripts/load-test.sh
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

LOAD_SECONDS="${LOAD_SECONDS:-240}"
WORKERS="${WORKERS:-16}"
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

cleanup() { kubectl -n "$NS" delete pod load-gen load-probe --ignore-not-found --wait=false >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup; sleep 2

kubectl -n "$NS" run load-probe --labels=access=demo-app --restart=Never \
  --overrides="$(pod_overrides load-probe 'sleep 3600')" --image=docker.io/library/busybox:1.37.0 >/dev/null
kubectl -n "$NS" wait --for=condition=Ready pod/load-probe --timeout=90s >/dev/null

T0=$(date +%s)
sample baseline

loops=""; for _ in $(seq "$WORKERS"); do loops="$loops (while true; do wget -q -O /dev/null http://demo-app; done) &"; done
kubectl -n "$NS" run load-gen --labels=access=demo-app --restart=Never \
  --overrides="$(pod_overrides load-gen "$loops wait")" --image=docker.io/library/busybox:1.37.0 >/dev/null

while (( $(date +%s) - T0 < LOAD_SECONDS )); do sleep "$INTERVAL"; sample load; done

kubectl -n "$NS" delete pod load-gen --wait=false >/dev/null
T_STOP=$(date +%s)
while (( $(date +%s) - T_STOP < MAX_COOLDOWN )); do
  sleep "$INTERVAL"; sample cooldown
  [[ "$(kubectl -n "$NS" get deploy demo-app -o jsonpath='{.status.replicas}')" == "$min_replicas" ]] && break
done

kubectl -n "$NS" describe hpa demo-app | sed -n '/Events:/,$p' | tee "$EVIDENCE_DIR/hpa-events.txt"
