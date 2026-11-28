#!/usr/bin/env bash
# Backs up the demo namespace to S3, deletes it, then restores it.
set -euo pipefail

TS="$(date +%Y%m%d%H%M%S)"
BACKUP="demo-backup-${TS}"
RESTORE="demo-restore-${TS}"

wait_phase() {
  local kind=$1 name=$2 phase
  for _ in $(seq 1 60); do
    phase="$(kubectl -n velero get "$kind" "$name" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    echo "  $kind/$name: ${phase:-pending}"
    case "$phase" in
      Completed) return 0 ;;
      Failed|PartiallyFailed|FailedValidation) echo "Velero reported $phase"; return 1 ;;
    esac
    sleep 5
  done
  echo "Timed out"; return 1
}

echo "== Backup =="
kubectl apply -f - <<YAML
apiVersion: velero.io/v1
kind: Backup
metadata:
  name: ${BACKUP}
  namespace: velero
spec:
  includedNamespaces: ["demo"]
  ttl: 720h
YAML
wait_phase backups "$BACKUP"

echo "== Disaster: deleting namespace demo =="
kubectl delete namespace demo --wait=true
kubectl get ns demo 2>&1 || true

echo "== Restore =="
kubectl apply -f - <<YAML
apiVersion: velero.io/v1
kind: Restore
metadata:
  name: ${RESTORE}
  namespace: velero
spec:
  backupName: ${BACKUP}
YAML
wait_phase restores "$RESTORE"

kubectl -n demo rollout status deploy/podinfo --timeout=300s
kubectl -n demo get all
echo "Restore complete. Screenshot this output for docs/."
