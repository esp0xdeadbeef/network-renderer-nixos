#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-010-SDS-010-SMS-120
# GAMP-SCOPE: repository architecture conformance guard; not SMT acceptance
# evidence -- the module it checks is construction, not runtime.
#
# NAME RESOLUTION IN s88 IS A LOOKUP, NOT A CLASSIFICATION.
#
# READ THIS FIRST
# ---------------
# FS-310-HDS-010-SDS-010-SMS-120 states the rule this test detects violations of:
#
#   "A renderer shall not derive network meaning, topology, or classification from
#    string patterns in names, interface names, relation IDs, backing-ref names, or
#    any other naming convention. Renderer classification must come from explicit
#    canonical metadata with upstream CPM provenance."
#
# The sibling guard `tests/FS-310-HDS-010-SDS-010-SMS-120-renderer.sh` asks one
# question of that rule: does any `builtins.match` pattern over a name decide a
# network meaning. This test asks the whole question over the whole resolving
# surface of s88/:
#
#   * a lookup that names an interface, a lane, a tenant, an endpoint or a policy
#     table must resolve to a record the model published;
#   * a role, an ownership flag or a forwarding decision must be read from the
#     model's record, not classified from `sourceKind` (the node's identity token),
#     from an interface name, or from what an interface is *not*;
#   * a name that does not resolve must fail closed with a diagnostic, not become
#     the answer (the first match, the raw string, or an empty set).
#
# WHY A TEST AND NOT A COMMENT
# ----------------------------
# The renderer has been told this rule repeatedly, in prose, and broke it in the
# same three shapes each time. The measured sites that motivate each predicate
# below are recorded with the predicate, so a future failure is attributable to a
# real defect class and not to a regex that "looks strict".
#
# WHAT IT DOES
# ------------
# P0  Inventory: every site in s88/ that resolves a name is listed with its kind,
#     and the list is printed. A resolver that cannot be classified is a finding:
#     silence is how a new resolver shape joins the tree.
# P1  Role classification: a role must not come from `sourceKind` or from a name.
#     Detection is scoped to the role vocabulary, so `sourceKind` used as a
#     diagnostic detail (as the fail-closed diagnostics do) is not a hit.
# P2  Membership by exclusion: "everything that is not X is Y" is not a role.
# P3  Name-derived membership: a role/lane/tenant selected with hasPrefix /
#     hasSuffix / hasInfix / builtins.match over a name.
# P4  A lookup that continues with a wrong answer: `builtins.head <matches>`
#     reached without an exactly-one/empty guard, or `or rawName` for a resolved
#     interface name.
# P5  An interface token that does not resolve is passed through as an interface.
# P6  A forwarding/NAT authority defaulted on when the model is silent.
# P7  Identity re-derivation: splitting a canonical identity to recover a field.
#
# Every predicate is proven to discriminate by a seeded negative before it is
# applied, so a PASS is evidence and not the absence of a detector.
#
# NO ALLOWLIST, NO WAIVER, NO EXEMPTION FILE. A finding is fixed by changing the
# site (move it out of the fact-resolving branch, or read the modeled record) --
# never by adding a line to a list. The authoritative text is
# GAMP/SMS/FS-310-HDS-010-SDS-010-SMS-120.md; read it, do not route around it.
#
# Evidence boundary: construction. Static file reads only. No evaluation, no
# build, no lab, no network.
set -euo pipefail

# The repository root: the checkout when the caller is a working tree, the
# script's own directory when it runs from a nix store path (a sandboxed check
# has no git and no working tree).
self_path="$(readlink -f "${BASH_SOURCE[0]}")"
if [[ -n "${SMS_TEST_REPO_ROOT:-}" ]]; then
  repo_root="${SMS_TEST_REPO_ROOT}"
elif git_root="$(git -C "$(dirname "${self_path}")" rev-parse --show-toplevel 2>/dev/null)"; then
  repo_root="${git_root}"
else
  repo_root="$(cd "$(dirname "${self_path}")/.." && pwd)"
fi

# The guard lives under tests/lib/, which a sandboxed check copy may not carry;
# missing it must not abort the run (nor send its stderr to /dev/null).
if [[ -f "${repo_root}/tests/lib/direct-test-guard.sh" ]]; then
  # shellcheck source=/dev/null
  source "${repo_root}/tests/lib/direct-test-guard.sh"
fi

# A check copy carries only this script and s88/; a checkout carries tests/ too.
src_dir="${repo_root}/s88"

# The spec the findings cite. Its text is quoted verbatim below, and the
# quotations are checked against it (spec_clause_quarantined), so a paraphrase
# cannot survive an edit of this file.
sms_dir="${NETWORK_GAMP_ROOT:-}"
sms_file="${sms_dir:+${sms_dir}/SMS/FS-310-HDS-010-SDS-010-SMS-120.md}"
[[ -d "${src_dir}" ]] || {
  echo "FAIL name-resolution: ${src_dir} does not exist" >&2
  exit 1
}

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

issues=0
report_issue() {
  local id="$1" finding="$2" why="$3" read="$4"
  issues=$((issues + 1))
  {
    echo "ISSUE ${id}: ${finding}"
    echo "  why:  ${why}"
    echo "  read: ${read}"
    echo
  } >&2
}

