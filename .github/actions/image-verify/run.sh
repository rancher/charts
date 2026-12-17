#!/bin/bash
# Image Verify: runs charts-build-scripts validate-image-versions on every chart package
# added or changed by the PR, posts the results as a PR comment, and fails if an image
# is not on its latest minor/patch version.
#
# Inputs (env): PR_NUMBER, DOCKER_USERNAME, DOCKER_PASSWORD, GH_TOKEN.
set -euo pipefail

# shellcheck source=SCRIPTDIR/../common/chart-checks.sh
source "${GITHUB_ACTION_PATH}/../common/chart-checks.sh"

WORK_DIR=$(mktemp -d /tmp/image-verify.XXXXXX)
CHARTS_FILE="${WORK_DIR}/charts.txt"
RESULTS_FILE="${WORK_DIR}/results.jsonl"

# ====================================================================
# Preflight: fail in seconds on a broken pod
# ====================================================================
section "Preflight"
check_inputs
check_platform
check_tools git make jq gh gawk patch curl sha256sum
check_scripts
end_section

if has_forward_port_label; then
    echo "PR #${PR_NUMBER} has the 'forward-port' label - skipping image verification"
    exit 0
fi

section "Detect changed charts"
detect_changed_charts "$CHARTS_FILE"
if [[ ! -s "$CHARTS_FILE" ]]; then
    end_section
    echo "No chart package changes detected in assets/ - nothing to validate"
    exit 0
fi
cat "$CHARTS_FILE"
checkout_charts "$CHARTS_FILE"
end_section

section "make pull-scripts"
install_charts_build_scripts
end_section

# ====================================================================
# Image version validation
# Runs the validate-image-versions command in charts-build-scripts.
# The command takes a chart and a version and goes through all the values.yaml files checking for images configured in config/image-version-check.yaml
# If it finds one, it validates that the chart is using the newest tag of that major version that is available in the dockerhub repo.
# It returns a JSON report to stdout with a per-image entry: repository, current tag, latest available tag, and a needsUpdate flag.
# ====================================================================
: > "$RESULTS_FILE"
while IFS=' ' read -r chart version; do
    [[ -z "$chart" ]] && continue
    section "validate-image-versions ${chart}@${version}"
    if ! OUTPUT=$("$CBS" validate-image-versions --chart "$chart" --version "$version"); then
        end_section
        echo "::error::validate-image-versions failed for ${chart}@${version}"
        exit 1
    fi
    echo "$OUTPUT"
    echo "$OUTPUT" | jq -c --arg version "$version" '. + {version: $version}' >> "$RESULTS_FILE"
    end_section
done < "$CHARTS_FILE"

NEEDS_UPDATE=false
if jq -se 'any(.[]; .needsUpdate)' "$RESULTS_FILE" >/dev/null; then
    NEEDS_UPDATE=true
fi

# ====================================================================
# Results
# ====================================================================
BODY_FILE="${WORK_DIR}/comment.md"
{
    echo "<!-- image-verify-summary -->"
    echo "## Image Version Validation"
    echo ""
    echo "| Chart | Version | Status | Details |"
    echo "|---|---|---|---|"
    jq -r '
      if .needsUpdate then
        ((.images // []) | map(select(.needsUpdate)) | map("`\(.repository)`: \(.currentTag) → \(.latestAvailable)") | join("<br>")) as $details
        | "| \(.chart) | \(.version) | Needs update | \($details) |"
      else
        "| \(.chart) | \(.version) | Up to date | - |"
      end
    ' "$RESULTS_FILE"
    echo ""
    if [[ "$NEEDS_UPDATE" == "true" ]]; then
        echo "**Result:** One or more charts reference images that are not on the latest minor/patch version. Update the image tags before merging."
    else
        echo "**Result:** All chart images are up to date."
    fi
} > "$BODY_FILE"
post_pr_comment "$BODY_FILE"

if [[ "$NEEDS_UPDATE" == "true" ]]; then
    echo "::error::One or more charts reference outdated images. See the PR comment for details."
    exit 1
fi
echo "All chart images are up to date."
