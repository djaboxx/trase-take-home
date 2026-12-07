# Observability

No Prometheus/Grafana is installed (optional per the brief). Signals available out of the box:

| Question | Command / location |
|---|---|
| Node and pod resource use | `kubectl top nodes`, `kubectl -n demo top pods` (metrics-server) |
| Metrics API healthy | `kubectl get apiservice v1beta1.metrics.k8s.io` (must be `Available=True`) |
| HPA current vs target, replicas | `kubectl -n demo get hpa demo-app -w` |
| HPA events (scale up/down reasons, `FailedGetResourceMetric`) | `kubectl -n demo describe hpa demo-app` |
| Workload health | `kubectl -n demo get deploy,pod,pdb`; `kubectl get events -A --field-selector type=Warning` |
| App logs | `kubectl -n demo logs -l app.kubernetes.io/name=demo-app --tail=50 --prefix` |
| GitOps sync/health | Argo CD UI (`kubectl -n argocd port-forward svc/argocd-server 8080:80`) or `kubectl -n argocd get applications` |
| Control-plane logs | CloudWatch log group `/aws/eks/<cluster>/cluster` (api, audit, authenticator) |

`scripts/capture-state.sh` snapshots all of the above into `evidence/`.

## Not available in the sandbox

- No time series history: metrics-server only holds the latest sample, so there are no graphs or
  post-hoc queries; request-rate, latency and error ratio are not exposed (nginx has no metrics endpoint enabled).
- No log aggregation: `kubectl logs` only covers live pods; logs vanish when pods scale in.
- No alert routing and no external ingress, so no black-box probing.

In a customer-controlled environment I would add kube-prometheus-stack (or Amazon Managed Prometheus/Grafana),
the nginx exporter sidecar or an ingress controller with request metrics, Fluent Bit/CloudWatch Container
Insights for logs, and Alertmanager to PagerDuty/Slack, all delivered through the same Argo CD repo.

## Alert / SLO proposed for production

SLO: 99.5% of requests to demo-app return non-5xx over 30 days, with p95 latency under 300 ms.
Page on fast burn of the error budget (needs ingress or exporter metrics):

```yaml
- alert: DemoAppErrorBudgetFastBurn
  expr: |
    (sum(rate(http_requests_total{namespace="demo",code=~"5.."}[5m]))
      / sum(rate(http_requests_total{namespace="demo"}[5m]))) > 14.4 * 0.005
  for: 5m
  labels: { severity: page }
```

Ticket-level companion that works with metrics already present (kube-state-metrics):

```yaml
- alert: DemoAppHpaMaxedOut
  expr: kube_horizontalpodautoscaler_status_current_replicas{namespace="demo"}
        == kube_horizontalpodautoscaler_spec_max_replicas{namespace="demo"}
  for: 15m
  labels: { severity: ticket }
```

These are documentation only; they are not applied because the cluster has no Prometheus Operator CRDs.
