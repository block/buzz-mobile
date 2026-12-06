#!/usr/bin/env bash
# Runs the `Mobile` gate's shell from ci.yml against every lane selection and
# lane result, so the required check stays fail-closed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
gate="$(awk '
  /- name: Check Mobile result/ { found = 1 }
  found && /run: \|/ { body = 1; next }
  body && /^          / { sub(/^          /, ""); print; next }
  body { exit }
' "$root/.github/workflows/ci.yml")"
[ -n "$gate" ] || { echo "Mobile gate script not found in ci.yml" >&2; exit 1; }
grep -q 'CHANGES_RESULT: ${{ needs.changes.result }}' "$root/.github/workflows/ci.yml" \
  || { echo "Mobile gate does not read the selection job's result" >&2; exit 1; }

failures=0
run() { # want changes app swift mobile swift_result
  local want=$1 got=pass
  CHANGES_RESULT=$2 APP=$3 SWIFT=$4 MOBILE_RESULT=$5 SWIFT_RESULT=$6 \
    bash -c "$gate" >/dev/null 2>&1 || got=fail
  if [ "$got" != "$want" ]; then
    echo "FAIL: changes=$2 app=$3 swift=$4 mobile=$5 swift=$6: got $got, want $want" >&2
    failures=$((failures + 1))
  fi
}
results=(success failure cancelled skipped "")
expected() { [ "$1" = true ] && echo success || echo skipped; }

for sel in true:true true:false false:false; do
  app=${sel%:*} swift=${sel#*:}
  for m in "${results[@]}"; do
    for s in "${results[@]}"; do
      want=fail
      [ "$m" = "$(expected "$app")" ] && [ "$s" = "$(expected "$swift")" ] && want=pass
      run "$want" success "$app" "$swift" "$m" "$s"
    done
  done
  for c in failure cancelled skipped ""; do
    run fail "$c" "$app" "$swift" "$(expected "$app")" "$(expected "$swift")"
  done
done
for sel in false:true "": true: :true yes:true; do
  run fail success "${sel%:*}" "${sel#*:}" success success
  run fail success "${sel%:*}" "${sel#*:}" skipped skipped
done

[ "$failures" -eq 0 ] || exit 1
echo "Mobile gate: all cases pass"
