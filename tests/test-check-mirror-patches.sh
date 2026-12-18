#!/usr/bin/env bash
# Exercise scripts/check-mirror-patches.sh against a real mirror clone.
#
#   tests/test-check-mirror-patches.sh <mirror-clone>
#
# The clone must carry at least one patch that applies (e.g. vyges-ip/opentitan-uart). Each case
# works on a scratch copy; the clone itself is never changed. Every case is judged by exit code,
# and each failing case is also checked for the message that names the cause.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
check="$here/scripts/check-mirror-patches.sh"
src=${1:?usage: $0 <mirror-clone>}
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
bad=0

copy() { rm -rf "$work/m"; cp -R "$src" "$work/m"; }
expect() {  # expect <name> <want-exit> [<grep-pattern-in-output>]
  local name=$1 want=$2 pat=${3:-} out got
  out=$(bash "$check" "$work/m" 2>&1); got=$?
  if [[ $got != "$want" ]]; then
    echo "FAIL $name: exit $got, want $want"; printf '%s\n' "$out" | sed 's/^/    /'; bad=1; return
  fi
  if [[ -n "$pat" ]] && ! grep -qE -- "$pat" <<<"$out"; then
    echo "FAIL $name: output lacks /$pat/"; printf '%s\n' "$out" | sed 's/^/    /'; bad=1; return
  fi
  echo "ok   $name (exit $got)"
}

first=$(cd "$src" && ls patches/*.patch | LC_ALL=C sort | head -1)
target=$(sed -n 's|^+++ b/||p' "$src/$first" | head -1)
[[ -n "$first" && -n "$target" ]] || { echo "no patch in $src"; exit 2; }

copy; expect "clean mirror passes" 0 "patch applies: $first"

# Upstream changed under the patch: drop the line the patch removes from the target, or, for a
# patch that adds a file, upstream starts shipping that file.
copy
if [[ -f "$work/m/$target" ]]; then
  line=$(sed -n 's/^-\([^-].*\)$/\1/p' "$work/m/$first" | head -1)
  grep -vxF -- "$line" "$work/m/$target" > "$work/t" && mv "$work/t" "$work/m/$target"
else
  mkdir -p "$(dirname "$work/m/$target")"; echo "// now shipped upstream" > "$work/m/$target"
fi
expect "patch broken by an upstream change fails" 1 "::error file=$first::.*touches: $target"

# Name order matters: a second patch written against the first's result must pass in order
# and fail if it sorted first.
copy; plus=$(sed -n 's/^+\([^+].*\)$/\1/p' "$work/m/$first" | head -1)
(cd "$work/m" && git apply -p1 "$first") && cp "$work/m/$target" "$work/after"
n=$(grep -nxF -- "$plus" "$work/after" | head -1 | cut -d: -f1)
[[ -n "$n" ]] || { echo "cannot find the first patch's added line in $target"; exit 2; }
sed "${n}s/\$/ \/\/ second/" "$work/after" > "$work/after2"
mkdir -p "$work/d/a/$(dirname "$target")" "$work/d/b/$(dirname "$target")"
cp "$work/after" "$work/d/a/$target"; cp "$work/after2" "$work/d/b/$target"
copy
(cd "$work/d" && git diff --no-index --no-prefix "a/$target" "b/$target") > "$work/m/patches/9999-second.patch"
expect "dependent patch in name order passes" 0 "patch applies: patches/9999-second.patch"
mv "$work/m/patches/9999-second.patch" "$work/m/patches/0000-second.patch"
expect "dependent patch out of order fails" 1 "::error file=patches/0000-second.patch::"

copy; mkdir -p "$work/m/vyges-overlays"; echo x > "$work/m/vyges-overlays/f.sv"
expect "vyges-overlays/ present fails" 1 "::error file=vyges-overlays::"

copy; jq '. + {vyges_overlays: [{path: "vyges-overlays/f.sv", replaces: "rtl/f.sv"}]}' \
  "$work/m/vyges-metadata.json" > "$work/t" && mv "$work/t" "$work/m/vyges-metadata.json"
expect "vyges_overlays[] in metadata fails" 1 "::error file=vyges-metadata.json::vyges_overlays"

copy; rm -rf "$work/m/patches"
expect "mirror without patches passes" 0

copy; rm -f "$work/m/patches/"*.patch
expect "patches/ with no .patch files passes" 0

exit $bad
