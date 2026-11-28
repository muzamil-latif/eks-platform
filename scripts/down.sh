#!/usr/bin/env bash
# Tears everything down so you stop paying. Removes Karpenter-created nodes
# first (otherwise they would be orphaned and keep billing), then destroys Terraform resources.
set -uo pipefail
cd "$(dirname "$0")/.."

REGION="${AWS_REGION:-ap-south-1}"
CLUSTER="${CLUSTER_NAME:-eks-platform}"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
BUCKET="${CLUSTER}-tfstate-${ACCOUNT}"

read -r -p "Destroy the entire ${CLUSTER} platform in ${REGION}? [y/N] " ans
[ "$ans" = "y" ] || { echo "Aborted."; exit 0; }

aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" >/dev/null 2>&1 || true

echo "==> Removing workloads and Karpenter nodes"
kubectl delete -f k8s/loadtest/k6-job.yaml --ignore-not-found >/dev/null 2>&1
kubectl delete namespace demo --ignore-not-found --timeout=120s >/dev/null 2>&1
kubectl delete nodepool --all --timeout=120s >/dev/null 2>&1
for _ in $(seq 1 60); do
  n="$(kubectl get nodeclaims --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  [ "${n:-0}" = "0" ] && break
  echo "  waiting for ${n} Karpenter node(s) to terminate..."
  sleep 10
done

echo "==> Uninstalling Helm releases"
helm uninstall velero -n velero >/dev/null 2>&1
helm uninstall kube-prometheus-stack -n monitoring >/dev/null 2>&1
helm uninstall karpenter -n kube-system >/dev/null 2>&1
helm uninstall karpenter-crd -n kube-system >/dev/null 2>&1
helm uninstall metrics-server -n kube-system >/dev/null 2>&1

echo "==> Terraform destroy"
terraform -chdir=infra init -input=false \
  -backend-config="bucket=${BUCKET}" \
  -backend-config="key=eks-platform/infra.tfstate" \
  -backend-config="region=${REGION}" \
  -backend-config="use_lockfile=true" >/dev/null
terraform -chdir=infra destroy -auto-approve -input=false \
  -var="aws_region=${REGION}" -var="cluster_name=${CLUSTER}"

echo
echo "Done. The Terraform state bucket (${BUCKET}) was kept on purpose."
echo "Delete it in the S3 console if you no longer need it."
echo "Check the AWS console (EC2, VPC, EKS) once to confirm nothing is left running."
