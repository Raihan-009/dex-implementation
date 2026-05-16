# ArgoCD + Dex + GitHub SSO — POC

A minimal proof-of-concept that wires **ArgoCD → Dex → GitHub OAuth** on a local `kind` cluster.

## Architecture

```
User (browser/CLI)
  │
  │ 1. login
  ▼
argocd-server  ──2. OIDC auth request──▶  dex-server  ──3. federation proxy──▶  GitHub OAuth
       ▲                                       │                                      │
       │                                       │◀─────────4. authentication───────────┘
       │◀──────────5. JWT token────────────────┘
```

## Prerequisites

| Tool | Install |
|------|---------|
| `kind` | `brew install kind` |
| `kubectl` | `brew install kubectl` |
| GitHub account | — |

## Quick Start

### 1. Create a GitHub OAuth App

Go to **GitHub → Settings → Developer settings → OAuth Apps → New OAuth App**:

| Field | Value |
|-------|-------|
| Application name | `ArgoCD Dex POC` |
| Homepage URL | `https://localhost:8080` |
| Authorization callback URL | `https://localhost:8080/api/dex/callback` |

Save the **Client ID** and generate a **Client Secret**.

### 2. Configure credentials

```bash
cp .env.example .env
```

Edit `.env`:

```bash
GITHUB_CLIENT_ID=<your client id>
GITHUB_CLIENT_SECRET=<your client secret>
GITHUB_USERNAME=<your github username>   # gets ArgoCD admin role
GITHUB_ORG=                              # leave blank = any GH user can login
```

### 3. Run setup

```bash
./scripts/setup.sh
```

This will:
1. Create a single-node kind cluster
2. Install ArgoCD
3. Inject OAuth credentials into `argocd-secret`
4. Apply the Dex + RBAC ConfigMaps
5. Restart Dex and ArgoCD server

### 4. Access the dashboard

In a separate terminal, start the port-forward:

```bash
kubectl port-forward svc/argocd-server -n argocd 8080:443
```

Open **https://localhost:8080** — accept the self-signed cert, then click **LOG IN VIA GITHUB**.

## How it works

| Step | What happens |
|------|-------------|
| User clicks "Log in via GitHub" | ArgoCD redirects to `https://localhost:8080/api/dex/auth` |
| Dex redirects to GitHub | Dex acts as OIDC federation proxy using the GitHub connector |
| User authorises on GitHub | GitHub redirects back to `https://localhost:8080/api/dex/callback` |
| Dex issues JWT | Dex validates the GitHub token and mints an OIDC token for ArgoCD |
| ArgoCD applies RBAC | ArgoCD checks the JWT claims (username/groups) against `argocd-rbac-cm` |

## Key files

| File | Purpose |
|------|---------|
| `kind/cluster.yaml` | Single-node kind cluster with port 80/443 mapped |
| `manifests/argocd-cm.yaml` | Sets `dex.config` (GitHub connector) and ArgoCD `url` |
| `manifests/argocd-rbac-cm.yaml` | Maps GitHub username/org:team → ArgoCD roles |
| `.env` | GitHub OAuth credentials (gitignored) |
| `scripts/setup.sh` | End-to-end bootstrap |
| `scripts/teardown.sh` | Delete the kind cluster |

## RBAC customisation

Edit `manifests/argocd-rbac-cm.yaml`:

```csv
# Grant admin to your GitHub user
g, your-username, role:admin

# Grant admin to a GitHub org team
g, your-org:your-team, role:admin

# Grant readonly to all org members
g, your-org, role:readonly
```

## Teardown

```bash
./scripts/teardown.sh
```

## Troubleshooting

**Dex pod CrashLoopBackOff** — usually means `argocd-secret` is missing the OAuth credentials. Re-run `./scripts/setup.sh` or manually patch:
```bash
kubectl patch secret argocd-secret -n argocd \
  --type merge \
  -p '{"stringData":{"dex.github.clientID":"xxx","dex.github.clientSecret":"yyy"}}'
kubectl rollout restart deployment/argocd-dex-server -n argocd
```

**"redirect_uri_mismatch" from GitHub** — the callback URL in your GitHub OAuth App must be exactly `https://localhost:8080/api/dex/callback`.

**Login succeeds but ArgoCD says "permission denied"** — your GitHub username is not in `argocd-rbac-cm`. Check the exact username with:
```bash
kubectl logs -n argocd deployment/argocd-server | grep "subject"
```
