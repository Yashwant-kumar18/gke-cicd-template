#!/usr/bin/env bash
# ──────────────────────────────────────────────────────────────────────────────
# setup.sh — Bootstrap GKE cluster access and Workload Identity Federation
# for use with the gke-cicd-template GitHub Actions pipeline.
#
# Usage:
#   ./scripts/setup.sh \
#     --project-id   my-gcp-project \
#     --cluster-name my-cluster \
#     --region       us-central1 \
#     --repo         your-org/my-service
#
# What this script does:
#   1. Enables required GCP APIs
#   2. Creates a GCP service account for GitHub Actions
#   3. Grants the service account permissions on GCR and GKE
#   4. Creates a Workload Identity Pool and OIDC provider (GitHub)
#   5. Binds the GitHub repo to the service account via Workload Identity
#   6. Prints the GitHub Actions variables you need to configure
# ──────────────────────────────────────────────────────────────────────────────
set -euo pipefail

# ── Colour helpers ────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

# ── Argument parsing ──────────────────────────────────────────────────────────
PROJECT_ID=""
CLUSTER_NAME=""
REGION=""
GITHUB_REPO=""   # format: org/repo

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-id)   PROJECT_ID="$2";   shift 2 ;;
    --cluster-name) CLUSTER_NAME="$2"; shift 2 ;;
    --region)       REGION="$2";       shift 2 ;;
    --repo)         GITHUB_REPO="$2";  shift 2 ;;
    *) error "Unknown argument: $1" ;;
  esac
done

[[ -z "$PROJECT_ID" ]]   && error "--project-id is required"
[[ -z "$CLUSTER_NAME" ]] && error "--cluster-name is required"
[[ -z "$REGION" ]]       && error "--region is required"
[[ -z "$GITHUB_REPO" ]]  && error "--repo is required (format: org/repo)"

# Derived variables
SA_NAME="github-actions"
SA_EMAIL="${SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
POOL_ID="github-actions-pool"
PROVIDER_ID="github-provider"
GITHUB_ORG="${GITHUB_REPO%%/*}"

# ── Preflight checks ──────────────────────────────────────────────────────────
command -v gcloud >/dev/null 2>&1 || error "gcloud CLI not found. Install it: https://cloud.google.com/sdk/docs/install"
command -v kubectl >/dev/null 2>&1 || error "kubectl not found. Install it: https://kubernetes.io/docs/tasks/tools/"
command -v helm    >/dev/null 2>&1 || error "helm not found. Install it: https://helm.sh/docs/intro/install/"

info "Using GCP project: ${PROJECT_ID}"
info "Cluster: ${CLUSTER_NAME} in ${REGION}"
info "GitHub repo: ${GITHUB_REPO}"

# ── Step 1: Set active project ────────────────────────────────────────────────
info "Setting active project..."
gcloud config set project "${PROJECT_ID}"

# ── Step 2: Enable required APIs ─────────────────────────────────────────────
info "Enabling GCP APIs (this may take a minute)..."
gcloud services enable \
  container.googleapis.com \
  containerregistry.googleapis.com \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  cloudresourcemanager.googleapis.com \
  --project="${PROJECT_ID}"

# ── Step 3: Create service account ───────────────────────────────────────────
info "Creating service account: ${SA_EMAIL}..."
if gcloud iam service-accounts describe "${SA_EMAIL}" --project="${PROJECT_ID}" &>/dev/null; then
  warn "Service account ${SA_EMAIL} already exists — skipping creation."
else
  gcloud iam service-accounts create "${SA_NAME}" \
    --display-name="GitHub Actions CI/CD" \
    --description="Used by GitHub Actions to deploy to GKE via Workload Identity" \
    --project="${PROJECT_ID}"
fi

# ── Step 4: Grant IAM roles ───────────────────────────────────────────────────
info "Granting IAM roles to ${SA_EMAIL}..."

ROLES=(
  "roles/container.developer"          # Deploy to GKE
  "roles/storage.admin"                # Push to GCR (backed by GCS)
  "roles/iam.serviceAccountTokenCreator" # Impersonate for Workload Identity
)

