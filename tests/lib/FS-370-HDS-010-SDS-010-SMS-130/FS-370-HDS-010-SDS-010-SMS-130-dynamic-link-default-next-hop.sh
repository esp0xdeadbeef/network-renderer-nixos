#!/usr/bin/env bash
# GAMP-ID: FS-370-HDS-010-SDS-010-SMS-130
# GAMP-SCOPE: software-module-test
#
# A default route in a table other than `main` is the realized binding of a
# source prefix to its selected exit (FS-370), and its next hop is model meaning.
# The renderer used to accept such a route with no gateway and emit
#
#   ip route replace table 1002 0.0.0.0/0 dev wan scope link proto static
#
# an ON-LINK default: the kernel ARPs for every destination on the segment, so
# anything off-link is dropped at transmit. Permitted egress is blackholed and the
# installing unit reports success.
#
# Measured on the isp-cobalt HAT, 2026-12-01, core container:
#
#   ip route get 8.8.8.8 from 10.2.30.100 iif ens3
#     8.8.8.8 from 10.2.30.100 dev wan table 1002        # no via
#   ip route show table 1002 | grep default
#     default dev wan proto static scope link
#   ip -s link show wan
#     TX: ... errors 0 dropped 6
#
# URS "Determinism, Scope, and Diagnostics": downstream consumers do not repair
# missing upstream model facts with heuristics, and a routing feature that cannot
# be satisfied by the modeled selection "fails loudly at the owning layer instead
# of being silently omitted or approximated". URS "Reachability, Routing, and
# Overlays": a scope's selection "is not recomputed at runtime". So the renderer
# must REFUSE -- it must not resolve a hop at run time, and it must not render an
# on-link default.
#
# The module is evaluated with a stub `pkgs` (so the script TEXT is readable
# without building) and a stub `lib` (it uses a handful of helpers): the subject
# is the renderer module, not nixpkgs.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/direct-test-guard.sh" || true

trace_id="FS-370-HDS-010-SDS-010-SMS-130"
module="${repo_root}/s88/ControlModule/render/containers/module/static-provider-routes.nix"
tmp_dir="$(mktemp -d "${TMPDIR:-/var/tmp}/${trace_id}.XXXXXX")"
trap 'rm -rf "${tmp_dir}"' EXIT

fail() {
  echo "FAIL ${trace_id}: $*" >&2
  exit 1
}

command -v nix >/dev/null 2>&1 || fail "nix is required"
[[ -f "${module}" ]] || fail "missing module: ${module}"

# One stub prelude, reused by both probe files below.
cat >"${tmp_dir}/stub.nix" <<'NIX'
{
  lib = {
    hasInfix = infix: s: builtins.match ".*${infix}.*" s != null;
    escapeShellArg = s: "'" + builtins.replaceStrings [ "'" ] [ "'\\''" ] s + "'";
    optionalString = cond: text: if cond then text else "";
    optionalAttrs = cond: attrs: if cond then attrs else { };
    unique = xs: builtins.foldl' (acc: x: if builtins.elem x acc then acc else acc ++ [ x ]) [ ] xs;
    filter = builtins.filter;
    imap0 = f: xs: builtins.genList (i: f i (builtins.elemAt xs i)) (builtins.length xs);
  };
  pkgs = {
    iproute2 = "/IP";
    gnugrep = "/GREP";
    gawk = "/AWK";
    writeShellScript = _name: text: text;
  };
}
NIX

cat >"${tmp_dir}/render.nix" <<'NIX'
let
  stub = import ./stub.nix;
  module = import /REPO/s88/ControlModule/render/containers/module/static-provider-routes.nix;

  render = routes: (module { inherit (stub) lib pkgs; staticProviderRoutes = routes; }).config.systemd.services;

  # `tryEval` observes a refusal as a value instead of aborting the evaluation.
  attempt =
    name: routes:
    let
      script = (render routes)."s88-${name}".serviceConfig.ExecStart;
    in
    builtins.tryEval (builtins.deepSeq script script);

  route = extra: {
    interfaceName = "wan";
    gateway = null;
    scope = "link";
    table = 1002;
    metric = null;
  } // extra;

  missingNextHop = attempt "dynamic-link-route-wan-0" [
    (route {
      name = "dynamic-link-route-wan-0";
      destination = "0.0.0.0/0";
    })
  ];

  withNextHop = attempt "static-provider-route-wan-0" [
    (route {
      name = "static-provider-route-wan-0";
      destination = "0.0.0.0/0";
      gateway = "192.0.2.1";
      scope = null;
    })
  ];

  onLinkPrefix = attempt "static-provider-route-wan-1" [
    (route {
      name = "static-provider-route-wan-1";
      destination = "198.51.100.0/24";
      table = null;
    })
  ];

  mainDefault = attempt "static-provider-route-wan-2" [
    (route {
      name = "static-provider-route-wan-2";
      destination = "0.0.0.0/0";
      scope = null;
      table = 254;
    })
  ];
