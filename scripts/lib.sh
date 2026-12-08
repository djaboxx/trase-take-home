#!/usr/bin/env bash
# Shared helpers for the evidence scripts.
set -euo pipefail
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

NS="${NS:-demo}"
EVIDENCE_DIR="${EVIDENCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/evidence}"
mkdir -p "$EVIDENCE_DIR"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Creates a Pod that satisfies the namespace's "restricted" Pod Security level from a full manifest.
# A manifest (not `kubectl run --overrides`) is used on purpose: older kubectl clients drop fields they
# do not know (e.g. seccompProfile, added in 1.19), which makes Pod Security reject the pod.
# $1 = pod name, $2 = value of the access label, $3 = shell command run in the container.
create_pod() {
  jq -n --arg name "$1" --arg access "$2" --arg cmd "$3" '{
    apiVersion: "v1", kind: "Pod",
    metadata: {name: $name, labels: {access: $access}},
    spec: {
      restartPolicy: "Never",
      securityContext: {runAsNonRoot: true, runAsUser: 1000, seccompProfile: {type: "RuntimeDefault"}},
      containers: [{
        name: $name, image: "docker.io/library/busybox:1.37.0", command: ["sh", "-c", $cmd],
        securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}},
        resources: {requests: {cpu: "50m", memory: "16Mi"}, limits: {cpu: "500m", memory: "64Mi"}}
      }]
    }}' | kubectl -n "$NS" create -f - >/dev/null
}
