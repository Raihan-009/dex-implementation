#!/usr/bin/env bash
set -euo pipefail

CLUSTER_NAME="argocd-dex-poc"

echo "Deleting kind cluster '${CLUSTER_NAME}'..."
kind delete cluster --name "${CLUSTER_NAME}"
echo "Done."
