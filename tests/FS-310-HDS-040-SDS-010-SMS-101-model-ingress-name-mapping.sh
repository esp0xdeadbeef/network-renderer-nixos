#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-040-SDS-010-SMS-101
# GAMP-SCOPE: construction-test
#
# THE PLAN NAMES THE INGRESS; THE TARGET NAMES THE INTERFACE IT REALIZED.
#
# `canonicalPolicyRules.iif` is the model's name for the ingress interface -- the
# modelled interface key or the name the model publishes for it
# (`renderedIfName`). It is a DESIRED runtime name, not a statement about the
# name the target ends up with: FS-320 lets the renderer derive a deterministic
# valid runtime name when the platform cannot carry the desired one.
#
# Measured on the neon site (s-router-neon-new, 2026-12-08): the tenant
# interface `tenant-neon-clients` wants `clients`, which radvd's grammar cannot
# address, so the container realizes `clie`:
#
#   containers.access-clients.config.systemd.network.units
#     -> [ "00-lo.network" "10-access-clients.network" "10-clie.network" ]
#
# The plan still says `iif = "clients"`. Emitting that as
# `IncomingInterface=`, or refusing to resolve it, installs a rule that matches
# nothing or fails the whole host eval:
#
#   error: FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for
#   'access-clients' names ingress 'clients', which resolves to no modelled
#   interface of this target (realized names: access-clients, clie)
#
# So this case pins both halves of the mapping: the model's name resolves to the
# modelled interface, and the emitted `IncomingInterface=` is the name the target
# actually created. The check that must stay red is the third scenario: a name
# that resolves to nothing is still a diagnostic, never a duplicated rule set or
# a guessed interface.
#
# Evidence boundary: construction. Module evaluation only, no build.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
out="$(mktemp)"
trap 'rm -f "${out}"' EXIT

fail() {
  echo "FAIL FS-310-HDS-040-SDS-010-SMS-101-model-ingress-name-mapping: $*" >&2
  exit 1
}

# The fixture is the measured neon target: one tenant attachment whose desired
# name is a radvd keyword (realized as `clie`) and one p2p transit interface
# whose desired name is already valid.
REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    interfaces = {
      "tenant-neon-clients" = {
        renderedIfName = "clients";
        containerInterfaceName = "clie";
      };
      "p2p-access-clients-downstream-selector" = {
        renderedIfName = "access-clients";
        containerInterfaceName = "access-clients";
      };
    };
    util = import (repoRoot + "/s88/ControlModule/render/container-networks/util.nix") { inherit lib; };
    view = import (repoRoot + "/s88/ControlModule/render/container-networks/interface-view.nix") {
      inherit lib interfaces util;
    };
    render = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing.nix") {
      inherit lib interfaces;
      inherit (view) interfaceNames renderedInterfaceNames interfaceKeyForRenderedName;
      containerModel = {
        unitName = "access-clients";
        canonicalPolicyRules = [
          {
            target = "esp0xdeadbeef-neon-access-clients";
            interface = "tenant-neon-clients";
            iif = "clients";
            priority = 10001;
            table = 1002;
          }
          {
            target = "esp0xdeadbeef-neon-access-clients";
            interface = "p2p-access-clients-downstream-selector";
            iif = "access-clients";
            priority = 10002;
            table = 1002;
          }
          {
            target = "esp0xdeadbeef-neon-access-clients";
            interface = "tenant-neon-clients";
            iif = "clients";
            priority = 10001;
            table = 254;
            suppressPrefixLength = 0;
          }
        ];
      };
    };
  in
  {
    resolved = {
      model = view.interfaceKeyForRenderedName "clients";
      realized = view.interfaceKeyForRenderedName "clie";
      modelled = view.interfaceKeyForRenderedName "tenant-neon-clients";
      absent = view.interfaceKeyForRenderedName "no-such-interface";
    };
    rules = render.policyRoutingByInterface.rules;
  }
' >"${out}" || fail "could not evaluate the policy-rule mapping"

python3 - "${out}" <<'PYCHECK' || fail "the plan's ingress name does not reach the realized interface"
import json
import sys

result = json.load(open(sys.argv[1]))

# The model's name, the name the target realized and the modelled key must all
# answer with the one modelled interface; a name nothing published answers with
# nothing (the fail-closed answer the module turns into a diagnostic).
expected_resolved = {
    "model": "tenant-neon-clients",
    "realized": "tenant-neon-clients",
    "modelled": "tenant-neon-clients",
    "absent": None,
}
if result["resolved"] != expected_resolved:
    print("  resolved: %r" % (result["resolved"],), file=sys.stderr)
    print("  expected: %r" % (expected_resolved,), file=sys.stderr)
    sys.exit(1)

# The map is keyed by the MODELLED interface (that is how
# interface-units.nix looks a rule set up) and `IncomingInterface` states the
# name the container actually carries (`clie`), not the plan's `clients`.
expected_rules = {
    "tenant-neon-clients": [
        {"Family": "both", "IncomingInterface": "clie", "Priority": 10001, "Table": 1002},
        {
            "Family": "both",
            "IncomingInterface": "clie",
            "Priority": 10001,
            "SuppressPrefixLength": 0,
            "Table": 254,
        },
    ],
    "p2p-access-clients-downstream-selector": [
        {
            "Family": "both",
            "IncomingInterface": "access-clients",
            "Priority": 10002,
            "Table": 1002,
        },
    ],
}
if result["rules"] != expected_rules:
    print("  rules:    %r" % (result["rules"],), file=sys.stderr)
    print("  expected: %r" % (expected_rules,), file=sys.stderr)
    sys.exit(1)
print("PASS: canonicalPolicyRules.iif resolves to the modelled interface and states the realized name")
PYCHECK

# A name the model published for no interface of this target stays a diagnostic.
# The failure has to name the trace chain, not render a rule set against a guess.
negative_out="$(mktemp)"
trap 'rm -f "${out}" "${negative_out}"' EXIT
if REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    interfaces = {
      "tenant-neon-clients" = {
        renderedIfName = "clients";
        containerInterfaceName = "clie";
      };
    };
    util = import (repoRoot + "/s88/ControlModule/render/container-networks/util.nix") { inherit lib; };
    view = import (repoRoot + "/s88/ControlModule/render/container-networks/interface-view.nix") {
      inherit lib interfaces util;
    };
    render = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing.nix") {
      inherit lib interfaces;
      inherit (view) interfaceNames renderedInterfaceNames interfaceKeyForRenderedName;
      containerModel = {
        unitName = "access-clients";
        canonicalPolicyRules = [
          { iif = "eth9"; priority = 10001; table = 1002; }
        ];
      };
    };
  in
  render.policyRoutingByInterface.rules
' >"${negative_out}" 2>&1; then
  echo "  nested eval output: $(cat "${negative_out}")" >&2
  fail "a plan naming an unpublished ingress resolved instead of failing closed"
fi
grep -q "FS-310-HDS-040-SDS-010-SMS-101" "${negative_out}" ||
  fail "the unpublished-ingress failure does not name FS-310-HDS-040-SDS-010-SMS-101"
grep -q "names ingress 'eth9'" "${negative_out}" ||
  fail "the unpublished-ingress failure does not name the ingress it could not resolve"

echo "PASS FS-310-HDS-040-SDS-010-SMS-101-model-ingress-name-mapping"
