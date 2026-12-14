#!/usr/bin/env bash
# GAMP-ID: FS-540-HDS-010-SDS-010-SMS-035
# GAMP-SCOPE: construction-test
#
# The resolver output chain accepts the model's local-namespace forwarders.
#
# An access resolver that forwards a shared local namespace (for example
# `unlock.home.arpa` to 10.2.90.1) already emitted the unbound `forward-zone`
# from `localForwardZones`, and the CPM already published the route contract.
# `forwarderAccepts` only read the root `forwarder4/6`, which are empty for an
# access resolver (its root forwarder is the named core resolver emitted as a
# separate route). The resolver-originated query to 10.2.90.1 then hit the box's
# own `policy drop` output chain. Measured on the cobalt HAT: Tang DNS SERVFAIL,
# payload timeout, while the query was accepted and the peer resolver answered
# locally.
#
# Seeded negative: remove the localForwardZones term from `forwarderAccepts`
# and the expected output rule disappears.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/direct-test-guard.sh"

out="$(mktemp)"
trap 'rm -f "${out}"' EXIT

cd "${repo_root}"
nix eval --no-write-lock-file --impure --json --expr "
  let
    flake = builtins.getFlake (\"path:\" + toString ./.);
    pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
    lib = pkgs.lib;
    nft = import ./s88/ControlModule/render/containers/dns-services/nft-rules.nix {
      inherit lib pkgs;
      facts = {
        listen4 = [ \"10.2.30.1\" ];
        listen6 = [ ];
        ingressInterfaceNames = [ ];
        forwarder4 = [ ];
        forwarder6 = [ ];
        registeredUpstreams4 = [ ];
        registeredUpstreams6 = [ ];
        dnsEgressSources4 = [ \"10.2.30.1\" ];
        dnsEgressSources6 = [ "fd42:dead:beef:230::1" ];
        dnsServiceForwardEgressRules = [ ];
        dnsEgressPolicy = null;
        strictEgress = false;
        localForwardZones = [
          { name = \"unlock.home.arpa.\"; forwardTo = [ \"10.2.90.1\" \"fd42:dead:beef:290::1\" ]; }
        ];
      };
    };
  in {
    outputRules = nft.outputRules;
  }
" >"${out}" || {
  echo "FAIL FS-540-HDS-010-SDS-010-SMS-035-local-forward-zone-output-egress: could not evaluate nft-rules" >&2
  exit 1
}

python3 - "${out}" <<'PYCHECK'
import json
import sys

d = json.load(open(sys.argv[1]))
rules = d["outputRules"]
want = "ip saddr 10.2.30.1 ip daddr 10.2.90.1 udp dport 53 accept comment \"allow-dns-service-egress\""
want6 = "ip6 saddr fd42:dead:beef:230::1 ip6 daddr fd42:dead:beef:290::1 udp dport 53 accept comment \"allow-dns-service-egress\""
problems = []
if want not in rules:
    problems.append("v4 local-namespace forwarder output rule missing")
if want6 not in rules:
    problems.append("v6 local-namespace forwarder output rule missing")
if any("1.1.1.1" in r for r in rules):
    problems.append("unmodeled public fallback was invented: %r" % (rules,))
if problems:
    print("FAIL FS-540-HDS-010-SDS-010-SMS-035-local-forward-zone-output-egress: " + "; ".join(problems), file=sys.stderr)
    print(json.dumps(rules, indent=2), file=sys.stderr)
    raise SystemExit(1)
PYCHECK

echo "PASS local-forward-zone-output-egress: modeled local-namespace forwarders are accepted on the resolver output chain"
