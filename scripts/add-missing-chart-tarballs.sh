#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(git rev-parse --show-toplevel 2> /dev/null)"

INDEX=${1?:an index.yaml must be provided}
REF_BRANCH=${2?:the reference branch must be provided}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Checksums file, containing all assets paths referenced from index.yaml
tracked="${TMP_DIR}/tracked.txt"

restored=0
downloaded=0
total=0

# Iterate over all index entries individually
# entries_index is the position in the entries[name][] array, needed for a targeted "set" for replacing the URL in-place
while IFS=$'\t' read -r name entries_index version digest url ; do
  asset_subpath="assets/${name}/${name}-${version}.tgz"
  dest="${ROOT_DIR}/${asset_subpath}"

  # Local URLs
  if [[ "${url}" == assets/* ]]; then
    if [[ "${url}" != "${asset_subpath}" ]]; then
      echo "Unexpected local asset path, found: ${url}, expected: ${asset_subpath}" >&2
      exit 1
    fi

    # If the file is not already in the checkout, check if it's present in the reference branch
    if [ -f "${dest}" ]; then
      : 'already exists in checkout'
    elif git -C "${ROOT_DIR}" cat-file -e "${REF_BRANCH}:${asset_subpath}" 2>/dev/null ; then
      echo "${asset_subpath} found in reference branch ${REF_BRANCH}"
      mkdir -p "$(dirname "${dest}")"
      git -C "${ROOT_DIR}" checkout "${REF_BRANCH}" -- "${asset_subpath}"
      restored=$((restored+1))
    else
      echo "cannot find ${asset_subpath} in reference branch ${REF_BRANCH}" >&2
      exit 1
    fi
  # OCI URLs
  elif [[ "${url}" == oci://* ]] ; then
    if [ ! -f "${dest}" ]; then
      echo "Fetching ${asset_subpath} from OCI ${url}"

      # Helm fetch does not allow specifying a filename for the download
      # Create a new temp subdirectory for it to place the .tgz there, then move it to the expected location
      download_dir="$(mktemp -d "${TMP_DIR}/dl.XXXXX")"

      helm fetch "${url}" -d "${download_dir}" >/dev/null
      mkdir -p "$(dirname "${dest}")"
      mv "${download_dir}"/*.tgz "${dest}"
      git -C "${ROOT_DIR}" add -- "${asset_subpath}"

      rm -rf "${download_dir}"
      downloaded=$((downloaded+1))
    fi
    NAME="${name}" IDX="${entries_index}" NEW_URL="${asset_subpath}" \
      yq -e -i '.entries[strenv(NAME)][env(IDX)].urls = [strenv(NEW_URL)]' "${INDEX}"
  else
    echo "invalid url ${url} for chart $name-$version" >&2
    exit 1
  fi

  echo "${digest}  ${asset_subpath}" >> "${tracked}"
  total=$((total+1))
done < <(yq -re '.entries[][] | [ .name, key, .version, .digest, .urls[0] ] | @tsv' "${INDEX}")

echo "Done processing ${total} index.yaml entries, restored from ${REF_BRANCH}: ${restored}, downloaded: ${downloaded}"

# Remove files in git not present in index.yaml
for f in $(comm -23 <(git -C "${ROOT_DIR}" ls-files 'assets/*/*.tgz' | sort) <(awk '{print $2}' "${tracked}" | sort)); do
  echo "Removing $f"
  git -C "${ROOT_DIR}" rm -rf "$f"
done

# Verify checksums
(cd "${ROOT_DIR}"; sha256sum --quiet --check "${tracked}")
