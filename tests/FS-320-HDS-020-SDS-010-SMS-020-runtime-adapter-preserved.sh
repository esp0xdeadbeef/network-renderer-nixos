#!/usr/bin/env bash
# GAMP-ID: FS-320-HDS-020-SDS-010-SMS-020
# GAMP-SCOPE: construction-test
#
# The provider-session adapter is a runtime interface fact and must survive the
# container-runtime normalizer.
#
# On neon the CPM publishes two records for the WAN:
#
#   wan   sourceKind "wan"            runtimeAdapter "ppp0"
#   ppp0  sourceKind "pppoe-session"  runtimeAdapter "ppp0"
#
# The firewall consumes the normalized container interfaces, not the raw CPM
# record. Dropping `runtimeAdapter` there made the WAN policy spell the L2
# handoff (`oifname "wan"`) even though the target's payload leaves the session
# (`ppp0`). The measured effect was a tenant with a correct default route and a
# core with working egress, but 100% loss from the tenant: no masquerade matched
# the packet on ppp0.
#
# Evidence boundary: construction. Module evaluation only.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

fail() {
  echo "FAIL FS-320-HDS-020-SDS-010-SMS-020-runtime-adapter-preserved: $*" >&2
  exit 1
}

out="$(mktemp)"
trap 'rm -f "${out}"' EXIT

REPO_ROOT="${repo_root}" nix eval --no-write-lock-file --impure --json --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    s88Path = repoRoot + "/s88";

    naming = import (s88Path + "/ControlModule/mapping/container-runtime/interfaces/naming.nix") { inherit lib; };
    lookup = {
      sortedAttrNames = attrs: builtins.sort builtins.lessThan (builtins.attrNames attrs);
      localAttachTargets = [
        {
          unitName = "core";
          ifName = "wan";
          hostBridgeName = "br-wan6";
          renderedHostBridgeName = "br-wan6";
          identity = { portName = "wan"; };
        }
        {
          unitName = "core";
          ifName = "ppp0";
          hostBridgeName = "br-session";
          renderedHostBridgeName = "br-session";
          identity = { portName = "ppp0"; };
        }
      ];
      bridgeNameMap = { };
    };
    attach = import (s88Path + "/ControlModule/mapping/container-runtime/interfaces/attach.nix") {
      inherit lib lookup naming;
    };
    normalize = import (s88Path + "/ControlModule/mapping/container-runtime/interfaces/normalize.nix") {
      inherit lib lookup naming attach;
    };
    interfaces = {
      wan = {
        sourceKind = "wan";
        hostBridge = "br-wan6";
        renderedIfName = "wan";
        runtimeAdapter = "ppp0";
        connectivity = {
          sourceKind = "wan";
          upstream = "eth1";
        };
        roles.wan = false;
      };
      ppp0 = {
        sourceKind = "pppoe-session";
        hostBridge = "br-session";
        renderedIfName = "ppp0";
        runtimeAdapter = "ppp0";
        connectivity.sourceKind = "pppoe-session";
        roles.wan = false;
      };
    };
    normalized = normalize.normalizedInterfacesForUnit {
      unitName = "core";
      containerName = "core";
      interfaces = interfaces;
    };
  in
  {
    wan = normalized.wan.runtimeAdapter or null;
    ppp0 = normalized.ppp0.runtimeAdapter or null;
    wanName = normalized.wan.containerInterfaceName or null;
    ppp0Name = normalized.ppp0.containerInterfaceName or null;
  }
' >"${out}" || fail "nix eval of the normalized provider-session interfaces failed"

get() {
  _jq -r ".$1" "${out}"
}

[[ "$(get wan)" == "ppp0" ]] \
  || fail "the logical WAN record lost runtimeAdapter 'ppp0' in the normalizer (got $(get wan))"
[[ "$(get ppp0)" == "ppp0" ]] \
  || fail "the provider-session record lost runtimeAdapter 'ppp0' in the normalizer (got $(get ppp0))"
[[ "$(get wanName)" != "null" && "$(get ppp0Name)" != "null" ]] \
  || fail "the normalizer no longer realizes container interface names for the WAN and session"

pass "runtime-adapter-preserved: the container runtime carries the CPM provider-session adapter"
