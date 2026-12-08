#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-030-SDS-010-SMS-111
# GAMP-SCOPE: construction-test
#
# AN ABSENT CANONICAL FACT IS NOT READ ON A RULE THAT DOES NOT CARRY IT.
#
# `dynamicSourceForwardRules` has two shapes. A pair with `sourceFiles` states a
# complete prefix per file, so it carries no `deriveTenantPrefix` and no
# `delegatedPrefixLength`/`perTenantPrefixLength`/`slot`; a pair with
# `sourceRuntimePrefixes` derives the tenant prefix and states all four. Both
# arms used to live inside ONE Nix string, so the derivation arm's interpolations
# were forced for every rule and the static rule failed with
#
#   error: attribute 'delegatedPrefixLength' missing
#
# on nixos-router-upstream, blocking nixosConfigurations.s-router-nixos. The arm
# is now chosen in Nix, so the fields are read only where the model states them.
#
# This case pins both halves: the static rule renders from its source file, and
# the derivation rule still renders with its four stated facts.
#
# Evidence boundary: construction. Module evaluation only, no build.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
out="$(mktemp)"
trap 'rm -f "${out}"' EXIT

fail() {
  echo "FAIL FS-310-HDS-030-SDS-010-SMS-111-dynamic-forward-source-shapes: $*" >&2
  exit 1
}

REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
    lib = pkgs.lib;
    render = import (repoRoot + "/s88/ControlModule/render/containers/module/dynamic-forwarding.nix") {
      inherit lib pkgs;
      dynamicSourceForwardRules = [
        {
          sourceFile = "/dev/null";
          inIf = "a";
          outIf = "b";
          action = "accept";
          family = 4;
        }
        {
          sourceFile = "/dev/null";
          inIf = "c";
          outIf = "d";
          action = "accept";
          family = 6;
          deriveTenantPrefix = true;
          delegatedPrefixLength = 56;
          perTenantPrefixLength = 64;
          slot = 3;
        }
      ];
    };
    services = render.config.systemd.services;
  in {
    static = services.s88-dynamic-forward-0.script;
    derived = services.s88-dynamic-forward-1.script;
  }
' >"${out}" || fail "the dynamic forward rules did not render"

python3 - "${out}" <<'PYCHECK' || fail "a forward rule read canonical facts it does not carry"
import json
import sys

d = json.load(open(sys.argv[1]))
problems = []

static = d["static"]
if "head -n 1" not in static:
    problems.append("static-source rule did not read its prefix from the source file")
if "runtime-delegated-prefix.py" in static or "--delegated-prefix-length" in static:
    problems.append("static-source rule rendered the tenant-prefix derivation arm")

derived = d["derived"]
if "runtime-delegated-prefix.py" not in derived:
    problems.append("tenant-prefix rule did not render the derivation arm")
for fragment in ("--delegated-prefix-length 56", "--tenant-prefix-length 64", "--slot 3"):
    if fragment not in derived:
        problems.append("tenant-prefix rule lost its stated fact: %s" % fragment)

if problems:
    for problem in problems:
        print("  " + problem, file=sys.stderr)
    sys.exit(1)

print("PASS: each dynamic forward rule renders from the canonical facts it states")
PYCHECK
