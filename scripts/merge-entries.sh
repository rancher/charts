#!/usr/bin/env bash
set -euo pipefail

OUT="index.yaml"
FILES=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o|--output)
      OUT="$2"
      shift 2
      ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done

if [ "${#FILES[@]}" -lt 2 ]; then
  echo "Usage: $0 [-o output.yaml] <file1.yaml> <file2.yaml> [more.yaml...]" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

MERGED="$TMP_DIR/01-merged.yaml"
REDUCED="$TMP_DIR/02-reduced.yaml"
SORTED="$TMP_DIR/03-sorted.yaml"
RANKS="$TMP_DIR/ranks.yaml"

# 1. Merge: deep-merge index.yaml entries in the order provided (first file wins on later dedupe)
yq eval-all '. as $item ireduce ({}; . *+ $item)' "${FILES[@]}" > "$MERGED"

# 2. Reduce: deduplicate each entries.<key> array by exact literal .version
yq '
  .entries |= with_entries(
    .value |= unique_by(.version | tostring)
  )
' "$MERGED" > "$REDUCED"

# 3. Sort entries by version in descending order (Helm's SortEntries() equivalent)
# NOTE: `helm repo index --merge` cannot be used, as  it ignores semver build metadata, failing to match versions during merge
#
# `yq` cannot parse Semver strings, and `sort_by` is not sufficient
# We need to transform versions into zero-padded strings, e.g. "103.0.3" -> "000000103.000000000.000000003" to allow string comparison

# 3a Get a file with all versions per chart
VERS_DIR="$TMP_DIR/versions"
mkdir -p "$VERS_DIR"
yq --security-allow-write-any-path -s "\"$VERS_DIR/\" + .key + \".yaml\"" '
  .entries
  | with_entries(.value |= map(.version | tostring))
  | to_entries[]
' "$REDUCED"

# 3b Sort every file in place
for f in "$VERS_DIR"/*.yaml; do
  sorted_vals="$(
    yq -r '.value[]' "$f" \
      | awk -F'\t' '
          function format_semver_key(raw_ver,    core, parts, count, idx, num, key) {
            core = raw_ver
            sub(/-.*/, "", core)                  # strip prerelease suffix
            count = split(core, parts, /\./)
            key = ""
            for (idx = 1; idx <= 3; idx++) {
              num = (idx <= count ? parts[idx] : "0")
              gsub(/[^0-9].*/, "", num)        # keep leading digits only
              if (num == "") num = "0"
              key = key (idx > 1 ? "." : "") sprintf("%09d", num + 0)
            }
            return key
          }
          {
            version_str = $1
            outer_ver = version_str
            up_ver = "0.0.0"

            # Consider build meta version "+up..." for comparison
            plus_pos = index(version_str, "+")
            if (plus_pos > 0) {
              outer_ver = substr(version_str, 1, plus_pos - 1)
              build_meta = substr(version_str, plus_pos + 1)
              if (build_meta ~ /^up/) {
                up_ver = substr(build_meta, 3) # strip "up" prefix
              }
            }

            printf "%s\t%s\t%09d\t%s\n",
              format_semver_key(outer_ver),
              format_semver_key(up_ver),
              NR,
              version_str
          }
        ' | LC_ALL=C sort -t$'\t' -k1,1r -k2,2r -k3,3n | cut -f4-
  )"

  VALS="$sorted_vals" yq -i '
    .value = (strenv(VALS) | split("\n") | map(select(. != "")))
  ' "$f"
done

# 3c Build a ranks file, containing the positition of every version, per chart
yq eval-all '.value |= (with_entries({"key": .value, "value": .key})) | collect(.) | from_entries'  "$VERS_DIR"/*.yaml > "$RANKS"

# 3d Reorder all charts in one pass using the rank file
yq eval-all '
  select(fileIndex == 1) as $ranks |
  select(fileIndex == 0) |
  .entries |= with_entries(
    .key as $k |
    .value |= sort_by($ranks[$k][.version | tostring] // 999999999)
  )
' "$REDUCED" "$RANKS" > "$OUT"
