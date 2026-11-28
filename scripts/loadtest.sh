#!/usr/bin/env bash
# Runs a 5-minute k6 load test inside the cluster. Watch the cluster scale in
# a second terminal:
#   kubectl -n demo get hpa -w
#   kubectl get nodes -L karpenter.sh/capacity-type -w
set -euo pipefail
cd "$(dirname "$0")/.."

echo "Before: "; kubectl -n demo get hpa podinfo; kubectl get nodes -L karpenter.sh/capacity-type
kubectl -n demo delete job k6 --ignore-not-found
kubectl apply -f k8s/loadtest/k6-job.yaml
kubectl -n demo wait --for=condition=Ready pod -l job-name=k6 --timeout=180s || true
kubectl -n demo logs -f job/k6 || true
echo
echo "After: "; kubectl -n demo get hpa podinfo; kubectl get nodes -L karpenter.sh/capacity-type
echo "Save the k6 summary and a Grafana screenshot to docs/ as evidence."
