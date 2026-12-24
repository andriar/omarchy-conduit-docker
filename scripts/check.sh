#!/usr/bin/env bash
# Sanity checks, run locally and in CI:  scripts/check.sh
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "check: $*" >&2; exit 1; }

id=$(jq -er .id manifest.json) || fail "manifest.json is not valid"
while IFS= read -r entry; do
  [[ -f $entry ]] || fail "manifest entry point not found: $entry"
done < <(jq -r '.entryPoints | to_entries[] | .value' manifest.json)
grep -q "moduleName: \"$id\"" Panel.qml || fail "Panel.qml moduleName does not match '$id'"

grep -E '^[0-9a-f]{64}  ' ui.lock | sha256sum -c --quiet || fail "a kit file does not match ui.lock (run scripts/sync-ui.sh)"
for f in Conduit*.qml; do grep -q -E "^[0-9a-f]{64}  $f$" ui.lock || fail "$f is not listed in ui.lock"; done

for f in i18n/*.json; do
  extra=$(jq -r --slurpfile en i18n/en.json 'keys[] | select(. as $k | ($en[0] | has($k)) | not)' "$f")
  [[ -z $extra ]] || fail "$f has keys that are not in en.json: $extra"
done

# Layout rules: popup width and the spacing scale.
scripts/layout-check.sh || fail "Panel.qml breaks the layout rules"

for s in scripts/*.sh; do bash -n "$s" || fail "$s has a syntax error"; done
if command -v shellcheck >/dev/null; then shellcheck -x scripts/*.sh || fail "shellcheck found problems"; fi
if command -v node >/dev/null; then node --test tests/model.test.js >/dev/null || fail "unit tests failed"; fi

qmllint_bin=""
for c in qmllint6 qmllint /usr/lib/qt6/bin/qmllint /usr/lib/x86_64-linux-gnu/qt6/bin/qmllint; do
  if command -v "$c" >/dev/null 2>&1; then qmllint_bin=$(command -v "$c"); break; fi
done
if [[ -n $qmllint_bin ]]; then
  timeout 120 "$qmllint_bin" ./*.qml >/dev/null 2>&1 || fail "qmllint reported a problem (run: qmllint ./*.qml)"
elif [[ ${REQUIRE_QMLLINT:-} == 1 ]]; then
  fail "qmllint is required but not installed"
fi
echo "check: ok ($id)"
