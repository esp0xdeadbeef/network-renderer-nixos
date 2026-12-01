#!/usr/bin/env bash
# no-inference-guard.sh -- a renderer may not manufacture a fact upstream never published.
#
# WHY THIS IS A SCRIPT AND NOT A PARAGRAPH
# ----------------------------------------
# The rule "the renderer must not invent model facts" has been written down for a
# while, and it has been broken repeatedly in the same three shapes:
#
#   * splitting a canonical string to recover a field (splitString "::" id, then
#     treating the parts as enterprise/site/name);
#   * pattern-matching a name (hasPrefix "overlay-", a regex over a target id) and
#     calling the match the fact;
#   * defaulting a missing fact (`or "core"`, `or {}`, `or false`) so the render
#     computes and the gap only shows at runtime.
#
# Each one let a lane "make progress" while the owning layer still had not
# published the fact, which is exactly the evasion the boundary exists to stop.
# Prose did not stop it; a red build does.
#
# WHAT IT CHECKS
# --------------
# Only the inference shapes above, in the renderer's own source (not tests, not
# fixtures). Every hit must either be removed or listed in
# scripts/no-inference-guard-allowlist.tsv with a reason, so an exception is a
# reviewed artifact in the diff.
#
# The allowlist is a FILE, not an inline comment: inline `# guard-ok:` markers are
# stripped by the nix formatter hook (they were committed as blank lines and the
# check went red on the next machine), and an exemption that does not survive
# formatting does not mean anything.
#
# Exit status: 0 clean, 1 violations, 2 usage/setup error.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: no-inference-guard.sh [--repo DIR] [--paths DIR...]

  --repo DIR     renderer repository root (default: repo containing this script)
  --paths DIR... source directories to scan (default: s88 lib src)

Checks the renderer for re-derivation of facts it must be handed:
  1. splitting a canonical identity string to recover a field
  2. deriving a fact from a name prefix/suffix/regex over a target id
  3. defaulting a missing canonical fact with `or "<literal>"`

Exemptions live in scripts/no-inference-guard-allowlist.tsv (tab separated:
path, exact pattern, reason).
EOF
}

repo=""
paths=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) repo="${2:?--repo needs a directory}"; shift 2 ;;
    --paths) shift; while [[ $# -gt 0 && "$1" != --* ]]; do paths+=("$1"); shift; done ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 2 ;;
  esac
done

if [[ -z "${repo}" ]]; then
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
if [[ ! -d "${repo}" ]]; then
  echo "no-inference-guard: not a directory: ${repo}" >&2
  exit 2
fi

if [[ ${#paths[@]} -eq 0 ]]; then
  for candidate in s88 lib src; do
    [[ -d "${repo}/${candidate}" ]] && paths+=("${candidate}")
  done
fi
if [[ ${#paths[@]} -eq 0 ]]; then
  echo "no-inference-guard: none of s88/, lib/, src/ exists under ${repo}" >&2
  exit 2
fi

# Patterns are deliberately narrow: each is a shape that appears when a fact is
# being recovered rather than read.
patterns=(
  'splitString\s+"-"'
  'splitString\s+"::"'
  'elemAt\s*\(\s*(lib\.|builtins\.)?splitString'
  'hasPrefix\s+"(overlay|ovl-|core|access|policy|pol-|tenant|upstream|downstream|downstr|down-|up-|gen-)'
  'hasSuffix\s+"-(core|access|policy|tenant)\b'
  'match\s+"\.\*-(core|access|policy|tenant)'
  '(roles|role)\.(primary|holds)\s+or\s+"'
  'runtimeTarget\.role\s+or\s+"'
)

# Reviewed exemptions: <path relative to repo>\t<exact pattern>\t<reason>.
allowlist="${repo}/scripts/no-inference-guard-allowlist.tsv"
allowlisted() {
  local rel="$1" pattern="$2"
  [[ -f "${allowlist}" ]] || return 1
  while IFS=$'\t' read -r a_path a_pattern a_reason; do
    [[ -z "${a_path}" ]] && continue
    [[ "${a_path}" == \#* ]] && continue
    if [[ "${a_path}" == "${rel}" && "${a_pattern}" == "${pattern}" && -n "${a_reason:-}" ]]; then
      return 0
    fi
  done < "${allowlist}"
  return 1
}

violations=0
report() {
  local file="$1" line="$2" shape="$3" text="$4"
  printf '%s:%s: %s\n' "${file}" "${line}" "${text}"
  printf '    shape: %s\n' "${shape}"
  printf '    fix:   publish the fact upstream (schema -> realization model -> CPM) and read it here.\n'
  printf '           If it genuinely is not a model fact, add a reviewed line to\n'
  printf '           scripts/no-inference-guard-allowlist.tsv with the reason.\n'
  violations=$((violations + 1))
}

for dir in "${paths[@]}"; do
  [[ -d "${repo}/${dir}" ]] || continue
  while IFS= read -r file; do
    case "${file}" in
      */tests/*|*/fixtures/*|*/test-*|*-test.nix) continue ;;
    esac
    for pattern in "${patterns[@]}"; do
      while IFS= read -r hit; do
        lineno="${hit%%:*}"
        rest="${hit#*:}"
        text="${rest#*:}"
        rel="${file#"${repo}/"}"
        if allowlisted "${rel}" "${pattern}"; then
          continue
        fi
        report "${file}" "${lineno}" "${pattern}" "${text}"
      done < <(grep -nE -- "${pattern}" "${file}" 2>/dev/null || true)
    done
  done < <(find "${repo}/${dir}" -type f -name '*.nix' 2>/dev/null)
done

if [[ ${violations} -gt 0 ]]; then
  echo >&2
  echo "FAIL no-inference-guard: ${violations} inference site(s) in renderer source" >&2
  echo "A renderer may not recover a model fact by splitting, pattern-matching or defaulting it." >&2
  exit 1
fi

echo "PASS no-inference-guard: no fact re-derivation in renderer source"
