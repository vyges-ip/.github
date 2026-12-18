#!/usr/bin/env bash
# Check a mirror's tree against its patches, before an upstream sync is committed.
#
#   check-mirror-patches.sh [mirror-dir]      (default: the current directory)
#
# A mirror carries upstream's files unedited; every change to them is patches/*.patch, applied
# after download in file-name order with git apply -p1 from the repository root (heddle and
# soc-generator do exactly this). This script:
#   (a) applies every patch, in that order, to a scratch copy of the tree, so a patch that
#       depends on an earlier one is checked against the tree it will really meet; the first
#       patch that does not apply fails the check, naming the patch and the files it touches;
#   (b) fails if the mirror still has a vyges-overlays/ directory or vyges_overlays[] entries
#       in vyges-metadata.json. Overlays are retired: a whole-file copy goes stale silently when
#       upstream changes under it, where a patch stops applying.
# Exit 0 when both hold, 1 otherwise. Errors are printed as GitHub ::error annotations.
set -uo pipefail

dir=${1:-.}
cd "$dir" || { echo "::error::no such directory: $dir"; exit 1; }
fail=0

# (b) overlays are retired
if [[ -d vyges-overlays ]]; then
  echo "::error file=vyges-overlays::vyges-overlays/ is retired: express each change as patches/NNNN-*.patch against the upstream file"
  fail=1
fi
if [[ -f vyges-metadata.json ]]; then
  n=$(jq '(.vyges_overlays // []) | length' vyges-metadata.json 2>/dev/null)
  if [[ -z "$n" ]]; then
    # Not this check's concern (a template's placeholders, say): say so and go on.
    echo "::warning file=vyges-metadata.json::vyges-metadata.json does not parse: vyges_overlays[] not checked"
  elif [[ "$n" != 0 ]]; then
    echo "::error file=vyges-metadata.json::vyges_overlays[] lists $n overlay(s): overlays are retired, use patches/ and drop the entries"
    fail=1
  fi
fi

# (a) every patch applies, in name order
shopt -s nullglob
patches=()
while IFS= read -r p; do patches+=("$p"); done < <(
  for f in patches/*.patch; do [[ -f "$f" ]] && printf '%s\n' "$f"; done | LC_ALL=C sort)
if (( ${#patches[@]} )); then
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  # A copy without .git: git apply then works on plain files, like a fresh download.
  tar --exclude=./.git -cf - . | tar -xf - -C "$scratch"
  for p in "${patches[@]}"; do
    if out=$(cd "$scratch" && git apply -p1 --whitespace=nowarn -- "$p" 2>&1); then
      echo "patch applies: $p"
    else
      files=$(sed -n -e 's|^+++ b/||p' -e 's|^--- a/||p' "$p" | sort -u | paste -sd ' ' -)
      echo "::error file=$p::$p does not apply to the synced tree (touches: ${files:-?}). Upstream changed under it: rebase the patch on the new upstream file, or drop it if upstream fixed the issue."
      printf '%s\n' "$out" | sed 's/^/  /'
      fail=1
      break  # later patches are written against this one's result
    fi
  done
fi

exit $fail
