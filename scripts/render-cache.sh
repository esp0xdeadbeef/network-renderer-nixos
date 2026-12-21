#!/usr/bin/env bash
# Content-addressed cache for a renderer evaluation result.
#
# The renderer returns a NixOS configuration attribute set directly through
# libBySystem.<system>.renderer.canonical.hostConfiguration; this wrapper
# serializes the test-visible projection of that attrset and reuses it only
# when the model artifacts (canonical bundle + optional platform binding), host,
# and renderer source identity are unchanged.
#
# Usage:
#   scripts/render-cache.sh --bundle FILE [--binding FILE] --host NAME --output FILE
# Options:
#   --repo DIR       renderer checkout (default: this script's parent directory)
#   --system SYS     nix system (default: x86_64-linux)
#   --cache-dir DIR  cache root (default: ${XDG_CACHE_HOME:-$HOME/.cache}/network-renderer-nixos)
#   --force          ignore an existing cache entry (measured cold evaluation)
# Environment:
#   RENDER_CACHE_NIX_FLAGS  extra flags passed to `nix eval` (e.g. local overrides)
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${script_dir}/.."
bundle=""
binding=""
host=""
output=""
system="x86_64-linux"
cache_root="${RENDER_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/network-renderer-nixos}"
force=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) repo="$(cd "$2" && pwd)"; shift 2 ;;
    --bundle) bundle="$2"; shift 2 ;;
    --binding) binding="$2"; shift 2 ;;
    --host) host="$2"; shift 2 ;;
    --output) output="$2"; shift 2 ;;
    --system) system="$2"; shift 2 ;;
    --cache-dir) cache_root="$2"; shift 2 ;;
    --force) force=1; shift ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "render-cache: unknown argument: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$bundle" && -f "$bundle" ]] || { echo "render-cache: --bundle FILE is required and must exist" >&2; exit 2; }
[[ -n "$host" ]] || { echo "render-cache: --host NAME is required" >&2; exit 2; }
if [[ -n "$binding" && ! -f "$binding" ]]; then
  echo "render-cache: --binding FILE does not exist: $binding" >&2
  exit 2
fi
repo="$(cd "$repo" && pwd)"
host_input="$host"
bundle_input="$bundle"
binding_input="$binding"

mkdir -p "$cache_root"

content_fingerprint() {
  local file="$1"
  sha256sum "$file" | awk '{print $1}'
}

source_fingerprint() {
  (
    cd "$repo"
    {
      printf 'flake.lock\n'
      sha256sum flake.nix flake.lock 2>/dev/null || true
      git rev-parse HEAD 2>/dev/null || true
      git diff HEAD --binary -- s88 lib flake.nix flake.lock scripts/nix 2>/dev/null || true
      git ls-files -z -co --exclude-standard -- s88 lib scripts/nix 2>/dev/null \
        | LC_ALL=C sort -z \
        | xargs -0 -r sha256sum
    } | sha256sum | awk '{print $1}'
  )
}

key="$({
  printf 'host=%s\n' "$host_input"
  printf 'system=%s\n' "$system"
  printf 'bundle=%s\n' "$(content_fingerprint "$bundle_input")"
  if [[ -n "$binding_input" ]]; then
    printf 'binding=%s\n' "$(content_fingerprint "$binding_input")"
  else
    printf 'binding=none\n'
  fi
  printf 'renderer=%s\n' "$(source_fingerprint)"
  printf 'nix=%s\n' "$(nix --version)"
} | sha256sum | awk '{print $1}')"

cache_file="${cache_root}/${key}.json"

if [[ "$force" -eq 0 && -s "$cache_file" ]]; then
  if [[ -n "$output" ]]; then
    tmp_output="${output}.tmp.$$"
    cp -f "$cache_file" "$tmp_output"
    mv -f "$tmp_output" "$output"
  else
    cat "$cache_file"
  fi
  printf 'RENDER_CACHE=hit key=%s\n' "$key" >&2
  exit 0
fi

rm -f "$cache_file"
tmp_dir="$(mktemp -d "${TMPDIR:-/var/tmp}/render-cache.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
fresh="${tmp_dir}/fresh.json"

export RENDER_CACHE_REPO="$repo"
export RENDER_CACHE_BUNDLE="$(cd "$(dirname "$bundle_input")" && pwd)/$(basename "$bundle_input")"
if [[ -n "$binding_input" ]]; then
  export RENDER_CACHE_BINDING="$(cd "$(dirname "$binding_input")" && pwd)/$(basename "$binding_input")"
else
  export RENDER_CACHE_BINDING=""
fi
export RENDER_CACHE_HOST="$host_input"
export RENDER_CACHE_SYSTEM="$system"

read -r -a extra_nix_flags <<<"${RENDER_CACHE_NIX_FLAGS:-}"
nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file \
  "${extra_nix_flags[@]}" \
  "path:${repo}#libBySystem.${system}" \
  --apply '
  lib: let
    bundle = builtins.fromJSON (builtins.readFile (builtins.getEnv "RENDER_CACHE_BUNDLE"));
    bindingFile = builtins.getEnv "RENDER_CACHE_BINDING";
    binding = if bindingFile == "" then null else builtins.fromJSON (builtins.readFile bindingFile);
    hostName = builtins.getEnv "RENDER_CACHE_HOST";
    rendererInput =
      { inherit bundle hostName; }
      // (if binding == null then { } else { platformBinding = binding; });
    config = lib.renderer.canonical.hostConfiguration rendererInput;
    projection = import (builtins.getEnv "RENDER_CACHE_REPO" + "/scripts/nix/render-config-projection.nix") {
      inherit config;
    };
  in projection
  ' > "$fresh"

python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$fresh"
tmp_cache="${cache_file}.tmp.$$"
cp -f "$fresh" "$tmp_cache"
mv -f "$tmp_cache" "$cache_file"

if [[ -n "$output" ]]; then
  tmp_output="${output}.tmp.$$"
  cp -f "$fresh" "$tmp_output"
  mv -f "$tmp_output" "$output"
else
  cat "$fresh"
fi
printf 'RENDER_CACHE=miss key=%s\n' "$key" >&2
