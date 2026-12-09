#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-010-SDS-010-SMS-110
# GAMP-SCOPE: construction-test
#
# A canonical rule states its protocol and its source scope. nft has one
# spelling for IPv4 ICMP (`ip protocol icmp`) and another for IPv6
# (`ip6 nexthdr ipv6-icmp`), so the emitter must choose from the pair's stated
# prefix family rather than from the protocol match alone.
#
# Measured defect before this check (s-router-nixos, nftables-rules):
#
#   iifname "ens24" oifname "ens37" ip6 saddr fd42:dead:beef:70::/64 \
#     ip protocol icmp accept
#
# nft rejects that line with "conflicting network layer protocols specified:
# ip6 vs. ip"; the per-container nftables derivation and the router toplevel
# then fail together.
#
# This case runs the production emitter with a pure `nix eval --file`; it does
# not use `--impure`.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
fixture="${repo_root}/tests/FS-310-HDS-010-SDS-010-SMS-110-firewall-icmp-family.nix"

fail() {
  echo "FAIL FS-310-HDS-010-SDS-010-SMS-110-firewall-icmp-family: $*" >&2
  exit 1
}

result="$(nix eval --json --file "${fixture}")" \
  || fail "could not evaluate the production firewall emitter"

jq -e '
  (.mixed | length) == 2
  and ([ .mixed[] | select(test("ip saddr 10\\.20\\.70\\.0/24 ip protocol icmp")) ] | length) == 1
  and ([ .mixed[] | select(test("ip6 saddr fd42:dead:beef:70::/64 meta nfproto ipv6 ip6 nexthdr ipv6-icmp")) ] | length) == 1
  and ([ .mixed[] | select(test("ip6 saddr.*ip protocol icmp")) ] | length) == 0
  and (.ipv6Only | length) == 1
  and (.ipv6Only[0] | test("ip6 saddr fd42:dead:beef:70::/64 meta nfproto ipv6 ip6 nexthdr ipv6-icmp"))
  and (.ipv6Only[0] | (test("ip protocol icmp") | not))
  and (.ipv4Only | length) == 1
  and (.ipv4Only[0] | test("ip saddr 10\\.20\\.70\\.0/24 ip protocol icmp"))
  and (.ipv4Only[0] | (test("ip6 saddr") | not))
' <<<"${result}" >/dev/null || {
  echo "${result}" | jq . >&2
  fail "ICMP family did not follow the pair's source-prefix family"
}

echo "PASS FS-310-HDS-010-SDS-010-SMS-110-firewall-icmp-family"
