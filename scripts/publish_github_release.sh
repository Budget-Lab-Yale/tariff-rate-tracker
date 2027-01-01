#!/bin/bash
#
# Publish one internal vintage as a public GitHub Release (the "detailed data"
# download linked from the State of Tariffs interactive, which points at
# .../releases/latest).
#
# The release asset is tariff-rate-tracker_<vintage>.zip: the whole vintage
# folder (<model_data_root>/<vintage>/) under a top-level <vintage>/ directory,
# the same layout as releases v1.0-v1.2. manifest.json's repo_root is reduced to
# the repo name and paths under it are made relative; the script stops if any
# file in the zip still holds a server path, or if an Excel workbook names an
# author other than The Budget Lab.
#
# --scenarios limits which scenarios/<name>/ folders are published (the `actual`
# series always is). A vintage can hold scenarios that were never made public;
# those are left out of the zip and removed from the zipped manifest.json.
#
# The release is created as a DRAFT unless --publish is given. A draft is not
# visible publicly and does not move releases/latest; review it on GitHub, then
# publish it there (or re-run with --publish).
#
# Usage:
#   scripts/publish_github_release.sh <vintage> <tag> [--scenarios a,b] [--publish]
#                                     [--dry-run] [--notes <text>]
#   scripts/publish_github_release.sh 2026-11-25-12 v1.3 --scenarios ec301_proposed
#
# --dry-run verifies the vintage and builds the zip but creates nothing on
# GitHub; the zip is kept and its path printed.
#
# Reads model_data_root from config/local_paths.yaml; MODEL_DATA_ROOT overrides.
# Needs zip, unzip, jq, sha256sum and an authenticated gh. The zip is built in
# $TMPDIR (default /tmp) and removed on exit (kept on --dry-run).
set -euo pipefail

GITHUB_ASSET_LIMIT_BYTES=2147483648   # GitHub rejects release assets over 2 GiB
WORKBOOK_AUTHOR="The Budget Lab"      # same as WORKBOOK_AUTHOR in 09_daily_series.R

die() { echo "publish_github_release: $*" >&2; exit 1; }
usage() { sed -n '3,31p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

PUBLISH=0
DRY_RUN=0
SCENARIOS=''
SCENARIOS_SET=0
NOTES=''
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --publish) PUBLISH=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --scenarios) [ $# -ge 2 ] || usage; SCENARIOS="$2"; SCENARIOS_SET=1; shift 2 ;;
    --notes)   [ $# -ge 2 ] || usage; NOTES="$2"; shift 2 ;;
    -h|--help) usage ;;
    --*)       die "unknown flag: $1" ;;
    *)         ARGS+=("$1"); shift ;;
  esac
done
[ "${#ARGS[@]}" -eq 2 ] || usage
VINTAGE="${ARGS[0]}"
TAG="${ARGS[1]}"

cd "$(dirname "$0")/.."

# ---- locate the vintage ----
if [ -z "${MODEL_DATA_ROOT:-}" ]; then
  [ -f config/local_paths.yaml ] || die "config/local_paths.yaml not found; set MODEL_DATA_ROOT"
  MODEL_DATA_ROOT=$(sed -n "s/^model_data_root:[[:space:]]*//p" config/local_paths.yaml | tr -d "'\"" | head -1)
fi
[ -n "$MODEL_DATA_ROOT" ] || die "model_data_root is empty"
VINTAGE_DIR="$MODEL_DATA_ROOT/$VINTAGE"
MANIFEST="$VINTAGE_DIR/manifest.json"
[ -d "$VINTAGE_DIR" ] || die "vintage folder not found: $VINTAGE_DIR"
[ -f "$MANIFEST" ]    || die "vintage has no manifest.json: $VINTAGE_DIR"

manifest_vintage=$(jq -r '.vintage' "$MANIFEST")
[ "$manifest_vintage" = "$VINTAGE" ] || die "manifest.json says vintage '$manifest_vintage', expected '$VINTAGE'"
COMMIT=$(jq -r '.git.commit' "$MANIFEST")

