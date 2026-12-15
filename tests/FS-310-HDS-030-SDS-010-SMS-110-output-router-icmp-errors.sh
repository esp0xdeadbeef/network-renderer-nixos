#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-030-SDS-010-SMS-110
# GAMP-SCOPE: construction-test
#
# Locally generated router ICMP errors (TTL expiry, unreachable, PMTU) leave
# through the output hook, whose policy is drop. Admit only the error types a
# forwarding router originates; never accept arbitrary ICMP or widen forwarding.
set -euo pipefail
repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/direct-test-guard.sh"

result="$(
  REPO_ROOT="${repo_root}" nix eval --no-write-lock-file --impure --json --expr '
    let
      root = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + root);
      lib = flake.inputs.nixpkgs.lib;
      render = import (root + "/s88/ControlModule/firewall/emission/render-ruleset.nix") {
        inherit lib;
      };
      deny = "ip saddr 10.1.1.8 udp dport 53 drop comment \"deny-dns-egress\"";
      ruleset = render {
        outputEgressInterfaces = [ "wan" ];
        outputRules = [ deny ];
      };
      outputSection = builtins.elemAt (lib.splitString "chain output" ruleset) 1;
      forwardSection = builtins.head (lib.splitString "chain output" (builtins.elemAt (lib.splitString "chain forward" ruleset) 1));
      outLines = lib.splitString "\n" outputSection;
      indexIn = lines: needle:
        let
          go = index: rest:
            if rest == [ ] then null
            else if lib.hasInfix needle (builtins.head rest) then index
            else go (index + 1) (builtins.tail rest);
        in go 0 lines;
    in {
      v4 = lib.hasInfix "ip protocol icmp icmp type { destination-unreachable, time-exceeded, parameter-problem } accept" outputSection;
      v6 = lib.hasInfix "icmpv6 type { destination-unreachable, packet-too-big, time-exceeded, parameter-problem } accept" outputSection;
      noBlanketV4 = !(lib.hasInfix "ip protocol icmp accept" outputSection);
      noBlanketV6 = !(lib.hasInfix "icmpv6 accept" outputSection);
      denyIndex = indexIn outLines "deny-dns-egress";
      icmpIndex = indexIn outLines "allow-router-originated-icmp-errors";
      forwardHasErrorAccept = lib.hasInfix "icmp type { destination-unreachable, time-exceeded, parameter-problem } accept" forwardSection;
      stillDrop = lib.hasInfix "type filter hook output priority filter; policy drop;" outputSection;
    }
  '
)" || { echo "FAIL router-icmp-output-errors: nix eval failed" >&2; exit 1; }

json_file="$(mktemp)"
trap 'rm -f "${json_file}"' EXIT
printf '%s' "${result}" >"${json_file}"
python3 - "${json_file}" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
problems = []
if not d["v4"]:
    problems.append("IPv4 router-originated ICMP error accept missing")
if not d["v6"]:
    problems.append("IPv6 router-originated ICMP error accept missing (packet-too-big/time-exceeded)")
if not d["noBlanketV4"] or not d["noBlanketV6"]:
    problems.append("blanket ICMP output accept added")
if d["forwardHasErrorAccept"]:
    problems.append("router ICMP error accept widened into forward chain")
if not d["stillDrop"]:
    problems.append("output chain policy is no longer drop")
if d["denyIndex"] is None or d["icmpIndex"] is None:
    problems.append("missing canonical deny or ICMP error baseline")
elif not (d["denyIndex"] < d["icmpIndex"]):
    problems.append("router ICMP error baseline precedes a canonical output deny")
if problems:
    print("FAIL router-icmp-output-errors: " + "; ".join(problems), file=sys.stderr)
    raise SystemExit(1)
print("PASS router-icmp-output-errors: scoped router-originated ICMP error types accepted after canonical denies")
PY
