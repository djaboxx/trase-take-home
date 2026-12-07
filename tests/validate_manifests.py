#!/usr/bin/env python3
"""Static checks for the GitOps manifests (requires PyYAML).

Run: python3 tests/validate_manifests.py
"""
import pathlib
import sys

import yaml

APP_DIR = pathlib.Path(__file__).resolve().parent.parent / "gitops/workloads/demo-app"
failures = []


def check(cond, msg):
    if not cond:
        failures.append(msg)


docs = []
for f in sorted(APP_DIR.glob("*.yaml")):
    if f.name == "kustomization.yaml":
        continue
    for d in yaml.safe_load_all(f.read_text()):
        if d:
            docs.append((f.name, d))

kust = yaml.safe_load((APP_DIR / "kustomization.yaml").read_text())
listed = set(kust["resources"])
on_disk = {f.name for f in APP_DIR.glob("*.yaml") if f.name != "kustomization.yaml"}
check(listed == on_disk, f"kustomization resources {sorted(listed)} != files {sorted(on_disk)}")

by_kind = {}
for _, d in docs:
    by_kind.setdefault(d["kind"], []).append(d)
for kind in ["Deployment", "Service", "HorizontalPodAutoscaler", "NetworkPolicy", "ServiceAccount", "Namespace"]:
    check(kind in by_kind, f"missing {kind}")

dep = by_kind["Deployment"][0]
check("replicas" not in dep["spec"], "Deployment must not set replicas (HPA owns it)")
pod = dep["spec"]["template"]["spec"]
c = pod["containers"][0]
check("@sha256:" in c["image"], "image must be pinned by digest")
check(":latest" not in c["image"], "image must not use :latest")
check("readinessProbe" in c and "livenessProbe" in c, "probes required")
check({"requests", "limits"} <= set(c["resources"]), "requests and limits required")
check("cpu" in c["resources"]["requests"], "cpu request required for HPA utilization")
check(pod["securityContext"].get("runAsNonRoot") is True, "runAsNonRoot required")
check(c["securityContext"].get("allowPrivilegeEscalation") is False, "no privilege escalation")
check(c["securityContext"]["capabilities"]["drop"] == ["ALL"], "drop ALL capabilities")

hpa = by_kind["HorizontalPodAutoscaler"][0]["spec"]
check(1 < hpa["minReplicas"] < hpa["maxReplicas"], "HPA needs min>1 and max>min")
check(hpa["scaleTargetRef"]["name"] == dep["metadata"]["name"], "HPA must target the Deployment")

selector = dep["spec"]["selector"]["matchLabels"]
check(by_kind["Service"][0]["spec"]["selector"] == selector, "Service selector must match Deployment")

pols = by_kind["NetworkPolicy"]
check(any(p["spec"]["podSelector"] == {} and "Ingress" in p["spec"]["policyTypes"] and not p["spec"].get("ingress")
          for p in pols), "default-deny ingress policy missing")
check(any(p["spec"]["podSelector"].get("matchLabels") == selector and p["spec"].get("ingress") for p in pols),
      "allow policy for the app missing")

for name, d in docs:
    ns = d["metadata"].get("namespace")
    if d["kind"] != "Namespace":
        check(ns == "demo", f"{name}: namespace must be demo, got {ns}")

if failures:
    print("FAIL")
    for m in failures:
        print(" -", m)
    sys.exit(1)
print(f"OK: {len(docs)} manifests passed")
