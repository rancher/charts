#!/bin/bash
# Functions shared by the image-verify and cve-check actions.
# Each action runs as one step: on k8s runners in the "novolume" mode every step
# copies the whole workspace in and out of the pod, which costs a minute or more.

# section/end_section group the log lines of one part of the step.
section() { echo "::group::$1"; }
end_section() { echo "::endgroup::"; }

# check_inputs fails if PR_NUMBER is empty, and warns about empty credentials.
check_inputs() {
    if [[ -z "${PR_NUMBER:-}" ]]; then
        echo "::error::pr_number input is required but not provided"
        exit 1
    fi
    if [[ -z "${DOCKER_USERNAME:-}" ]] || [[ -z "${DOCKER_PASSWORD:-}" ]]; then
        echo "::warning::Docker credentials are empty (expected for PRs from forks): registry requests may be rate limited"
    fi
    if [[ -z "${GH_TOKEN:-}" ]]; then
        echo "::warning::GitHub token is empty"
    fi
    echo "PR #${PR_NUMBER}"
}

# check_platform logs the architecture, and warns when it is not amd64:
# the runners are labelled amd64, but some pods were arm64.
check_platform() {
    local arch
    arch=$(uname -m)
    echo "Architecture: ${arch} (runner ${RUNNER_NAME:-unknown})"
    case "$arch" in
        x86_64 | amd64) ;;
        aarch64 | arm64)
            echo "::warning::This job runs on an arm64 pod (runner ${RUNNER_NAME:-unknown}) although the runner label is amd64"
            ;;
        *)
            echo "::error::Unsupported architecture ${arch} (runner ${RUNNER_NAME:-unknown})"
            exit 1
            ;;
    esac
}

# check_tools fails if any of the given commands is missing.
check_tools() {
    local missing=()
    local tool
    for tool in "$@"; do
        command -v "$tool" &>/dev/null || missing+=("$tool")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "::error::Missing tools: ${missing[*]} (runner ${RUNNER_NAME:-unknown})"
        exit 1
    fi
    echo "Tools present: $*"
}

# check_scripts fails if the scripts used by make pull-scripts are missing.
check_scripts() {
    local script
    for script in scripts/pull-scripts scripts/version Makefile; do
        if [[ ! -f "$script" ]]; then
            echo "::error::${script} not found. These files must never be deleted."
            exit 1
        fi
    done
}

# has_forward_port_label succeeds if the PR has the forward-port label.
# It reads the labels with gh: a re-run reuses the original event payload.
has_forward_port_label() {
    [[ "$(gh pr view "${PR_NUMBER}" -R "${GITHUB_REPOSITORY}" --json labels --jq 'any(.labels[]; .name == "forward-port")')" == "true" ]]
}

# detect_changed_charts writes "<chart> <version>" for each chart package added or
# changed by the PR to the file $1.
detect_changed_charts() {
    local out=$1
    gh api "repos/${GITHUB_REPOSITORY}/pulls/${PR_NUMBER}/files" --paginate --jq '.[] | select(.status != "removed") | .filename' \
        | { grep -E '^assets/[^/]+/[^/]+\.tgz$' || true; } \
        | while IFS= read -r path; do
            chart_name=$(echo "$path" | cut -d'/' -f2)
            filename=$(basename "$path" .tgz)
            echo "${chart_name} ${filename#"${chart_name}-"}"
        done | sort -u > "$out"
}

# checkout_charts adds to a sparse checkout the charts/<chart>/<version> directories
# listed in the file $1, with the versions of the same major (the CVE check compares
# with the previous one). It does nothing if the checkout is not sparse.
checkout_charts() {
    local charts_file=$1
    if [[ "$(git config --bool core.sparseCheckout 2>/dev/null)" != "true" ]]; then
        return 0
    fi

    local dirs=()
    local chart version major dir
    while IFS=' ' read -r chart version; do
        [[ -z "$chart" ]] && continue
        major=${version%%.*}
        while IFS= read -r dir; do
            [[ "$(basename "$dir")" == "${major}."* ]] && dirs+=("$dir")
        done < <(git ls-tree -d --name-only HEAD "charts/${chart}/")
        dirs+=("charts/${chart}/${version}")
    done < "$charts_file"

    if [[ ${#dirs[@]} -gt 0 ]]; then
        echo "Adding ${#dirs[@]} chart directories to the sparse checkout"
        git sparse-checkout add "${dirs[@]}"
    fi
}

# install_charts_build_scripts runs make pull-scripts and moves the binary out of
# the workspace to $CBS (133 MB that the novolume mode would copy at every later step).
install_charts_build_scripts() {
    CBS_DIR=$(mktemp -d /tmp/charts-build-scripts.XXXXXX)
    make pull-scripts
    mv bin/charts-build-scripts "$CBS_DIR/"
    rmdir bin 2>/dev/null || true
    CBS="$CBS_DIR/charts-build-scripts"
    export CBS
}

# post_pr_comment posts the file $1 as a PR comment. It never fails: for PRs from forks
# GITHUB_TOKEN is read-only, so the body goes to the log and the job summary instead.
post_pr_comment() {
    local body_file=$1
    if gh pr comment "${PR_NUMBER}" -R "${GITHUB_REPOSITORY}" --body-file "$body_file"; then
        return 0
    fi
    echo "::warning::Could not post the PR comment (expected for PRs from forks). The results are in the job summary."
    cat "$body_file"
    {
        echo "> **Note:** Could not post this as a PR comment (expected for PRs from forks)."
        echo ""
        cat "$body_file"
    } >> "$GITHUB_STEP_SUMMARY"
}