for ROLE in "${ROLES[@]}"; do
  gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
    --member="serviceAccount:${SA_EMAIL}" \
    --role="${ROLE}" \
    --condition=None \
    --quiet
  info "  Granted ${ROLE}"
done

# ── Step 5: Create Workload Identity Pool ─────────────────────────────────────
info "Creating Workload Identity Pool: ${POOL_ID}..."
if gcloud iam workload-identity-pools describe "${POOL_ID}" \
    --location="global" \
    --project="${PROJECT_ID}" &>/dev/null; then
  warn "Pool ${POOL_ID} already exists — skipping."
else
  gcloud iam workload-identity-pools create "${POOL_ID}" \
    --location="global" \
    --display-name="GitHub Actions Pool" \
    --description="Allows GitHub Actions to authenticate as a GCP service account" \
    --project="${PROJECT_ID}"
fi

# ── Step 6: Create OIDC provider for GitHub ───────────────────────────────────
info "Creating OIDC provider for GitHub Actions..."
if gcloud iam workload-identity-pools providers describe "${PROVIDER_ID}" \
    --workload-identity-pool="${POOL_ID}" \
    --location="global" \
    --project="${PROJECT_ID}" &>/dev/null; then
  warn "Provider ${PROVIDER_ID} already exists — skipping."
else
  gcloud iam workload-identity-pools providers create-oidc "${PROVIDER_ID}" \
    --workload-identity-pool="${POOL_ID}" \
    --location="global" \
    --issuer-uri="https://token.actions.githubusercontent.com" \
    --attribute-mapping="google.subject=assertion.sub,attribute.actor=assertion.actor,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner" \
    --attribute-condition="assertion.repository_owner == '${GITHUB_ORG}'" \
    --project="${PROJECT_ID}"
fi

# ── Step 7: Bind GitHub repo to service account ───────────────────────────────
info "Binding GitHub repo ${GITHUB_REPO} to service account..."

PROJECT_NUMBER=$(gcloud projects describe "${PROJECT_ID}" --format="value(projectNumber)")
POOL_RESOURCE="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL_ID}/providers/${PROVIDER_ID}"
PRINCIPAL="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL_ID}/attribute.repository/${GITHUB_REPO}"

gcloud iam service-accounts add-iam-policy-binding "${SA_EMAIL}" \
  --role="roles/iam.workloadIdentityUser" \
  --member="${PRINCIPAL}" \
  --project="${PROJECT_ID}"

# ── Step 8: Configure kubectl ─────────────────────────────────────────────────
info "Fetching GKE credentials..."
gcloud container clusters get-credentials "${CLUSTER_NAME}" \
  --region="${REGION}" \
  --project="${PROJECT_ID}"

info "Testing cluster connectivity..."
kubectl cluster-info

# ── Step 9: Create Kubernetes namespaces ──────────────────────────────────────
info "Creating namespaces: staging, production..."
kubectl create namespace staging    --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace production --dry-run=client -o yaml | kubectl apply -f -

# ── Done — print GitHub Actions variables ─────────────────────────────────────
WI_PROVIDER="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL_ID}/providers/${PROVIDER_ID}"

echo ""
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}  Setup complete! Configure these GitHub Actions variables:${NC}"
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo ""
echo "  Settings → Secrets and variables → Actions → Variables"
echo ""
printf "  %-30s %s\n" "PROJECT_ID"                  "${PROJECT_ID}"
printf "  %-30s %s\n" "CLUSTER_NAME"                "${CLUSTER_NAME}"
printf "  %-30s %s\n" "REGION"                      "${REGION}"
printf "  %-30s %s\n" "SERVICE_ACCOUNT"             "${SA_EMAIL}"
printf "  %-30s %s\n" "WORKLOAD_IDENTITY_PROVIDER"  "${WI_PROVIDER}"
echo ""
echo "  Also create a 'production' environment in:"
echo "  Settings → Environments → production → Required reviewers"
echo ""
