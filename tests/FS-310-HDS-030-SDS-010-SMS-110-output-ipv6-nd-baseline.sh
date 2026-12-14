#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-030-SDS-010-SMS-110
# GAMP-SCOPE: construction-test
#
# The output firewall must carry the same IPv6 neighbour-discovery/router-
# advertisement baseline as the input firewall. A router that serves a tenant
# originates RAs on that tenant interface; radvd uses a raw ICMPv6 socket and
# the output policy is `drop`, so a missing accept is reported as
#
#   radvd-clie[...]: sendmsg: Operation not permitted
#
# Measured 2026-12-13 on the cobalt HAT: every tenant had only a link-local
# address, no SLAAC prefix, no IPv6 default route and no site routes. IPv4
# egress worked, so the failure was the output baseline, not the tenant bridge.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

result="$(
  REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
    let
      root = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + root);
      lib = flake.inputs.nixpkgs.lib;
      render = import (root + "/s88/ControlModule/firewall/emission/render-ruleset.nix") {
        inherit lib;
      };
      ruleset = render {
        outputEgressInterfaces = [ "wan" ];
      };
      nd = "icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit, nd-router-advert } accept";
      lines = lib.splitString "\n" ruleset;
      lineIndex =
        needle:
        let
          go = index: remaining:
            if remaining == [ ] then null
            else if lib.hasInfix needle (builtins.head remaining) then index
            else go (index + 1) (builtins.tail remaining);
        in
        go 0 lines;
    in
    {
      hasNd = lib.hasInfix nd ruleset;
      ndIndex = lineIndex "allow-ipv6-nd-ra-output";
      loIndex = lineIndex "oifname \"lo\" accept";
      wanIndex = lineIndex "oifname \"wan\" accept";
    }
  '
)" || fail "nix eval of the IPv6 ND baseline failed"

get() {
  local file
  file="$(mktemp)"
  printf '%s' "${result}" >"${file}"
  _jq -r ".$1" "${file}"
  rm -f "${file}"
}

[[ "$(get hasNd)" == "true" ]] || fail "output chain does not carry the IPv6 ND/RA baseline"

nd_index="$(get ndIndex)"
lo_index="$(get loIndex)"
wan_index="$(get wanIndex)"
[[ "${nd_index}" != "null" && "${lo_index}" != "null" ]] \
  || fail "the probe did not render the ND baseline and the lo baseline"
[[ "${lo_index}" -lt "${nd_index}" ]] \
  || fail "the ND baseline is before the lo baseline (index ${nd_index} <= ${lo_index})"
[[ "${wan_index}" == "null" || "${nd_index}" -lt "${wan_index}" ]] \
  || fail "the ND baseline is after the WAN egress baseline (index ${nd_index} >= ${wan_index})"

pass "firewall-output-ipv6-nd-baseline: RAs and neighbour advertisements are accepted on the output hook"
