#!/usr/bin/env bash
# GAMP-SCOPE: construction-test
#
# Fail-closed defaults for the firewall emitter.
#
# A default that allows is a default that fails open: a caller that forgets to
# state a policy, or a model fact that arrives without an action, silently
# becomes an accept. Every such default in the emitter now resolves to drop, and
# an explicit accept has to be stated by whoever means it.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

fail() {
  echo "FAIL firewall-fail-closed-defaults: $*" >&2
  exit 1
}

result="$(
  REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
    let
      root = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + root);
      lib = flake.inputs.nixpkgs.lib;
      render = import (root + "/s88/ControlModule/firewall/emission/render-ruleset.nix") {
        inherit lib;
      };

      pair = extra: { "in" = [ "eth0" ]; out = [ "eth1" ]; match = "meta l4proto tcp"; } // extra;

      # No policies stated at all: every chain hook must default to drop.
      noPolicies = render { forwardPairs = [ ]; };
      # An explicit accept must still be honoured.
      explicitAccept = render {
        inputPolicy = "accept";
        outputPolicy = "accept";
        forwardPairs = [ (pair { action = "accept"; }) ];
      };
      noAction = render { forwardPairs = [ (pair { }) ]; };
      unknownAction = render { forwardPairs = [ (pair { action = "permit"; }) ]; };
      denyAction = render { forwardPairs = [ (pair { action = "deny"; }) ]; };
      allowAction = render { forwardPairs = [ (pair { action = "allow"; }) ]; };

      count = needle: haystack: builtins.length (lib.filter (s: lib.hasInfix needle s) (lib.splitString "\n" haystack));
      # The rule the probe pair produced, isolated from the emitter own preamble
      # rules (the loopback and conntrack accepts), which are not under test.
      pairLines =
        text: lib.filter (line: lib.hasInfix "iifname \"eth0\"" line) (lib.splitString "\n" text);
      pairDrops = text: let lines = pairLines text; in lines != [ ] && lib.all (line: lib.hasInfix " drop" line && !(lib.hasInfix " accept" line)) lines;
      pairAccepts = text: let lines = pairLines text; in lines != [ ] && lib.all (line: lib.hasInfix " accept" line) lines;
    in
    {
      defaultDropHooks = count "policy drop;" noPolicies;
      defaultAcceptHooks = count "policy accept;" noPolicies;
      noActionDrops = pairDrops noAction;
      unknownActionDrops = pairDrops unknownAction;
      denyDrops = pairDrops denyAction;
      allowAccepts = pairAccepts allowAction;
      explicitAcceptHonoured =
        count "policy accept;" explicitAccept == 2 && pairAccepts explicitAccept;
    }
  '
)" || fail "nix eval of the fail-closed probe failed"

get() {
  local file
  file="$(mktemp)"
  printf '%s' "${result}" >"${file}"
  _jq -r ".$1" "${file}"
  rm -f "${file}"
}

# 1. Unstated policies are drop. The emitter writes three filter hooks
#    (input, forward, output); all three must be drop.
[[ "$(get defaultDropHooks)" -eq 3 ]] \
  || fail "expected all 3 filter hooks to default to 'policy drop', got $(get defaultDropHooks)"
[[ "$(get defaultAcceptHooks)" -eq 0 ]] \
  || fail "an unstated policy defaulted to 'policy accept'"

# 2. A forward pair without an action is a drop, not an accept.
[[ "$(get noActionDrops)" == "true" ]] || fail "a forward pair with no action did not default to drop"

# 3. An unrecognised action is a drop. Emitting it verbatim would either fail to
#    parse or leave a hole; fail closed instead.
[[ "$(get unknownActionDrops)" == "true" ]] \
  || fail "an unrecognised action did not default to drop"

# 4. Explicit verdicts still work in both directions.
[[ "$(get denyDrops)" == "true" ]] || fail "an explicit deny no longer produces drop"
[[ "$(get allowAccepts)" == "true" ]] || fail "an explicit allow no longer produces accept"
[[ "$(get explicitAcceptHonoured)" == "true" ]] \
  || fail "an explicitly configured accept policy was overridden"

pass "firewall-fail-closed-defaults: unstated policies and actions resolve to drop, explicit verdicts still honoured"

# --- static audit -----------------------------------------------------------
# The dynamic probe above only covers render-ruleset.nix. The violation class is
# wider than one file, so scan every emission source in the repository: a new
# emitter, or a new default added to an old one, must not be able to ship
# fail-open.
scan_root="${repo_root}/s88"

# 1. A verdict derived from absent input must not default to accept.
fail_open_defaults="$(
  grep -rn --include='*.nix' -E '(\?|or|else)[[:space:]]+"(accept|allow)"' "${scan_root}" \
    | grep -v '/tests/' || true
)"
if [[ -n "${fail_open_defaults}" ]]; then
  echo "${fail_open_defaults}" >&2
  fail "verdict defaults that allow are still present (see above)"
fi

# 2. A filter chain the renderer hooks on forward or input must default to drop.
#    nat/route/mangle chains and the output chain (host-originated traffic) are
#    deliberately excluded: this check is about traffic the renderer forwards or
#    accepts on behalf of someone else.
# A chain hooked with `priority mangle` carries mutation rules (MSS clamping),
# not verdicts. nft only allows hooking a filter chain, so such a chain must be
# `policy accept` or it would drop every packet it does not rewrite. That is a
# passthrough, not a security default, so it is the one exemption.
fail_open_hooks="$(
  python3 - "${scan_root}" <<'PYSCAN'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
pattern = re.compile(r"type filter hook (forward|input).*policy accept")
bad = []
for path in sorted(root.rglob("*.nix")):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if pattern.search(line) and "priority mangle" not in line:
            bad.append(f"{path}:{number}: {line.strip()}")
print("\n".join(bad))
PYSCAN
)"
if [[ -n "${fail_open_hooks}" ]]; then
  echo "${fail_open_hooks}" >&2
  fail "a filter chain hooked on forward/input defaults to accept (see above)"
fi

pass "firewall-fail-closed-defaults: no fail-open verdict defaults or hook policies in s88"

# --- layer authority --------------------------------------------------------
# FS/README: "A renderer consumes only the validated canonical realization
# bundle ... they do not invent, duplicate, or obtain network meaning from
# another source." The fallback that reconstructed canonicalSites from the plain
# CPM is therefore a wrong-layer violation, and it must fail rather than let a
# degraded bundle render successfully.
cc_json="$(
  REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
    let
      root = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + root);
      lib = flake.inputs.nixpkgs.lib;
      render = import (root + "/s88/ControlModule/firewall/lookup/communication-contract.nix");
      degraded = builtins.tryEval (builtins.deepSeq (render {
        inherit lib;
        cpm = { canonicalSites = { byEnterprise = { }; }; };
        runtimeTarget = { };
        canonicalCollections = { };
      }) true);
    in { degradedFailsClosed = degraded.success == false; }
  '
)" || fail "nix eval of the degraded-bundle probe failed"

degraded_ok="$(
  local_file="$(mktemp)"
  printf '%s' "${cc_json}" >"${local_file}"
  _jq -r '.degradedFailsClosed' "${local_file}"
  rm -f "${local_file}"
)"

[[ "${degraded_ok}" == "true" ]] \
  || fail "a renderer without canonicalSites still rendered: it obtained network meaning from the plain CPM instead of the validated bundle"

pass "firewall-fail-closed-defaults: a degraded canonical bundle fails closed instead of falling back to the plain CPM"
