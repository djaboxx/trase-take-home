#!/usr/bin/env bash
# Snapshot cluster, Argo CD sync state, running commit/image and basic health into evidence/.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
set +e # keep capturing when one command fails (e.g. metrics API down); the failure is itself evidence
OUT="$EVIDENCE_DIR/state-$(date -u +%Y%m%dT%H%M%SZ).txt"
{
  echo "# captured $(ts)"
  echo "## nodes";            kubectl get nodes -o wide
  echo "## argocd apps";      kubectl -n argocd get applications.argoproj.io -o wide
  echo "## synced commit";    kubectl -n argocd get application demo-app -o jsonpath='{.status.sync.revision}{"\n"}'
  echo "## running image";    kubectl -n "$NS" get deploy demo-app -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
  echo "## config-version";   kubectl -n "$NS" get deploy demo-app -o jsonpath='{.spec.template.metadata.annotations.config-version}{"\n"}'
  echo "## workload";         kubectl -n "$NS" get deploy,pod,svc,hpa,pdb,networkpolicy -o wide
  echo "## top";              kubectl top nodes; kubectl -n "$NS" top pods
  echo "## metrics API";      kubectl get apiservice v1beta1.metrics.k8s.io
  echo "## warning events";   kubectl get events -A --field-selector type=Warning --sort-by=.lastTimestamp | tail -20
  echo "## app logs";         kubectl -n "$NS" logs -l app.kubernetes.io/name=demo-app --tail=10 --prefix
} 2>&1 | tee "$OUT"
