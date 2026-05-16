#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CLUSTER_NAME="argocd-dex-poc"
ARGOCD_NS="argocd"
ARGOCD_VERSION="v2.12.0"

# ── Colours ────────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
die()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

# ── Load .env ──────────────────────────────────────────────────────────────────
ENV_FILE="${ROOT_DIR}/.env"
[[ -f "${ENV_FILE}" ]] || die ".env not found. Copy .env.example → .env and fill in your values."
# shellcheck source=/dev/null
source "${ENV_FILE}"

: "${GITHUB_CLIENT_ID:?Set GITHUB_CLIENT_ID in .env}"
: "${GITHUB_CLIENT_SECRET:?Set GITHUB_CLIENT_SECRET in .env}"
: "${GITHUB_USERNAME:?Set GITHUB_USERNAME in .env}"

# ── Prerequisite check ─────────────────────────────────────────────────────────
for cmd in kind kubectl; do
  command -v "${cmd}" &>/dev/null || die "'${cmd}' not found. Install it first."
done

# ── Step 1: Create kind cluster ────────────────────────────────────────────────
echo ""
info "Step 1/6 — Creating kind cluster '${CLUSTER_NAME}'"

if kind get clusters 2>/dev/null | grep -q "^${CLUSTER_NAME}$"; then
  warn "Cluster '${CLUSTER_NAME}' already exists — skipping creation."
else
  kind create cluster --config "${ROOT_DIR}/kind/cluster.yaml"
  ok "Cluster created."
fi

kubectl config use-context "kind-${CLUSTER_NAME}"

# ── Step 2: Install ArgoCD ─────────────────────────────────────────────────────
echo ""
info "Step 2/6 — Installing ArgoCD ${ARGOCD_VERSION}"

kubectl create namespace "${ARGOCD_NS}" --dry-run=client -o yaml | kubectl apply -f -

ARGOCD_MANIFEST="https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
kubectl apply -n "${ARGOCD_NS}" -f "${ARGOCD_MANIFEST}"
ok "ArgoCD manifests applied."

# ── Step 3: Wait for ArgoCD to be ready ────────────────────────────────────────
echo ""
info "Step 3/6 — Waiting for ArgoCD pods to be ready (this may take 2-3 min)..."

kubectl rollout status deployment/argocd-server       -n "${ARGOCD_NS}" --timeout=180s
kubectl rollout status deployment/argocd-dex-server   -n "${ARGOCD_NS}" --timeout=180s
kubectl rollout status deployment/argocd-repo-server  -n "${ARGOCD_NS}" --timeout=180s
kubectl rollout status deployment/argocd-redis         -n "${ARGOCD_NS}" --timeout=180s
ok "All ArgoCD pods ready."

# ── Step 4: Inject GitHub OAuth credentials into argocd-secret ────────────────
echo ""
info "Step 4/6 — Patching argocd-secret with GitHub OAuth credentials"

kubectl patch secret argocd-secret -n "${ARGOCD_NS}" \
  --type merge \
  -p "{\"stringData\":{\"dex.github.clientID\":\"${GITHUB_CLIENT_ID}\",\"dex.github.clientSecret\":\"${GITHUB_CLIENT_SECRET}\"}}"
ok "argocd-secret patched."

# ── Step 5: Apply Dex + RBAC ConfigMaps ───────────────────────────────────────
echo ""
info "Step 5/6 — Applying ArgoCD ConfigMaps (Dex config + RBAC)"

# Build argocd-cm — strip the orgs block entirely for personal accounts
if [[ -n "${GITHUB_ORG:-}" ]]; then
  # Org account: substitute placeholder with the real org name
  sed "s|YOUR_GITHUB_ORG|${GITHUB_ORG}|g" "${ROOT_DIR}/manifests/argocd-cm.yaml" | \
    kubectl apply -f -
else
  # Personal account: remove the orgs block so any GitHub user can authenticate
  grep -v "^\s*orgs:" "${ROOT_DIR}/manifests/argocd-cm.yaml" | \
    grep -v "^\s*- name: YOUR_GITHUB_ORG" | \
    kubectl apply -f -
fi

# Build argocd-rbac-cm from template
sed \
  -e "s|YOUR_GITHUB_USERNAME|${GITHUB_USERNAME}|g" \
  -e "s|YOUR_GITHUB_ORG|${GITHUB_ORG:-YOUR_GITHUB_ORG}|g" \
  "${ROOT_DIR}/manifests/argocd-rbac-cm.yaml" | \
  kubectl apply -f -

ok "ConfigMaps applied."

# Restart Dex and ArgoCD server to pick up new config
kubectl rollout restart deployment/argocd-dex-server -n "${ARGOCD_NS}"
kubectl rollout restart deployment/argocd-server     -n "${ARGOCD_NS}"
kubectl rollout status  deployment/argocd-dex-server -n "${ARGOCD_NS}" --timeout=120s
kubectl rollout status  deployment/argocd-server     -n "${ARGOCD_NS}" --timeout=120s
ok "Dex and ArgoCD server restarted."

# ── Step 6: Print access info ──────────────────────────────────────────────────
echo ""
info "Step 6/6 — Setup complete!"

ADMIN_PASSWORD=$(kubectl get secret argocd-initial-admin-secret \
  -n "${ARGOCD_NS}" \
  -o jsonpath="{.data.password}" 2>/dev/null | base64 --decode || echo "(secret not found — may have been deleted)")

echo ""
echo -e "${GREEN}════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}  ArgoCD + Dex + GitHub SSO — POC Ready${NC}"
echo -e "${GREEN}════════════════════════════════════════════════════════${NC}"
echo ""
echo "  1. Run the port-forward (in a separate terminal):"
echo ""
echo "       kubectl port-forward svc/argocd-server -n argocd 8080:443"
echo ""
echo "  2. Open https://localhost:8080 in your browser"
echo "     (accept the self-signed cert warning)"
echo ""
echo "  3. Log in options:"
echo "     • Click 'LOG IN VIA GITHUB' — uses Dex SSO flow"
echo "     • Or use local admin: admin / ${ADMIN_PASSWORD}"
echo ""
echo "  GitHub OAuth App settings reminder:"
echo "     Homepage URL:             https://localhost:8080"
echo "     Authorization callback:   https://localhost:8080/api/dex/callback"
echo ""
echo -e "${GREEN}════════════════════════════════════════════════════════${NC}"