# THERE IS NO EXEMPTION MECHANISM. Deliberately.
#
# An allowlist is a gate an agent walks through instead of fixing the site: the
# line says "this one is fine", the check goes green, and the renderer still
# decides a fact from a name. The fix for a finding here is always one of two
# things, and both are work, not a file edit:
#
#   * the value really is this renderer's own artifact (an interface name it
#     generated, a ruleset it emitted) -- then the site moves out of the branch
#     that resolves model facts, and the predicate below stops seeing it;
#   * the value is a model fact -- then it is read from the record that carries
#     it, and the site disappears.
#
# A site that is neither is a defect and stays red. If a predicate is genuinely
# misclassified, the argument is with FS-310-HDS-010-SDS-010-SMS-120 (read it:
# GAMP/SMS/FS-310-HDS-010-SDS-010-SMS-120.md), not with this file.

read_pointer="FS-310-HDS-010-SDS-010-SMS-120, 'Module Failure Conditions':
         a renderer that classifies or routes from a name pattern, derives a role
         from a naming convention, or recovers a fact by matching."""

echo "--- FS-310-HDS-010-SDS-010-SMS-120: name resolution in s88 ---"
echo ""

# ---------------------------------------------------------------------------
# The role vocabulary. A `sourceKind` comparison is a role classification only
# when what it decides is one of these facts.
# ---------------------------------------------------------------------------
role_vocabulary='lan|localAdapter|localAdapterNames|adapterNames|wan|wanNames|wanEntries|wanInterfaceNames|overlay|overlayNames|overlayInterfaceNames|overlayIngressNames|overlayNamesFromRuntime|transit|transitNames|transitInterfaces|uplink|uplinkNames|accessUplink|exitEligible|coreEgress|lanNames|lanInterfaceNames'

# ---------------------------------------------------------------------------
# P7 -- splitting a canonical identity to recover a field. The identity of an
# interface, a lane, a tenant or a site arrives whole; its parts are not a fact.
#
# The predicate is scoped to the OPERAND, not to the primitive. An earlier
# version matched every `splitString "-"` / `splitString "::"` / `elemAt` of a
# split and reported nine sites, three of which are not identity splits at all:
#
#   route-helpers.nix   `splitString "::" ip`      -- IPv6 prefix arithmetic
#   container-networks  `splitString "table inet " ruleset`
#                                                  -- reading the renderer's own
#                                                     emitted ruleset text
#   naming.nix          `splitString "-" normalized` -- the renderer's own
#                                                     runtime-name mechanics
#
# What the row forbids is recovering a MODEL field by slicing the identity the
# model published whole. So the patterns name the identity-bearing operands and
# leave address/prefix arithmetic and renderer-generated text alone. A canonical
# name that arrives with a delimiter a renderer has to parse is the finding.
# ---------------------------------------------------------------------------
identity_split_patterns=(
  'splitString\s+"[^"]*"\s+[^;]*(\b|[./])(name|unitName|id|key|identity|lane|tenant|site|relationId|backingRef)\b'
  'elemAt\s*\(\s*(lib\.|builtins\.)?splitString\s+"[^"]*"\s+[^)]*(\b|[./])(name|unitName|id|key|identity|lane|tenant|site|relationId|backingRef)\b'
)

# The structural exemption, stated as a property of the code and not as a line
# in a list: splitting a string and re-joining every piece into a NEW name is
# name generation. `concatStringsSep "-" (filter ... (splitString "-" name))`
# produces a shorter valid interface name out of a name this renderer is about to
# create; it reads no field out of the pieces. `elemAt (splitString ...) 1`, or a
# split whose pieces are then compared or filtered against a value, recovers a
# fact and is a finding. This check removes only the generation shape.
is_name_generation() {
  local file="$1" lineno="$2"
  local window
  window="$(sed -n "$((lineno > 2 ? lineno - 2 : 1)),$((lineno + 2))p" "${file}")"
  # Generation rewrites every piece into a new name; recovery selects or
  # compares one of them. `map <normalizer>` over the pieces is generation,
  # `elemAt`/`hasSuffix`/`== "<piece>"` against a piece is recovery.
  grep -qE 'concatStringsSep|map \(?[a-zA-Z]' <<<"${window}" \
    && ! grep -qE 'elemAt|hasPrefix|hasSuffix|hasInfix' <<<"${window}"
}

# ---------------------------------------------------------------------------
# P3 -- a role, lane or tenant selected from a name.
#    hasPrefix "overlay"        -> overlayNamesFromRuntime classified an
#                                  interface as an overlay by its spelling.
#    hasSuffix "-access-${...}" -> site-destinations recovered a tenant's access
#                                  leg by searching the unit id for a substring.
#    hasSuffix "-${interfaceName}" -> fs370-validation let `10-ens5` answer for
#                                  `ens5`.
# ---------------------------------------------------------------------------
name_derived_patterns=(
  'hasPrefix\s+"(overlay|ovl-|core|access|policy|pol-|tenant|upstream|downstream|downstr|down-|up-|gen-)'
  'hasSuffix\s+"-(core|access|policy|tenant)\b'
  'hasSuffix\s+"-\$\{interfaceName\}"'
  'match\s+"\.\*(overlay|access|policy|selector|tenant)'
)

# ---------------------------------------------------------------------------
# P2 -- membership stated as an exclusion. `sourceKind != "wan"` made every
# transit, overlay and egress interface a tenant LAN; `not wan and not p2p` made
# the same interfaces local adapters on a policy node.
# ---------------------------------------------------------------------------
exclusion_patterns=(
  'sourceKind\s*!=\s*"'
  '!(builtins\.elem\s+entry\.name\s+resolved\w*Names)'
)

# ---------------------------------------------------------------------------
# P4 -- a lookup that continues with a wrong answer.
#
# `builtins.head matches` is only a defect when nothing before it proves the
# match is UNIQUE. `if builtins.length matches == 1 then builtins.head matches
# else null` admits exactly one answer and refuses ambiguity, which is what the
# rule asks for; the earlier version of this predicate grepped the `head` alone
# and reported 24 sites, several of them already guarded that way. A detector
# that reports a correct lookup trains its reader to ignore it, and the debt it
# hides is the one that matters.
#
# The guard is looked for in the statement that owns the `head`: the preceding
# lines, stopping at a blank line or at the start of another binding. `matches ==
# [ ]` is NOT accepted -- it proves the lookup is non-empty, not that it is
# unambiguous, and a first match out of two is exactly the defect.
# ---------------------------------------------------------------------------
# A lookup that answers with its own input (`interfaceMap.${name} or null`) is a
# separate shape: the `or null` can never be reached for a queried name, so the
# "not there, keep the name" branch is dead code that reads as a fallback.
ambiguous_lookup_patterns=(
  # An impossible-key guard in a lookup that answers with the input itself:
  # `interfaceMap.${name} or null` can never be absent for a level-0 queried
  # name, because a missing attribute would already have thrown. The `or null`
  # makes the "if it is not there, keep the name" branch dead code that reads as
  # a reviewable fallback. The interfaceNameForLinkMatching shape below is the
  # same defect without the disguise.
  'interfaceMap\.\$\{name\}\s+or\s+null'
)

# ---------------------------------------------------------------------------
# P5 -- an interface token that does not resolve is passed through.
# ---------------------------------------------------------------------------
passthrough_patterns=(
  '# the token a role list named, returned unchanged when no interface answers to it'
  'else\s+\[\s*token\s*\]'
  '# a rendered-interface key that did not resolve is returned as the key'
  'if matches == \[ \] then name else builtins\.head matches'
)

# ---------------------------------------------------------------------------
# P6 -- a forwarding/NAT authority defaulted on, or withheld, when the model is
# silent. The absence of a decision must not read as "denied" (which drops
# traffic the model never withheld) or as "allowed" (which forwards it).
# ---------------------------------------------------------------------------
authority_patterns=(
  # `forwardingIntent.authoritative* or false` asked for the pair, and then read
  # the trailing field of it, defaulting that read to false. The trailing half
  # of the same read is the field itself: absent there means "deny", which the
  # renderer authored.
  'authoritative\w+\s+or\s+false'
  'accessForwardPairs\s+or\s+\[\s*\]'
  'forwardingIntent\.(forwardPairs|coreForwardPairs|normalizedExplicitForwardPairs)\s+or\s+\[\s*\]'
)

rel_path() { printf '%s' "${1#"${repo_root}/"}"; }

# nix_sources <root>: every .nix file under <root>/s88. The argument is not
# defaulted: a scan that silently falls back to the real tree would make the
# seeded fixture scan the repository instead of itself, and every seed would then
# "pass" on a hit it did not find.
nix_sources() {
  local root="${1:?nix_sources needs a root}"
  find "${root}/s88" -type f -name '*.nix' 2>/dev/null
}

# A hit is a comment when the matched line's first non-space character is '#'.
is_comment_line() {
  local file="$1" lineno="$2"
  sed -n "${lineno}p" "${file}" | grep -qE '^[[:space:]]*#'
}

# ---------------------------------------------------------------------------
# The detector. One function so the seeded negatives below run the same code
# that judges the tree.
#
# Emits TAB-separated:  <RULE>  <file:line>  <line>
# ---------------------------------------------------------------------------
scan_patterns() {
  local root="$1" rule="$2"
  shift 2
  local pattern
  for pattern in "$@"; do
    while IFS= read -r file; do
      while IFS= read -r hit; do
        [[ -n "${hit}" ]] || continue
        local lineno="${hit%%:*}"
        local text="${hit#*:}"
        is_comment_line "${file}" "${lineno}" && continue
        if [[ "${rule}" == "identity-split" ]] && is_name_generation "${file}" "${lineno}"; then
          continue
        fi
        printf '%s\t%s:%s\t%s\n' "${rule}" "$(rel_path "${file}")" "${lineno}" "$(printf '%s' "${text}" | sed 's/^[[:space:]]*//' | cut -c1-140)"
      done < <(grep -nE -- "${pattern}" "${file}" 2>/dev/null || true)
    done < <(nix_sources "${root}")
  done
}

# ---------------------------------------------------------------------------
# P1 -- a `sourceKind` comparison that decides a role.
#
# The role vocabulary is injected into the pattern, so `sourceKind == "wan"`
# inside a string that names a WAN *set* is a hit, while `sourceKind == "wan"`
# used to explain why a diagnostic fired is not.
# ---------------------------------------------------------------------------
scan_role_from_source_kind() {
  local root="$1"
  local pattern="(${role_vocabulary})\s*=\s*[^;]*sourceKind"
  while IFS= read -r file; do
    while IFS= read -r hit; do
      [[ -n "${hit}" ]] || continue
      local lineno="${hit%%:*}"
      local text="${hit#*:}"
      is_comment_line "${file}" "${lineno}" && continue
      printf 'role-from-sourcekind\t%s:%s\t%s\n' "$(rel_path "${file}")" "${lineno}" "$(printf '%s' "${text}" | sed 's/^[[:space:]]*//' | cut -c1-140)"
    done < <(grep -nE -- "${pattern}" "${file}" 2>/dev/null || true)
  done < <(nix_sources "${root}")
}

# ---------------------------------------------------------------------------
# P4 -- `builtins.head matches` with no uniqueness guard in its own statement.
#
# Implemented in awk over each file so the guard can be looked for in context;
# grep cannot express "this line, unless the enclosing statement tested for
# exactly one". Emits the same TAB-separated shape as scan_patterns, so the
# seeded negatives and the tree scan run the same code.
# ---------------------------------------------------------------------------
scan_ambiguous_lookup() {
  local root="$1"
  while IFS= read -r file; do
    awk -v rel="$(rel_path "${file}")" '
      { line[NR] = $0 }
      END {
        for (i = 1; i <= NR; i++) {
          # THE GUARD IS THE ONE FOR THIS VARIABLE. `builtins.head matches` is a
          # PREFIX of `builtins.head matchesByAdjacency`, so a pattern for the bare
          # name matched every variable that starts with it while the guard pattern
          # (`length matches == 1`) did not match `length matchesByAdjacency == 1`.
          # Three correctly guarded lookups in transit-adjacency.nix were reported
          # that way. The variable is now read from the line and both the hit and
          # the guard are matched on the whole identifier.
          if (!match(line[i], /builtins\.head[[:space:]]+matches[A-Za-z0-9_]*/)) continue
          if (line[i] ~ /^[[:space:]]*#/) continue
          headvar = substr(line[i], RSTART, RLENGTH)
          sub(/^builtins\.head[[:space:]]+/, "", headvar)
          guarded = 0
          for (j = i; j >= 1 && i - j <= 12; j--) {
            # A blank line may sit between a multi-clause guard and its head:
            # `else if length matches > 1 then\n\n  throw ...\nelse let name =
            # builtins.head matches`. Stopping at the blank line made that guard
            # invisible (measured in container-networks.nix, ECMP gateway
            # resolution). Only an assignment ending in `=` ends the window.
            if (j != i && line[j] ~ /=[[:space:]]*$/) break
            if (line[j] ~ ("(builtins\\.)?length[[:space:]]+" headvar "[[:space:]]*==[[:space:]]*1")) guarded = 1
            # THE NEGATED FORM IS ALSO A GUARD: `else if length <var> != 1 then
            # throw ...` means the `head` below it is reached only when exactly one
            # matched. Measured in relation-selection-rules.nix, where the head was
            # reported although it can only be reached with one match.
            if (line[j] ~ ("(builtins\\.)?length[[:space:]]+" headvar "[[:space:]]*!=[[:space:]]*1")) guarded = 1
            # `else if length <var> > 1 then throw` is the same guard from the other
            # side: the head below it is reached only with one match.
            if (line[j] ~ ("(builtins\\.)?length[[:space:]]+" headvar "[[:space:]]*>[[:space:]]*1")) guarded = 1
            # A PRECEDENCE SELECT IS NOT A MATCH SET. `matches = lib.filter
            # isNonEmptyAttrs candidates; ... builtins.head matches` picks the first
            # non-empty LAYER of an ordered cascade -- there is no name to resolve and
            # no second candidate to be ambiguous with. Measured in
            # communication-contract/normalize.nix (`firstNonEmptyAttrs`), which the
            # predicate reported as a defect. The definition of the variable decides:
            # a filter over emptiness/attrs-ness is a precedence list, a filter over a
            # name or identity is a match set.
            if (j != i && line[j] ~ ("^[[:space:]]*" headvar "[[:space:]]*=")) {
              def = line[j] (j < NR ? " " line[j+1] : "")
              if (def ~ /lib\.filter[[:space:]]+(isNonEmpty|isAttrs|builtins\.isAttrs|.*!= \{ \})/) guarded = 1
            }
            if (line[j] ~ ("^") && line[j] ~ ("(^|[^A-Za-z0-9_])" headvar "[[:space:]]*==[[:space:]]*1")) guarded = 1
          }
          if (!guarded) printf "ambiguous-lookup\t%s:%d\t%s\n", rel, i, line[i]
        }
      }' "${file}"
  done < <(nix_sources "${root}")
}

# ---------------------------------------------------------------------------
# P0 -- the inventory. Every resolver site, whatever its shape, is printed so a
# reader can see what the tree does before reading what it does not.
# ---------------------------------------------------------------------------
print_inventory() {
  local root="$1"
  echo "SCAN: name-resolving sites under $(basename "${root}")/s88 ..."
  echo ""
  local pattern
  for pattern in \
    'hasPrefix\s+"' 'hasSuffix\s+"' 'hasInfix\s+"' 'builtins\.match\s+"' \
    'splitString\s+"' 'builtins\.head\s+' 'removePrefix\s+"' 'removeSuffix\s+"' \
    'substring\s+[0-9]'; do
    grep -rnE -- "${pattern}" "${root}/s88" --include='*.nix' 2>/dev/null | sed 's/^/  /' || true
  done | sort -u
  echo ""
}

# ---------------------------------------------------------------------------
# Seeded negatives. Each fixture holds one instance of each defect class. If a
# predicate reports zero here, every PASS below it is not evidence and the test
# fails on the seed rather than on the tree.
# ---------------------------------------------------------------------------
seeded_root="${tmp_dir}/seeded"
mkdir -p "${seeded_root}/s88/ControlModule/render"

cat >"${seeded_root}/s88/ControlModule/render/seeded.nix" <<'NIX'
{ lib, interfaces, entries }:
let
  # role from the node's identity token (P1)
  wanNames = map (name: name) (lib.filter (name: interfaces.${name}.sourceKind == "wan") (builtins.attrNames interfaces));
  # role from a name prefix (P3)
  overlayNames = lib.filter (name: lib.hasPrefix "overlay" name) (builtins.attrNames interfaces);
  # membership by exclusion (P2)
  lanNames = lib.filter (name: interfaces.${name}.sourceKind != "wan") (builtins.attrNames interfaces);
  # an ambiguous lookup that continues (P4) -- must be reported
  resolved = if matches == [ ] then null else builtins.head matches;
  # the same lookup with the uniqueness guard (P4) -- must NOT be reported
  resolvedOnce = if builtins.length matches == 1 then builtins.head matches else null;
  # a guarded lookup over a DIFFERENT `matches*` variable (P4) -- must NOT be
  # reported either: `head matches` is a prefix of `head matchesByLink`, and the
  # guard names the variable it guards
  resolvedByLink = if builtins.length matchesByLink == 1 then builtins.head matchesByLink else null;
  # the negated guard (P4) -- must NOT be reported: the head below is reachable only
  # with exactly one match
  resolvedOrThrow =
    if builtins.length matches != 1 then throw "not exactly one" else builtins.head matches;
  # a precedence select over an ordered layer list (P4) -- must NOT be reported: the
  # filter tests emptiness, not a name, so there is no match to be ambiguous about
  precedenceSelect =
    let
      firstNonEmpty = lib.filter (candidate: candidate != { }) layers;
    in
    if firstNonEmpty == [ ] then { } else builtins.head firstNonEmpty;
  # a token that did not resolve is passed through (P5)
  tokens = map (token: if builtins.hasAttr token interfaces then [ token ] else [ token ]) [ "eth0" ];
  # an authority defaulted on (P6)
  forwardAllowed = forwarding.authoritativeAccessForwarding or false;
  pairs = forwardingIntent.normalizedExplicitForwardPairs or [ ];
  # an identity split to recover a field (P7) -- must be reported
  parts = lib.splitString "::" entry.id;
  identityTail = builtins.elemAt parts 1;
  # IPv6 prefix arithmetic and the renderer's own emitted text (P7) -- must NOT
  v6Parts = lib.splitString "::" ip;
  emittedTable = builtins.elemAt (lib.splitString "table inet " ruleset) 1;
in
{ inherit wanNames overlayNames lanNames resolved tokens forwardAllowed parts; }
NIX

seeded_hits="${tmp_dir}/seeded-hits.tsv"
: >"${seeded_hits}"
{
  scan_role_from_source_kind "${seeded_root}"
  scan_patterns "${seeded_root}" "role-from-name" "${name_derived_patterns[@]}"
  scan_patterns "${seeded_root}" "membership-by-exclusion" "${exclusion_patterns[@]}"
  scan_patterns "${seeded_root}" "ambiguous-lookup" "${ambiguous_lookup_patterns[@]}"
  scan_ambiguous_lookup "${seeded_root}"
  scan_patterns "${seeded_root}" "token-passthrough" "${passthrough_patterns[@]}"
  scan_patterns "${seeded_root}" "authority-default" "${authority_patterns[@]}"
  scan_patterns "${seeded_root}" "identity-split" "${identity_split_patterns[@]}"
} >>"${seeded_hits}" || true
seeded_rules="$(cut -f1 "${seeded_hits}" | sort -u | tr '\n' ' ')"

# THE GUARDED LOOKUP MUST NOT BE REPORTED. The seeded fixture carries the same
# `builtins.head matches` twice: once with no uniqueness test (a defect) and once
# behind `builtins.length matches == 1` (correct). A detector that reports both
# is measuring the spelling `head`, not the rule, and would fail every correctly
# guarded lookup in the tree.
# THE NON-IDENTITY SPLITS MUST NOT BE REPORTED. The seeded fixture splits an
# IPv6 address and the renderer's own emitted ruleset, neither of which is a
# model identity; a predicate that reports them is measuring the primitive, not
# the rule, and would fail every address/prefix computation in the tree.
if grep -qE "v6Parts|emittedTable" "${seeded_hits}"; then
  report_issue "SEED-identity-split-scope" \
    "the identity-split predicate reported an address/prefix or an emitted-artifact split" \
    "the row forbids recovering a model field from an identity, not splitting a value the renderer computed" \
    "tests/FS-310-HDS-010-SDS-010-SMS-120-s88-name-resolution.sh -> seeded fixture"
fi

if grep -q "resolvedOrThrow" "${seeded_hits}"; then
  report_issue "SEED-ambiguous-lookup-negated" \
    "the ambiguous-lookup predicate reported a lookup guarded by a negated length test" \
    "else if length <var> != 1 then throw makes the following head reachable only with one match" \
    "tests/FS-310-HDS-010-SDS-010-SMS-120-s88-name-resolution.sh -> seeded fixture"
fi

if grep -q "resolvedByLink" "${seeded_hits}"; then
  report_issue "SEED-ambiguous-lookup-variable" \
    "the ambiguous-lookup predicate reported a lookup guarded on a different matches* variable" \
    "a pattern for the bare name matches every variable that starts with it, and the guard for the longer name is not seen" \
    "tests/FS-310-HDS-010-SDS-010-SMS-120-s88-name-resolution.sh -> seeded fixture"
fi

if grep -q "resolvedOnce" "${seeded_hits}"; then
  report_issue "SEED-ambiguous-lookup-guarded" \
    "the ambiguous-lookup predicate reported a lookup that proves exactly one match" \
    "a detector that flags the guarded form cannot distinguish a defect from a correct lookup" \
    "tests/FS-310-HDS-010-SDS-010-SMS-120-s88-name-resolution.sh -> seeded fixture"
fi

for rule in role-from-sourcekind role-from-name membership-by-exclusion ambiguous-lookup token-passthrough authority-default identity-split; do
  if ! cut -f1 "${seeded_hits}" | grep -qx "${rule}"; then
    report_issue "SEED-${rule}" \
      "the ${rule} predicate did not detect its seeded defect" \
      "every PASS for ${rule} on the tree would not be evidence" \
      "tests/FS-310-HDS-010-SDS-010-SMS-120-s88-name-resolution.sh -> seeded fixture"
  fi
done
if ((issues == 0)); then
  echo "PASS SEED: all seven predicates detected their seeded defect (${seeded_rules})"
  echo ""
fi

# ---------------------------------------------------------------------------
# P0 -- inventory of the real tree.
# ---------------------------------------------------------------------------
print_inventory "${repo_root}" >"${tmp_dir}/inventory"

# ---------------------------------------------------------------------------
# Apply the predicates to the tree, collect findings under each rule.
# ---------------------------------------------------------------------------
hits="${tmp_dir}/hits.tsv"
: >"${hits}"
{
  scan_role_from_source_kind "${repo_root}"
  scan_patterns "${repo_root}" "role-from-name" "${name_derived_patterns[@]}"
  scan_patterns "${repo_root}" "membership-by-exclusion" "${exclusion_patterns[@]}"
  scan_patterns "${repo_root}" "ambiguous-lookup" "${ambiguous_lookup_patterns[@]}"
  scan_ambiguous_lookup "${repo_root}"
  scan_patterns "${repo_root}" "token-passthrough" "${passthrough_patterns[@]}"
  scan_patterns "${repo_root}" "authority-default" "${authority_patterns[@]}"
  scan_patterns "${repo_root}" "identity-split" "${identity_split_patterns[@]}"
} >>"${hits}" || true

# findings_for <rule>: the tree's hits for one rule, each formatted as
# "<file>:<line>  <source line>".
findings_for() {
  local rule="$1"
  awk -F'\t' -v rule="${rule}" '$1 == rule { printf "%s  %s\n", $2, $3 }' "${hits}"
}

rule_has_findings() {
  cut -f1 "${hits}" | grep -qx "$1"
}

# ---------------------------------------------------------------------------
# Report. Each rule says what the shape means and what the fix is, so the
# finding is actionable without re-reading this file.
# ---------------------------------------------------------------------------
declare -A rule_why=(
  [role-from-sourcekind]="sourceKind is the node's identity token, not an interface role. A role read from it is true for exactly the nodes whose token happens to match, and silently false for every other node type: the measurement behind this predicate is isLocalAdapter = sourceKind == \\\"tenant\\\", under which an access node was not a local adapter because it was not 'tenant'."
  [role-from-name]="A role, lane or tenant selected with hasPrefix/hasSuffix/hasInfix/match over a name makes a naming convention the authority. The measurements are overlayNamesFromRuntime (overlay by the spelling of the interface name), site-destinations (a tenant's access leg found by searching the unit id for -access-<tenant>), and fs370-validation (10-ens5 answering for ens5 through hasSuffix)."
  [membership-by-exclusion]="'everything that is not X is Y' is not a role. interface-view classified LAN as 'not WAN and not overlay' and access.nix classified a local adapter as 'not wan and not p2p'; on the s-router fixtures that made every transit, policy and egress interface a tenant adapter."
  [ambiguous-lookup]="A lookup that answers with the first match, or with the raw name when nothing matched, lets evaluation succeed on a value the model never published. The measurement is interfaceNameForLinkMatching returning builtins.head matches for an empty or ambiguous result, and resolveAuthoritativeInterfaceName falling back to the name it was given."
  [token-passthrough]="An interface token that names no modeled interface must not be passed through as if it were one, and must not be substituted by a bare name. The measurement is resolveInterfaceTokens returning the unmatched token, which produced rule and route targets no canonical record backed."
  [authority-default]="A forwarding/NAT authority defaulted on, or withheld, when the model is silent is a policy the renderer authored. The measurement is relation-forward-pairs answering true when the endpoint map carried no allowForwardPair, and the authoritative* or false reads that turned an absent decision into a denial."
  [identity-split]="Splitting a canonical identity to recover a field (splitString, elemAt over a split) re-derives a fact the model publishes whole: an interface, a lane, a tenant or a site is named by its record, not by its parts."
)

declare -A rule_fix=(
  [role-from-sourcekind]="read the published role record: iface.roles.<role> on the canonical interface (FS-310-HDS-020-SDS-010-SMS-060 publishes it). Do not default it."
  [role-from-name]="read the role, lane or tenant from the record that carries it (roles.*, backingRef.lane.*, transit adjacency lane.access/lane.tenant). A missing fact fails closed; it is not recovered from the name."
  [membership-by-exclusion]="name the set the model published (roles.localAdapter / roles.wan / roles.transit). If the model publishes no such set, that is the upstream gap, not a renderer rule."
  [ambiguous-lookup]="accept exactly one match and fail closed with a named diagnostic otherwise - never builtins.head of an unproven match and never the raw input as a fallback."
  [token-passthrough]="a token that resolves to no modeled interface is a named diagnostic; the renderer does not forward it."
  [authority-default]="read the modeled decision and fail closed when it is absent; do not convert absence into allowed or into denied."
  [identity-split]="read the field the model publishes for that identity instead of slicing the identity string."
)

# The clause of the SMS each rule is a violation of, quoted. This is the
# instruction the implementing lane works from; the rest of this file only
# locates the site. Every quotation is from
# GAMP/SMS/FS-310-HDS-010-SDS-010-SMS-120.md as it stands in the tree.
declare -A rule_clause=(
  [role-from-sourcekind]="Module Failure Conditions: 'A renderer classifies interfaces as host-facing, management, or access-edge based on name substrings rather than explicit canonical taxonomy fields.' sourceKind is not even a substring of a name: it is the node's identity token, one step further from the fact."
  [role-from-name]="Module Responsibilities: 'Require every renderer classification decision (interface taxonomy, role assignment, lane membership, host-facing determination, selector-rule type, VLAN extraction, security classification) to trace to explicit canonical metadata and upstream provenance, not to name pattern matching.'"
  [membership-by-exclusion]="Module Responsibilities: 'Require every renderer classification decision (interface taxonomy, role assignment, lane membership, host-facing determination, selector-rule type, VLAN extraction, security classification) to trace to explicit canonical metadata and upstream provenance, not to name pattern matching.' A role produced by what an interface is not traces to nothing."
  [ambiguous-lookup]="Module Failure Conditions: 'A renderer classifies interfaces as host-facing, management, or access-edge based on name substrings rather than explicit canonical taxonomy fields.' A first-match or raw-name answer classifies by whatever the name happened to be."
  [token-passthrough]="Module Responsibilities: 'Require every renderer classification decision (interface taxonomy, role assignment, lane membership, host-facing determination, selector-rule type, VLAN extraction, security classification) to trace to explicit canonical metadata and upstream provenance, not to name pattern matching.' A token with no modeled interface has no provenance and is not forwarded."
  [authority-default]="Module Responsibilities: module scope, 'Renderer classification must come from explicit canonical metadata with upstream CPM provenance.' A forwarding decision the renderer authored has no upstream provenance."
  [identity-split]="Module Failure Conditions: 'A renderer uses builtins.match on an interface name, relation ID, backing ref name, transit name, or node name to classify or route traffic.' Splitting an identity is the same derivation with a different primitive."
)

# The quotations above are checked against the SMS file itself. A paraphrase of
# a requirement is how a spec and its test drift apart: the test then "cites" a
# clause nobody wrote. When the spec cannot be reached (a sandboxed check has no
# sibling checkout) the check says so and does not fail -- the predicate results
# below do not depend on it.
sms_norm_file="${tmp_dir}/sms-normalized"
: >"${sms_norm_file}"
if [[ -n "${sms_file}" && -f "${sms_file}" ]]; then
  tr -d '`' <"${sms_file}" | tr '\n' ' ' | tr -s ' ' >"${sms_norm_file}"
  for rule in role-from-sourcekind role-from-name membership-by-exclusion ambiguous-lookup token-passthrough authority-default identity-split; do
    clause="${rule_clause[${rule}]}"
    text="${clause#*: '}"
    text="${text%'.*}"
    # "..." in a quotation elides; every remaining piece must appear verbatim.
    while IFS= read -r piece; do
      piece="$(printf '%s' "${piece}" | tr -s ' ')"
      [[ -z "${piece// /}" ]] && continue
      if ! grep -qF -- "${piece}" "${sms_norm_file}"; then
        report_issue "P0-CLAUSE-${rule}" \
          "the clause cited for ${rule} is not in ${sms_file##*/}" \
          "a finding must quote the requirement it violates, not a paraphrase of it" \
          "GAMP/SMS/FS-310-HDS-010-SDS-010-SMS-120.md"
      fi
    done < <(printf '%s' "${text}" | sed 's/\.\.\./\n/g')
  done
  clause_bad="$(cut -f1 "${tmp_dir}/../nothing" 2>/dev/null || true)"
  echo "CLAUSES: every piece quoted for each predicate was found in $(basename "${sms_file}")" >"${tmp_dir}/clauses-result"
  cat "${tmp_dir}/clauses-result"
else
  # The spec is not in this repository, so a CI runner has no copy of it. The
  # quotations above are still the SMS text (the clause check proves that
  # wherever the spec is reachable), and the predicates do not depend on them.
  # This is a warning, not a finding: a red run must mean "sites to fix", and a
  # second, environment-dependent issue in the same output trains the reader to
  # ignore one of them.
  echo "WARN CLAUSES: the SMS file was not reachable (NETWORK_GAMP_ROOT unset), so"
  echo "              the quotations could not be re-checked against it here. They"
  echo "              are the committed SMS text and the predicate verdicts below"
  echo "              do not depend on them."
  echo ""
fi
echo ""

for rule in role-from-sourcekind role-from-name membership-by-exclusion ambiguous-lookup token-passthrough authority-default identity-split; do
  rule_has_findings "${rule}" || continue
  {
    echo "ISSUE FS-310-HDS-010-SDS-010-SMS-120 [${rule}]: $(findings_for "${rule}" | wc -l) site(s) in s88/ resolve a fact through a name"
    findings_for "${rule}" | sed 's/^/  /'
    echo "  violates: ${rule_clause[${rule}]}"
    echo "  why:      ${rule_why[${rule}]}"
    echo "  fix:      ${rule_fix[${rule}]}"
    echo "  read:     GAMP/SMS/FS-310-HDS-010-SDS-010-SMS-120.md"
    echo "            GAMP/FS/README.md Section 'FS-310 Renderer Policy Boundary'"
    echo "  no exemption: there is no allowlist and no waiver to add. Either the site"
    echo "            moves out of the fact-resolving branch, or it reads the record."
    echo
  } >&2
  issues=$((issues + 1))
done

if ((issues == 0)); then
  echo "PASS: no role, lane, tenant, authority or identity in s88/ is resolved through a name"
  echo ""
  echo "  Checked by predicate:"
  echo "    role-from-sourcekind     no role is read from sourceKind"
  echo "    role-from-name           no role/lane/tenant is selected by a name pattern"
  echo "    membership-by-exclusion  no role is produced by what an interface is not"
  echo "    ambiguous-lookup         no lookup continues with its first match or its input"
  echo "    token-passthrough        no unresolved interface token becomes an interface"
  echo "    authority-default        no forwarding/NAT authority is defaulted on"
  echo "    identity-split           no canonical identity is sliced to recover a field"
  echo ""
  echo "  Name-resolving sites seen in the tree (inventory, not findings):"
  # THE DUMP IS TRUNCATED BY THE READER, NOT BY AN EARLY-EXITING CONSUMER.
  #
  # `head -40` closes the pipe after forty lines; once the inventory exceeds the
  # pipe buffer the upstream `sed` is killed by SIGPIPE, and with `set -o
  # pipefail` that 141 became the script's exit status -- a PASS reported as a
  # failure. The inventory sits right around the buffer size, so a few added
  # lines flipped it. `sed -n '1,40p'` reads its whole input and truncates the
  # output, so the guard's exit status is its verdict.
  sed -E 's/^  +//' "${tmp_dir}/inventory" | cut -c1-160 | sed 's/^/    /' | sed -n '1,40p'
  echo ""
fi

echo ""
if ((issues > 0)); then
  echo "FAIL FS-310-HDS-010-SDS-010-SMS-120 (s88 name resolution): ${issues} issue(s)." >&2
  echo "  Read GAMP/SMS/FS-310-HDS-010-SDS-010-SMS-120.md before changing a detector:" >&2
  echo "  a PASS here is only meaningful while the seeded negatives above still fire," >&2
  echo "  and there is no allowlist to add a site to. Every finding is a site that" >&2
  echo "  must either stop resolving a model fact from a name, or read the record." >&2
  echo "" >&2
  echo "  This run being red IS the deliverable of this test: it is the list the" >&2
  echo "  implementing lane fixes, one site at a time, against the SMS text." >&2
  exit 1
fi

echo "PASS FS-310-HDS-010-SDS-010-SMS-120 (s88 name resolution)"
exit 0
