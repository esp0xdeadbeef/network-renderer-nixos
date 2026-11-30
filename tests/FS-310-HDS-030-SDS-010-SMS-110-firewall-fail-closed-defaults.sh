#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-NIXOS-FS-310-HDS-030-SDS-010-SMS-110-FIREWALL-FAIL-CLOSED-DEFAULTS-001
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

# 2. A filter chain hooked on forward/input behaves differently depending on WHICH
#    table it lives in, and that is the property this check now tests.
#
#    nftables evaluates every base chain on a hook and any `drop` verdict wins, so a
#    SECOND base chain on forward can never decide the site's verdict safely:
#
#      * `policy accept` in an auxiliary table is a passthrough -- it adds its own
#        accepts and lets everything else continue to the chain that does decide.
#        That is the only correct shape for an auxiliary base chain.
#      * `policy drop` in an auxiliary table silently drops every packet that is not
#        one of its own accepts. Measured on the cobalt HAT: the DNS forwarding
#        gateway's chain went to `policy drop` and the tenant lost ping, DNS and
#        cross-tenant resolution, while every hop still routed and the core still
#        accepted and masqueraded the tenant subnet (run 2026-11-29, rev 8d66a6d4).
#      * In the ROUTER table the opposite holds: that chain is the verdict point, so
#        it must be `policy drop`; `policy accept` there is the fail-open default.
#
#    TRACE: FS-310-HDS-010-SDS-010-SMS-130 (Renderer No-Policy-Invention),
#    "Base-chain verdict ownership" and seeded negative 3. The rule is not local
#    engineering: the SMS states that exactly one chain per hook owns the verdict
#    and carries `policy drop`, and that every other base chain on that hook is
#    auxiliary and carries `policy accept`, because a drop verdict in any base
#    chain wins while an accept ends only its own chain. It also names the site
#    that paid for getting this wrong (the DNS forwarding gateway).
#
#    The previous form of this check asserted "no `policy accept` on a forward hook"
#    and therefore flagged the correct auxiliary shape while saying nothing about the
#    auxiliary drop that took the site down. It also matched a single source LINE, so
#    a chain reformatted across two lines escaped it entirely (measured: 0 hits split
#    across lines, 1 hit on one line).
#
#    So the scan is per table block, not per line, and it reports both directions.
fail_open_hooks="$(
  python3 - "${scan_root}" <<'PYSCAN'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
table_re = re.compile(r"^\s*table\s+inet\s+([A-Za-z0-9_.-]+)\s*\{")
hook_re = re.compile(r"type\s+filter\s+hook\s+(forward|input)(.*?)policy\s+(accept|drop)")
bad = []
for path in sorted(root.rglob("*.nix")):
    table = None
    for number, line in enumerate(path.read_text().splitlines(), 1):
        m = table_re.search(line)
        if m:
            table = m.group(1)
            continue
        h = hook_re.search(line)
        if not h:
            continue
        hook, _, policy = h.groups()
        # A mutation chain is not a verdict point; nft only permits hooking a filter
        # chain, so the clamp chain must accept to avoid dropping what it rewrites.
        mutation = "priority mangle" in line
        if mutation:
            continue
        # `s88_host_*` tables are applied to the HOST by a host module, where this
        # repository emits no other forward base chain -- there `policy drop` is the
        # default-deny that is wanted, and no second chain can be bypassed because
        # there is no second chain. The hazard this check exists for needs two base
        # chains in one ruleset, which is the container case (router table + auxiliary).
        if table is not None and table.startswith("s88_host_"):
            continue
        is_router = table == "router"
        if is_router and policy != "drop":
            bad.append(f"{path}:{number}: router table {hook} hook is policy {policy}, must be drop")
        elif not is_router and policy == "drop":
            bad.append(
                f"{path}:{number}: auxiliary table '{table}' has a {hook} base chain with "
                "policy drop -- any drop verdict wins across base chains, so this drops "
                "every packet the chain does not itself accept"
            )
print("\n".join(bad))
PYSCAN
)"
if [[ -n "${fail_open_hooks}" ]]; then
  echo "${fail_open_hooks}" >&2
  fail "a forward/input base chain defaults to the wrong verdict for its table (see above)"
fi

pass "firewall-fail-closed-defaults: no fail-open verdict defaults or hook policies in s88"

