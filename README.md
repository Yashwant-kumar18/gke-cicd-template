# gke-cicd-template

A reusable, production-grade DevOps template for deploying microservices to **Google Kubernetes Engine (GKE)** using **Helm** and **GitHub Actions**.

---

## Overview

This template provides a complete CI/CD pipeline that eliminates repetitive boilerplate when onboarding new microservices to GKE. It enforces consistent deployment patterns across teams while remaining flexible enough to accommodate service-specific configuration through Helm values overrides.

Key capabilities:
- Automated Docker image build and push to **Google Container Registry (GCR)** via Workload Identity Federation (no long-lived service account keys)
- Helm-based Kubernetes deployment with full support for HPA, Ingress, and resource quotas
- Environment promotion workflow: **dev → staging → production** with a manual approval gate before production
- New service onboarding in **under 10 minutes** — clone, configure `values.yaml`, push

---

## Architecture

```
┌──────────────────────────────────────────────────────────────────────┐
│                         CI/CD Pipeline                               │
│                                                                      │
│  ┌──────────┐    ┌─────────────────┐    ┌──────────────────────┐    │
│  │  GitHub  │───▶│  GitHub Actions │───▶│   Docker Build       │    │
│  │   Repo   │    │   Workflow      │    │   (multi-stage)      │    │
│  └──────────┘    └─────────────────┘    └──────────┬───────────┘    │
│                                                     │                │
│                                                     ▼                │
│                                          ┌──────────────────────┐   │
│                                          │  Push to GCR         │   │
│                                          │  (Workload Identity) │   │
│                                          └──────────┬───────────┘   │
│                                                     │                │
│                       ┌─────────────────────────────┘                │
│                       │  [Manual Approval: prod only]                │
│                       ▼                                              │
│             ┌──────────────────────┐    ┌──────────────────────┐    │
│             │   Helm Deploy        │───▶│   GKE Cluster        │    │
│             │  (upgrade --install) │    │  ┌────┐ ┌────┐ ┌────┐│    │
│             └──────────────────────┘    │  │Pod │ │Pod │ │Pod ││    │
│                                         │  └────┘ └────┘ └────┘│    │
│                                         │  HPA / Service / LB  │    │
│                                         └──────────────────────┘    │
└──────────────────────────────────────────────────────────────────────┘
```

---

## Prerequisites

| Tool | Version | Notes |
|------|---------|-------|
| Google Cloud SDK | ≥ 460.0 | `gcloud` CLI |
| `kubectl` | ≥ 1.28 | Kubernetes CLI |
| Helm | ≥ 3.14 | Package manager for Kubernetes |
| GitHub CLI | ≥ 2.40 | For bootstrapping secrets/variables |
| Docker | ≥ 24.0 | Local image builds |

**GCP Prerequisites:**
1. A GCP project with billing enabled
2. APIs enabled: `container.googleapis.com`, `containerregistry.googleapis.com`, `iam.googleapis.com`
3. A GKE cluster (Autopilot or Standard)
4. Workload Identity Federation configured between GitHub OIDC and GCP (see `scripts/setup.sh`)

**GitHub Prerequisites:**
- Repository-level variables configured (see [How to Use](#how-to-use))
- `production` environment created with required reviewers for manual approval gate

---

## How to Use

### 1. Clone and configure

```bash
git clone https://github.com/your-org/gke-cicd-template.git my-service
cd my-service
# Remove the origin and point to your new repo
git remote set-url origin https://github.com/your-org/my-service.git
```

### 2. Bootstrap GCP and GKE access

```bash
chmod +x scripts/setup.sh
./scripts/setup.sh \
  --project-id   my-gcp-project \
  --cluster-name my-cluster \
  --region       us-central1 \
  --repo         your-org/my-service
```

This script creates the Workload Identity binding and outputs the values you need for GitHub Actions variables.

### 3. Set GitHub Actions variables

In your repository **Settings → Secrets and variables → Actions → Variables**:

| Variable | Example Value |
|----------|--------------|
| `PROJECT_ID` | `my-gcp-project` |
| `CLUSTER_NAME` | `my-cluster` |
| `REGION` | `us-central1` |
| `SERVICE_ACCOUNT` | `github-actions@my-gcp-project.iam.gserviceaccount.com` |
| `WORKLOAD_IDENTITY_PROVIDER` | `projects/123456789/locations/global/workloadIdentityPools/github-pool/providers/github-provider` |

### 4. Customise Helm values

Edit `helm/values.yaml` to set your image repository, resource requirements, and scaling thresholds:

```yaml
image:
  repository: gcr.io/my-gcp-project/my-service
  tag: latest

replicaCount: 2

resources:
  requests:
    cpu: "250m"
    memory: "256Mi"
  limits:
    cpu: "500m"
    memory: "512Mi"
```

### 5. Push to main

```bash
git add .
git commit -m "chore: initial service configuration"
git push origin main
```

The GitHub Actions workflow triggers automatically. On the first run it will deploy to GKE. Subsequent pushes follow the same path; production deployments pause for manual approval.

---

## Results

- **Onboarding time:** New microservices go from zero to deployed in **under 10 minutes**
- **Consistency:** Every service uses the same Helm chart structure, resource policies, and pipeline shape
- **Security:** No long-lived credentials — Workload Identity Federation means the pipeline authenticates with short-lived OIDC tokens
- **Scalability:** HPA configured out of the box; services scale automatically under load
- **Auditability:** Every production deployment requires a manual approval step with a GitHub audit trail

---

## Repository Structure

```
gke-cicd-template/
├── .github/
│   └── workflows/
│       └── deploy.yml          # CI/CD pipeline definition
├── helm/
│   ├── Chart.yaml              # Helm chart metadata
│   ├── values.yaml             # Default configuration values
│   └── templates/
│       ├── deployment.yaml     # Kubernetes Deployment
│       ├── service.yaml        # Kubernetes Service
│       └── hpa.yaml            # HorizontalPodAutoscaler
├── scripts/
│   └── setup.sh                # GKE/GCR bootstrap script
├── .gitignore
└── README.md
```

---

## License

MIT