# ---- which scenarios to leave out ----
EXCLUDED=()
if [ "$SCENARIOS_SET" -eq 1 ]; then
  IFS=',' read -r -a KEEP <<< "$SCENARIOS"
  for k in "${KEEP[@]}"; do
    [ -d "$VINTAGE_DIR/scenarios/$k" ] || die "scenario not in vintage: $k"
  done
  for d in "$VINTAGE_DIR"/scenarios/*/; do
    [ -d "$d" ] || continue
    name=$(basename "$d")
    keep=0
    for k in "${KEEP[@]}"; do [ "$k" = "$name" ] && keep=1; done
    [ "$keep" -eq 1 ] || EXCLUDED+=("$name")
  done
  echo "Scenarios published: ${KEEP[*]:-(none)} | left out: ${EXCLUDED[*]:-(none)}"
fi

# ---- check GitHub before spending time on the zip ----
REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  die "release $TAG already exists in $REPO"
fi
gh api "repos/$REPO/commits/$COMMIT" --jq .sha >/dev/null 2>&1 ||
  die "the vintage's build commit $COMMIT is not on GitHub ($REPO); push it first"

# ---- verify the vintage against its manifest ----
echo "Verifying $(jq '.files | length' "$MANIFEST") manifest file(s) in $VINTAGE_DIR ..."
(cd "$VINTAGE_DIR" && jq -r '.files[] | "\(.sha256)  \(.path)"' manifest.json | sha256sum --check --quiet) ||
  die "vintage files do not match manifest.json"

# ---- build the zip ----
WORK=$(mktemp -d "${TMPDIR:-/tmp}/tracker-release-XXXXXX")
trap 'rm -rf "$WORK"' EXIT
ZIP="$WORK/tariff-rate-tracker_${VINTAGE}.zip"

echo "Zipping $VINTAGE_DIR ..."
# Everything except manifest.json (re-added below with repo_root reduced) and
# any earlier release zip left inside the vintage folder.
ZIP_EXCLUDES=(-x "$VINTAGE/manifest.json" -x "$VINTAGE/*.zip")
FIND_EXCLUDES=(! -name '*.zip')
for name in "${EXCLUDED[@]}"; do
  ZIP_EXCLUDES+=(-x "$VINTAGE/scenarios/$name/*")
  FIND_EXCLUDES+=(! -path "./scenarios/$name/*")
done
(cd "$MODEL_DATA_ROOT" && zip -r -q "$ZIP" "$VINTAGE" "${ZIP_EXCLUDES[@]}")
mkdir "$WORK/$VINTAGE"
excluded_json=$(printf '%s\n' "${EXCLUDED[@]}" | jq -R . | jq -s 'map(select(. != ""))')
jq --argjson excluded "$excluded_json" '
  (.repo_root + "/") as $root
  | .repo_root |= (split("/") | last)
  | walk(if type == "string" then ltrimstr($root) else . end)
  | .files |= map(select(.path as $p | all($excluded[]; . as $name | $p | startswith("scenarios/" + $name + "/") | not)))
  | reduce $excluded[] as $name (.; del(.series["scenarios/" + $name]))
' "$MANIFEST" > "$WORK/$VINTAGE/manifest.json"
(cd "$WORK" && zip -q "$ZIP" "$VINTAGE/manifest.json")

unzip -tq "$ZIP" >/dev/null || die "zip failed its integrity test"
n_expected=$(cd "$VINTAGE_DIR" && find . -type f "${FIND_EXCLUDES[@]}" | wc -l)
n_zipped=$(unzip -Z1 "$ZIP" | grep -vc '/$')
[ "$n_zipped" -eq "$n_expected" ] || die "zip holds $n_zipped files, vintage has $n_expected"
for name in "${EXCLUDED[@]}"; do
  if unzip -Z1 "$ZIP" | grep -q "/scenarios/$name/" || grep -q "$name" "$WORK/$VINTAGE/manifest.json"; then
    die "left-out scenario '$name' still appears in the zip or its manifest"
  fi
done
# No server path may be published. rds and gz members are compressed, so look
# inside them too (gzip -dcf passes uncompressed files through unchanged).
SERVER_PATHS="$(dirname "$MODEL_DATA_ROOT")|$(dirname "$(jq -r '.repo_root' "$MANIFEST")")|/nfs/|/home/"
while IFS= read -r member; do
  if [[ "$member" == *.xlsx ]]; then
    # A workbook is itself a zip, and its properties name an author.
    unzip -p "$ZIP" "$member" > "$WORK/workbook.xlsx"
    hits=$(unzip -p "$WORK/workbook.xlsx" | grep -caE "$SERVER_PATHS" || true)
    [ "$hits" -eq 0 ] || die "a server path appears in $member; fix it before publishing"
    authors=$(unzip -p "$WORK/workbook.xlsx" docProps/core.xml |
      grep -oE '<(dc:creator|cp:lastModifiedBy)>[^<]*' | sed 's/.*>//' | sort -u)
    [ "$authors" = "$WORKBOOK_AUTHOR" ] ||
      die "$member names '$authors' as its author, not '$WORKBOOK_AUTHOR'; fix it before publishing"
    continue
  fi
  # Count, not `grep -q`: an early exit would trip pipefail and hide the match.
  hits=$(unzip -p "$ZIP" "$member" | gzip -dcf 2>/dev/null | grep -caE "$SERVER_PATHS" || true)
  [ "$hits" -eq 0 ] || die "a server path appears in $member; fix it before publishing"
done < <(unzip -Z1 "$ZIP" | grep -v '/$')
zip_bytes=$(stat -c %s "$ZIP")
[ "$zip_bytes" -lt "$GITHUB_ASSET_LIMIT_BYTES" ] || die "zip is $zip_bytes bytes, over GitHub's 2 GiB asset limit"
echo "Built $(basename "$ZIP"): $n_zipped files, $((zip_bytes / 1048576)) MiB"

# ---- create the release ----
if [ "$DRY_RUN" -eq 1 ]; then
  trap - EXIT
  echo "Dry run: no release created. Would create $TAG (data-$VINTAGE) in $REPO at $COMMIT."
  echo "Zip kept at: $ZIP"
  exit 0
fi

[ -n "$NOTES" ] || NOTES="Underlying daily tariff rate data, tracker vintage $VINTAGE."
DRAFT_FLAG=(--draft)
[ "$PUBLISH" -eq 1 ] && DRAFT_FLAG=()
gh release create "$TAG" "$ZIP" --repo "$REPO" --target "$COMMIT" \
  --title "data-$VINTAGE" --notes "$NOTES" "${DRAFT_FLAG[@]}"

if [ "$PUBLISH" -eq 1 ]; then
  echo "Published $TAG (data-$VINTAGE). Check that releases/latest resolves to it."
else
  echo "Created DRAFT release $TAG (data-$VINTAGE). Review and publish it on GitHub."
fi
