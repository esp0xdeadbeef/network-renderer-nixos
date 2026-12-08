#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-040-SDS-010-SMS-101
# GAMP-SCOPE: construction-test
#
# THE MAPPED POLICY RULE SPEAKS SYSTEMD'S OPTION NAMES.
#
# `canonicalPolicyRules` states the plan in the model's vocabulary
# (`priority`, `table`, `from`, `iif`, `family`, ...). The renderer's job is a
# spelling: systemd's `[RoutingPolicyRule]` section takes `Priority=`, `Table=`,
# `From=`, `IncomingInterface=`, `Family=`, ... Mapping the model key through
# unchanged produced an attribute networkd reports as
# `extra fields [priority table]`, and the NixOS option type rejected it:
#
#   error: A definition for option
#   `containers.<name>.systemd.network.networks."<unit>".routingPolicyRules.…
#   is not of type `attribute set of (systemd option)'
#
# which blocked nixosConfigurations.s-router-nixos. This case pins the mapped
# shape against the module that produces it.
#
# Evidence boundary: construction. Module evaluation only, no build.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
out="$(mktemp)"
trap 'rm -f "${out}"' EXIT

fail() {
  echo "FAIL FS-310-HDS-040-SDS-010-SMS-101-systemd-option-names: $*" >&2
  exit 1
}

REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    render = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing.nix") {
      inherit lib;
      containerModel = {
        unitName = "test-unit";
        canonicalPolicyRules = [
          {
            priority = 10002;
            table = 1002;
            iif = "eth0";
          }
        ];
      };
      interfaces = { eth0 = { }; };
      interfaceNames = [ "eth0" ];
      renderedInterfaceNames = { eth0 = "eth0"; };
      interfaceKeyForRenderedName = name: if name == "eth0" then "eth0" else null;
    };
  in render.policyRoutingByInterface.rules
' >"${out}" || fail "could not evaluate the policy-rule mapping"

python3 - "${out}" <<'PYCHECK' || fail "the mapped rule does not use systemd's option names"
import json
import sys

rules = json.load(open(sys.argv[1]))
expected = {
    "eth0": [
        {
            "Family": "both",
            "IncomingInterface": "eth0",
            "Priority": 10002,
            "Table": 1002,
        }
    ]
}
if rules != expected:
    print("  mapped rules: %r" % (rules,), file=sys.stderr)
    print("  expected:     %r" % (expected,), file=sys.stderr)
    sys.exit(1)
print("PASS: canonicalPolicyRules priority/table map to systemd Priority=/Table=")
PYCHECK
