#!/usr/bin/env bash
# One allowed and one denied request against the demo Service. Output is also saved to evidence/.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
OUT="$EVIDENCE_DIR/netpol-test.txt"

probe() { # $1=name $2=access-label
  kubectl -n "$NS" delete pod "$1" --ignore-not-found --wait=true >/dev/null
  kubectl -n "$NS" run "$1" --rm -i --restart=Never --quiet --labels="access=$2" \
    --overrides="$(pod_overrides "$1" 'wget -T 5 -q -O /dev/null http://demo-app && echo HTTP_OK || echo HTTP_BLOCKED')" \
    --image=docker.io/library/busybox:1.37.0 2>&1 | grep -E 'HTTP_(OK|BLOCKED)' || echo "NO_RESULT"
}

{
  echo "# NetworkPolicy test  $(ts)"
  kubectl -n "$NS" get networkpolicy
  echo "--- allowed: client labelled access=demo-app"
  echo "result: $(probe client-allowed demo-app)   (expected HTTP_OK)"
  echo "--- denied: client without the label"
  echo "result: $(probe client-denied none)   (expected HTTP_BLOCKED)"
  echo "(NO_RESULT means the test pod did not run; it is not evidence of enforcement)"
} | tee "$OUT"
