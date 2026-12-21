#!/usr/bin/env bash
# FS IDs: FS-110 FS-940 FS-980 FS-981
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workspace_root="$(cd "${repo_root}/.." && pwd)"
# shellcheck source=../network-labs/tests/lib/model-fixture.sh
source "${repo_root}/../network-labs/tests/lib/model-fixture.sh"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/render-cache-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
cache_dir="${tmp}/cache"
bundle_a="${tmp}/bundle-a.json"
bundle_b="${tmp}/bundle-b.json"

example="${workspace_root}/network-labs/examples/single-wan-uplink-static-egress"
build_example_bundle "$example" "$bundle_a"

alt_example="${tmp}/alt-example"
mkdir -p "$alt_example"
cp "${example}/intent.nix" "${alt_example}/intent.nix"
sed 's/br-uplink0/br-uplink0-alt/g' "${example}/inventory-nixos.nix" > "${alt_example}/inventory-nixos.nix"
build_example_bundle "$alt_example" "$bundle_b"

mapfile -t override_flags < <(network_local_override_flags)
export RENDER_CACHE_NIX_FLAGS="${override_flags[*]}"

now_ms() { date +%s%3N; }
run_cache() {
  local label="$1" bundle="$2" out="$3"
  local start end
  start="$(now_ms)"
  RENDER_CACHE_DIR="${cache_dir}" "${repo_root}/scripts/render-cache.sh" \
    --repo "${repo_root}" --bundle "$bundle" --host lab-host --output "$out" \
    2>"${tmp}/${label}.log"
  end="$(now_ms)"
  printf '%s\n' "$((end - start))"
}

miss_ms="$(run_cache miss-a "$bundle_a" "${tmp}/out-a1.json")"
grep -q '^RENDER_CACHE=miss ' "${tmp}/miss-a.log" || { cat "${tmp}/miss-a.log" >&2; exit 1; }
hit_ms="$(run_cache hit-a "$bundle_a" "${tmp}/out-a2.json")"
grep -q '^RENDER_CACHE=hit ' "${tmp}/hit-a.log" || { cat "${tmp}/hit-a.log" >&2; exit 1; }
cmp -s "${tmp}/out-a1.json" "${tmp}/out-a2.json" || { echo "cache hit changed rendered output" >&2; exit 1; }

changed_ms="$(run_cache miss-b "$bundle_b" "${tmp}/out-b.json")"
grep -q '^RENDER_CACHE=miss ' "${tmp}/miss-b.log" || { cat "${tmp}/miss-b.log" >&2; exit 1; }
if cmp -s "${tmp}/out-a1.json" "${tmp}/out-b.json"; then
  echo "changed model artifact reused stale rendered output" >&2
  exit 1
fi
python3 - "${tmp}/out-a1.json" "${tmp}/out-b.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
assert a["containerNames"] == b["containerNames"]
assert a["containers"] != b["containers"] or a["netdevNames"] != b["netdevNames"], "changed bridge did not affect rendered host"
PY

python3 - "$miss_ms" "$hit_ms" "$changed_ms" <<'PY'
import sys
miss, hit, changed = map(int, sys.argv[1:4])
if not (hit < miss and hit < 5000):
    raise SystemExit(f"FAIL render cache timing: hit={hit}ms miss={miss}ms changed={changed}ms")
print(f"PASS render cache: miss={miss}ms hit={hit}ms changed={changed}ms (hit reuses, changed invalidates)")
PY
