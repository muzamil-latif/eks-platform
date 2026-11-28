# EKS Platform: Resilient, Cost-Optimized Kubernetes on AWS

Terraform-provisioned Amazon EKS platform that scales on Spot capacity with HPA and Karpenter, is validated with k6 load tests and failure drills, alerts on an SLO in Prometheus and Grafana, and has automated cluster backup and restore with Velero.

**Status:** In progress. Tick each box below only after you have run it successfully and saved evidence in `docs/`.

## Architecture

```mermaid
flowchart TB
  subgraph AWS["AWS (ap-south-1)"]
    subgraph VPC["VPC: 2 AZs, public + private subnets, NAT gateway"]
      subgraph EKS["EKS 1.35"]
        SYS["System node group<br/>2x t3.medium on-demand<br/>CoreDNS, Karpenter, metrics-server"]
        SPOT["Karpenter Spot nodes<br/>c/m/r family, auto-scaled and consolidated"]
        APP["podinfo + HPA (2-20 pods)<br/>PodDisruptionBudget"]
        OBS["Prometheus + Grafana<br/>SLO alert rules"]
        VEL["Velero"]
      end
    end
    SQS["SQS: Spot interruption events"]
    S3[("S3: Velero backups")]
    TFS[("S3: Terraform state")]
  end
  K6["k6 load test Job"] --> APP
  APP -->|CPU load| HPA["HPA adds pods"] --> SPOT
  SQS --> SPOT
  VEL --> S3
  OBS -.scrapes.-> APP
```

## Stack

Terraform, EKS, Karpenter (Spot), HPA, metrics-server, k6, Prometheus, Grafana, Velero, EKS Pod Identity

## Roadmap

- [ ] VPC, EKS and Karpenter IAM provisioned with Terraform (remote state in S3)
- [ ] Karpenter adds Spot nodes when pods are pending
- [ ] HPA scales the app under k6 load (screenshot of HPA and nodes in `docs/`)
- [ ] SLO alert rules loaded in Prometheus, dashboard visible in Grafana
- [ ] Failure drills: pod kill and node drain with availability evidence
- [ ] Velero backup, namespace deletion and restore verified

## Design decisions

- **Spot via Karpenter.** The app runs only on Spot nodes (`nodeSelector`). Karpenter picks the cheapest fitting instance types and consolidates when load drops. CPU is capped at 16 cores in the NodePool as a cost guard.
- **Small on-demand system group.** Controllers and CoreDNS stay on stable capacity, so Spot interruptions cannot take down the autoscaler.
- **Pod Identity, no stored keys.** Karpenter and Velero get AWS access through EKS Pod Identity.
- **Interruption handling.** Karpenter reads Spot interruption warnings from SQS and drains nodes ahead of time. The PodDisruptionBudget keeps at least 50% of pods available.
- **SLO:** 99.5% of requests succeed. A multi-window burn-rate alert fires when the error budget is consumed 14x faster than allowed. A p95 latency alert (500 ms) and a replica availability alert are included.

## Prerequisites (Mac)

```bash
brew install awscli kubectl helm
brew tap hashicorp/tap && brew install hashicorp/tap/terraform
aws configure   # use a non-root IAM user
```

## Run it

```bash
./scripts/up.sh            # about 25-30 minutes, asks for confirmation once
./scripts/loadtest.sh      # scale-out evidence
./scripts/drill.sh         # failure drills
./scripts/velero-demo.sh   # backup, delete, restore
./scripts/down.sh          # tear everything down
```

Grafana: `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80` (login details are printed at the end of `up.sh`).

## Cost warning

Running costs roughly $8-10 per day (EKS control plane, NAT gateway, two t3.medium nodes, Spot nodes). Set an AWS Budget alert first and **always run `./scripts/down.sh` when you finish**.

## Evidence

Save screenshots and logs in `docs/`: HPA and nodes during the load test, the k6 summary, the Grafana dashboard, the drill output and the Velero restore output.

## Notes and limits

- This is a demo platform, not production. It uses a single NAT gateway and a public API endpoint. Restrict `public_access_cidrs` in `infra/variables.tf` to your own IP.
- Karpenter, EKS and Velero versions are pinned (EKS 1.35, Karpenter 1.12.0, Velero chart 11.4.0). Prometheus and metrics-server charts are unpinned. Pin them after your first successful run.
