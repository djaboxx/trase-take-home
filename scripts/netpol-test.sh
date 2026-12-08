#!/usr/bin/env bash
# One allowed and one denied request against the demo Service. Output is also saved to evidence/.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
OUT="$EVIDENCE_DIR/netpol-test.txt"

probe() { # $1=name $2=access-label
  kubectl -n "$NS" delete pod "$1" --ignore-not-found --wait=true >/dev/null
  create_pod "$1" "$2" 'wget -T 5 -q -O /dev/null http://demo-app && echo HTTP_OK || echo HTTP_BLOCKED'
  local phase=""
  for _ in $(seq 60); do
    phase=$(kubectl -n "$NS" get pod "$1" -o jsonpath='{.status.phase}')
    [[ "$phase" == Succeeded || "$phase" == Failed ]] && break
    sleep 2
  done
  kubectl -n "$NS" logs "$1" 2>/dev/null | grep -E 'HTTP_(OK|BLOCKED)' || echo "NO_RESULT"
  kubectl -n "$NS" delete pod "$1" --ignore-not-found --wait=false >/dev/null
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
