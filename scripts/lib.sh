#!/usr/bin/env bash
# Shared helpers for the evidence scripts.
set -euo pipefail

NS="${NS:-demo}"
EVIDENCE_DIR="${EVIDENCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/evidence}"
mkdir -p "$EVIDENCE_DIR"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Pod spec override that satisfies the namespace's "restricted" Pod Security level.
# $1 = pod/container name (must match `kubectl run` name so the override merges), $2 = shell command.
pod_overrides() {
  cat <<JSON
{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},
"containers":[{"name":"$1","image":"docker.io/library/busybox:1.37.0","command":["sh","-c","$2"],
"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},
"resources":{"requests":{"cpu":"50m","memory":"16Mi"},"limits":{"cpu":"500m","memory":"64Mi"}}}]}}
JSON
}
