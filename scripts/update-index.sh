#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(git rev-parse --show-toplevel 2> /dev/null)"
SCRIPTS="$(dirname $0)"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

REF_BRANCH=release-v2.15
PRODUCTION_INDEX="${TMP_DIR}/index-production.yaml"
PREVIOUS_INDEX="${TMP_DIR}/index-${REF_BRANCH}.yaml"

curl -SsLf "https://github.com/rancher/charts/raw/${REF_BRANCH}/index.yaml" -o "${PREVIOUS_INDEX}"
curl -SsLf "https://github.com/rancher/charts/raw/production/index.yaml" -o "${PRODUCTION_INDEX}"

# Save original generated timestamp
orig_generated="$(yq -r '.generated' "${ROOT_DIR}/index.yaml")"

echo "Merging index.yaml entries from production and ${REF_BRANCH}"
bash ${SCRIPTS}/merge-entries.sh -o "${ROOT_DIR}/index.yaml" "${PREVIOUS_INDEX}" "${PRODUCTION_INDEX}"

if ! git rev-parse "origin/${REF_BRANCH}" 2>/dev/null >&2 ; then
  git remote set-branches --add origin "${REF_BRANCH}"
  git fetch --depth=1 origin "${REF_BRANCH}"
fi

echo "Adding missing chart tarballs to the assets directory"
bash ${SCRIPTS}/add-missing-chart-tarballs.sh "${ROOT_DIR}/index.yaml" "origin/${REF_BRANCH}"
git -C "${ROOT_DIR}" add 'assets/*/*.tgz'

# Restore original timestamp before checking for changes
GENERATED="${orig_generated}" yq -i '.generated = strenv(GENERATED)' index.yaml
if ! git diff --exit-code index.yaml ; then
  GENERATED="$(date -u '+%Y-%m-%dT%H:%M:%S.%NZ')" \
    yq -i '.generated = strenv(GENERATED)' index.yaml
fi
git -C "${ROOT_DIR}" add index.yaml
