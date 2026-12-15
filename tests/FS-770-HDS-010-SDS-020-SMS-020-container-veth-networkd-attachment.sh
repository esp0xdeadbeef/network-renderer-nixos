#!/usr/bin/env bash
set -euo pipefail
# GAMP-ID: FS-770-HDS-010-SDS-020-SMS-020
# GAMP-SCOPE: software-module-test
#
# FS-770-HDS-010-SDS-020-SMS-020: the NixOS container realization attaches each
# host-side veth to the platform-named host bridge, and the emitted host network
# attachment uses the actual host-side veth name (cor-wan-eca), not the modeled
# container interface name (wan).
#
#   P1  an emitted container whose extraVeth already names cor-wan-eca yields a
#       veth attachment keyed by cor-wan-eca -> the binding's br-cobalt-wan
#   P2  a binding bridge fills a missing hostBridge for the same actual host veth
#       via the published interface mapping, without splitting the veth name
#   P3  every attached extraVeth has a matching veth attachment unit input
#   N1  a binding naming an unrendered host bridge still fails closed

repo_root="${SMS_TEST_REPO_ROOT:-$(git rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

module_path="${repo_root}/s88/ControlModule/render/container-bridges.nix"

common="
let
  lib = (import <nixpkgs> { }).lib;
  module = import \"${module_path}\";
  netdevs = {
    br-cobalt-wan = { netdevConfig = { Kind = \"bridge\"; Name = \"br-cobalt-wan\"; }; };
  };
  binding = {
    categories.deployment.containerTargets.s-nodus.interfaceBridges.wan = \"br-cobalt-wan\";
  };
in
"

nix_eval_true_or_fail "FS-770-HDS-010-SDS-020-SMS-020 P1 veth attachment uses actual host veth key and bridge" \
  env REPO_ROOT="${repo_root}" \
    nix eval --extra-experimental-features 'nix-command flakes' --impure --expr "${common}"'
    let
      r = module { inherit lib; hostName = "s-nodus"; renderedNetdevs = netdevs; platformBinding = binding; };
      rendered = {
        core = {
          autoStart = true;
          extraVeths."cor-wan-eca" = { hostBridge = "br-cobalt-wan"; };
          specialArgs.s88VethInterfaces."cor-wan-eca" = "wan";
        };
      };
      out = r.applyAll rendered;
      attachments = r.vethAttachments rendered;
    in
    r.diagnostics rendered == [ ]
    && (out.core.extraVeths."cor-wan-eca".hostBridge or null) == "br-cobalt-wan"
    && attachments == { "cor-wan-eca" = "br-cobalt-wan"; }
    && !(attachments ? wan)
'

nix_eval_true_or_fail "FS-770-HDS-010-SDS-020-SMS-020 P2 binding bridge fills the host veth from published interface" \
  env REPO_ROOT="${repo_root}" \
    nix eval --extra-experimental-features 'nix-command flakes' --impure --expr "${common}"'
    let
      r = module { inherit lib; hostName = "s-nodus"; renderedNetdevs = netdevs; platformBinding = binding; };
      rendered = {
        core = {
          autoStart = true;
          extraVeths."cor-wan-eca" = { hostBridge = null; };
          specialArgs.s88VethInterfaces."cor-wan-eca" = "wan";
        };
      };
      out = r.applyAll rendered;
      attachments = r.vethAttachments rendered;
    in
    r.diagnostics rendered == [ ]
    && out.core.extraVeths."cor-wan-eca".hostBridge == "br-cobalt-wan"
    && attachments == { "cor-wan-eca" = "br-cobalt-wan"; }
'

nix_eval_true_or_fail "FS-770-HDS-010-SDS-020-SMS-020 P3 every claimed extra veth is attached by an emitted unit input" \
  env REPO_ROOT="${repo_root}" \
    nix eval --extra-experimental-features 'nix-command flakes' --impure --expr "${common}"'
    let
      r = module { inherit lib; hostName = "s-nodus"; renderedNetdevs = netdevs; platformBinding = binding; };
      rendered = {
        core = {
          autoStart = true;
          extraVeths."cor-wan-eca" = { hostBridge = "br-cobalt-wan"; };
          specialArgs.s88VethInterfaces."cor-wan-eca" = "wan";
        };
      };
      out = r.applyAll rendered;
      attachments = r.vethAttachments rendered;
      veths = builtins.attrValues (builtins.mapAttrs
        (name: veth: { inherit name; bridge = veth.hostBridge or null; })
        (out.core.extraVeths or { }));
    in
    builtins.all
      (veth: veth.bridge == null || (attachments.${veth.name} or null) == veth.bridge)
      veths
    && builtins.attrNames attachments == [ "cor-wan-eca" ]
'

set +e
n1_out="$(nix eval --extra-experimental-features 'nix-command flakes' --impure --expr "${common}"'
  let
    bad = {
      categories.deployment.containerTargets.s-nodus.interfaceBridges.wan = "br-does-not-exist";
    };
    r = module { inherit lib; hostName = "s-nodus"; renderedNetdevs = netdevs; platformBinding = bad; };
    rendered = {
      core = {
        autoStart = true;
        extraVeths."cor-wan-eca" = { hostBridge = "br-cobalt-wan"; };
        specialArgs.s88VethInterfaces."cor-wan-eca" = "wan";
      };
    };
  in r.applyAll rendered' 2>&1)"
n1_rc=$?
set -e
[[ ${n1_rc} -ne 0 ]] || fail "FS-770-HDS-010-SDS-020-SMS-020 N1 expected fail-closed, got success"
grep -q 'CONTAINER_HOST_BRIDGE_MISSING' <<<"${n1_out}" || {
  echo "${n1_out}" >&2
  fail "FS-770-HDS-010-SDS-020-SMS-020 N1 error did not name CONTAINER_HOST_BRIDGE_MISSING"
}
pass "FS-770-HDS-010-SDS-020-SMS-020 N1 unrendered host bridge fails closed"