in
{
  inherit missingNextHop withNextHop onLinkPrefix mainDefault;
}
NIX
sed -i "s#/REPO#${repo_root}#" "${tmp_dir}/render.nix"

rendered="$(cd "${tmp_dir}" && nix eval --impure --json --extra-experimental-features 'nix-command flakes' \
  --expr "import ${tmp_dir}/render.nix" 2>"${tmp_dir}/err")" || {
  sed 's/^/  /' "${tmp_dir}/err" >&2
  fail "the renderer module could not be evaluated at all"
}

field() {
  python3 - "$1" "$2" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
sys.stdout.write(json.dumps(data[sys.argv[2]]))
PY
}

# P1: a policy-table default with no next hop is REFUSED.
missing="$(field "${rendered}" missingNextHop)"
[[ "$(field "${missing}" success)" == "false" ]] \
  || fail "P1 a policy-table default with no next hop was accepted instead of refused"

# P2: with a canonical gateway it installs via it, onlink, and resolves nothing
#     at run time.
with_hop="$(field "${rendered}" withNextHop)"
[[ "$(field "${with_hop}" success)" == "true" ]] \
  || fail "P2 a policy-table default with a canonical gateway was refused"
with_hop_cmd="$(field "${with_hop}" value)"
grep -qF "via '192.0.2.1'" <<<"${with_hop_cmd}" \
  || fail "P2 the canonical gateway was not installed"
grep -q 'onlink' <<<"${with_hop_cmd}" \
  || fail "P2 the installed default is not marked onlink"
grep -q 'scope link' <<<"${with_hop_cmd}" \
  && fail "P2 the installed default still carries 'scope link'"
grep -q 'route show default' <<<"${with_hop_cmd}" \
  && fail "P2 the renderer resolves a next hop at run time, which the URS forbids"

# P3: not over-broad -- a non-default on-link prefix still renders.
onlink="$(field "${rendered}" onLinkPrefix)"
[[ "$(field "${onlink}" success)" == "true" ]] \
  || fail "P3 a legitimate non-default on-link prefix route was refused"
grep -q "scope 'link'" <<<"$(field "${onlink}" value)" \
  || fail "P3 the non-default on-link prefix lost its scope"

# P4: a main-table default is the addressing method's own fact, not the realized
#     binding this predicate governs.
main_def="$(field "${rendered}" mainDefault)"
[[ "$(field "${main_def}" success)" == "true" ]] \
  || fail "P4 a main-table default was refused; the predicate keys on the binding, not the table alone"

# SN1: the seeded negative. The refusal must be LOUD and actionable: name the
# trace id, the missing fact, the table, the URS consequence and what the owning
# layer must supply. Read the message from a failing evaluation in its own file
# so the shell quoting stays flat.
cat >"${tmp_dir}/diag.nix" <<'NIX'
let
  stub = import ./stub.nix;
  module = import /REPO/s88/ControlModule/render/containers/module/static-provider-routes.nix;
in
  (module {
    inherit (stub) lib pkgs;
    staticProviderRoutes = [
      {
        name = "dynamic-link-route-wan-0";
        interfaceName = "wan";
        destination = "0.0.0.0/0";
        gateway = null;
        scope = "link";
        table = 1002;
        metric = null;
      }
    ];
  }).config.systemd.services."s88-dynamic-link-route-wan-0".serviceConfig.ExecStart
NIX
sed -i "s#/REPO#${repo_root}#" "${tmp_dir}/diag.nix"

diag="$(cd "${tmp_dir}" && nix eval --impure --raw --extra-experimental-features 'nix-command flakes' \
  --expr "import ${tmp_dir}/diag.nix" 2>&1 || true)"

grep -q 'FS-370-HDS-010-SDS-010-SMS-130' <<<"${diag}" \
  || fail "SN1 the refusal does not carry the trace id, so it cannot be traced"
grep -qi 'no next hop' <<<"${diag}" \
  || fail "SN1 the refusal does not name the missing next hop"
grep -q '1002' <<<"${diag}" \
  || fail "SN1 the refusal does not name the table"
grep -qi 'blackholed' <<<"${diag}" \
  || fail "SN1 the refusal does not carry the URS consequence (blackholed egress)"
grep -qi 'supply the next hop' <<<"${diag}" \
  || fail "SN1 the refusal does not say which fact the owning layer must supply"

echo "PASS ${trace_id}: a policy-table default without a modelled next hop is refused, and installed via its gateway when supplied"
