#!/usr/bin/env bash
# Failure drills: (1) kill half the pods, (2) drain a Spot node.
# Prints the lowest number of available replicas seen, as evidence.
set -euo pipefail

watch_available() {
  local seconds=$1 min=999 v
  local end=$((SECONDS + seconds))
  while [ "$SECONDS" -lt "$end" ]; do
    v="$(kubectl -n demo get deploy podinfo -o jsonpath='{.status.availableReplicas}')"
    v="${v:-0}"
    echo "  available replicas: $v"
    [ "$v" -lt "$min" ] && min=$v
    sleep 3
  done
  echo "  -> lowest available replicas during drill: $min"
}

echo "== Drill 1: delete half of the podinfo pods =="
total="$(kubectl -n demo get pods -l app=podinfo --no-headers | wc -l | tr -d ' ')"
half=$(( (total + 1) / 2 ))
kubectl -n demo get pods -l app=podinfo -o name | sort -R | head -n "$half" | xargs kubectl -n demo delete --wait=false
watch_available 45

echo
echo "== Drill 2: drain a Spot node that runs podinfo =="
node="$(kubectl -n demo get pods -l app=podinfo -o jsonpath='{.items[0].spec.nodeName}')"
echo "Draining $node (the PodDisruptionBudget keeps at least 50% available)"
kubectl drain "$node" --ignore-daemonsets --delete-emptydir-data --timeout=180s &
drain_pid=$!
watch_available 60
wait "$drain_pid" || true

echo
kubectl -n demo get pods -l app=podinfo -o wide
echo "Karpenter replaces the drained node automatically. Screenshot this output for docs/."
