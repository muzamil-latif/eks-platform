#!/usr/bin/env bash
# Builds the whole platform: state bucket, VPC, EKS, Karpenter, metrics-server,
# Prometheus/Grafana, sample app + HPA + SLO alerts, and Velero.
# Safe to re-run. Requires: aws, terraform (>=1.10), kubectl, helm.
set -euo pipefail
cd "$(dirname "$0")/.."

REGION="${AWS_REGION:-ap-south-1}"
CLUSTER="${CLUSTER_NAME:-eks-platform}"
KARPENTER_VERSION="1.12.0"
VELERO_CHART_VERSION="11.4.0"

for t in aws terraform kubectl helm; do
  command -v "$t" >/dev/null || { echo "Missing tool: $t (see README prerequisites)"; exit 1; }
done

ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
BUCKET="${CLUSTER}-tfstate-${ACCOUNT}"

echo "Account: $ACCOUNT | Region: $REGION | Cluster: $CLUSTER"
echo "This creates BILLABLE resources (EKS, NAT gateway, EC2): roughly \$8-10 per day."
echo "Run ./scripts/down.sh when you are done."
read -r -p "Continue? [y/N] " ans
[ "$ans" = "y" ] || { echo "Aborted."; exit 0; }

echo "==> [1/7] Terraform state bucket"
if ! aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  if [ "$REGION" = "us-east-1" ]; then
    aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" >/dev/null
  else
    aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" \
      --create-bucket-configuration LocationConstraint="$REGION" >/dev/null
  fi
  aws s3api put-bucket-versioning --bucket "$BUCKET" \
    --versioning-configuration Status=Enabled
  aws s3api put-bucket-encryption --bucket "$BUCKET" \
    --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
  aws s3api put-public-access-block --bucket "$BUCKET" \
    --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
fi

echo "==> [2/7] Terraform: VPC, EKS, Karpenter IAM, Velero bucket (about 15 minutes)"
terraform -chdir=infra init -input=false \
  -backend-config="bucket=${BUCKET}" \
  -backend-config="key=eks-platform/infra.tfstate" \
  -backend-config="region=${REGION}" \
  -backend-config="use_lockfile=true"
terraform -chdir=infra apply -auto-approve -input=false \
  -var="aws_region=${REGION}" -var="cluster_name=${CLUSTER}"

NODE_ROLE="$(terraform -chdir=infra output -raw karpenter_node_role_name)"
QUEUE="$(terraform -chdir=infra output -raw karpenter_queue_name)"
VELERO_BUCKET="$(terraform -chdir=infra output -raw velero_bucket)"

echo "==> [3/7] kubeconfig + metrics-server"
aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION"
aws iam create-service-linked-role --aws-service-name spot.amazonaws.com >/dev/null 2>&1 || true
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/ >/dev/null 2>&1 || true
helm repo update >/dev/null
helm upgrade --install metrics-server metrics-server/metrics-server -n kube-system --wait

echo "==> [4/7] Karpenter ${KARPENTER_VERSION} + Spot NodePool"
helm registry logout public.ecr.aws >/dev/null 2>&1 || true
helm upgrade --install karpenter-crd oci://public.ecr.aws/karpenter/karpenter-crd \
  --version "$KARPENTER_VERSION" -n kube-system
helm upgrade --install karpenter oci://public.ecr.aws/karpenter/karpenter \
  --version "$KARPENTER_VERSION" -n kube-system --skip-crds \
  --set settings.clusterName="$CLUSTER" \
  --set settings.interruptionQueue="$QUEUE" \
  --set controller.resources.requests.cpu=250m \
  --set controller.resources.requests.memory=512Mi \
  --wait
sed -e "s|__CLUSTER_NAME__|${CLUSTER}|g" -e "s|__NODE_ROLE__|${NODE_ROLE}|g" \
  k8s/karpenter/nodepool.yaml | kubectl apply -f -

echo "==> [5/7] Prometheus + Grafana (Karpenter will add Spot nodes if needed)"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null 2>&1 || true
helm repo update >/dev/null
helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  -n monitoring --create-namespace -f k8s/observability/prometheus-values.yaml \
  --wait --timeout 15m

echo "==> [6/7] Sample app, HPA, PDB, ServiceMonitor, SLO alert rules"
kubectl apply -f k8s/app/
kubectl apply -f k8s/observability/slo-rules.yaml
kubectl -n demo rollout status deploy/podinfo --timeout=300s

echo "==> [7/7] Velero ${VELERO_CHART_VERSION}"
helm repo add vmware-tanzu https://vmware-tanzu.github.io/helm-charts >/dev/null 2>&1 || true
helm repo update >/dev/null
sed -e "s|__BUCKET__|${VELERO_BUCKET}|g" -e "s|__REGION__|${REGION}|g" k8s/velero/values.yaml > /tmp/velero-values.yaml
helm upgrade --install velero vmware-tanzu/velero --version "$VELERO_CHART_VERSION" \
  -n velero --create-namespace -f /tmp/velero-values.yaml --wait

GRAFANA_PW="$(kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d)"
echo
echo "Platform is up."
echo "  Grafana:  kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80"
echo "            http://localhost:3000   user: admin   password: ${GRAFANA_PW}"
echo "  Next:     ./scripts/loadtest.sh   ./scripts/drill.sh   ./scripts/velero-demo.sh"
echo "  Cleanup:  ./scripts/down.sh"
