#!/usr/bin/env bash
# GAMP-ID: FS-982-HDS-010-SDS-010-SMS-130
# GAMP-SCOPE: software-module-test
set -euo pipefail

repo_root="${NETWORK_RENDERER_NIXOS_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
fixtures_rel="tests/lib/FS-982-HDS-010-SDS-010-SMS-130/fixtures.nix"

# Positive control: the renderer emits exactly the binding's NIC set, keeps a
# supplied stable MAC when the same nicId moves to another bridge, and renders a
# vhost NIC as `-netdev tap` + `-device` with mq and the binding's tap name.
REPO_ROOT="${repo_root}" nix eval --impure --raw --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    fixture = import (repoRoot + "/tests/lib/FS-982-HDS-010-SDS-010-SMS-130/fixtures.nix") { inherit repoRoot; };
    require = condition: message: if condition then true else throw message;
  in
    if
      require fixture.complete.rendered "complete VM NIC binding was rejected"
      && require (fixture.complete.networkingOptions == [
        "-nic none"
        "-nic bridge,br=fixture-bridge-a,mac=52:54:00:12:34:56,model=virtio-net-pci"
        "-nic bridge,br=fixture-bridge-b,mac=52:54:00:12:34:57,model=virtio-net-pci"
      ]) "renderer changed NIC order, bridge, MAC, model, or default-NIC suppression"
      && require (fixture.vhost.networkingOptions == [
        "-nic none"
        "-netdev"
        "tap,id=vnic-wan,ifname=tap-wan,script=no,downscript=no,vhost=on,queues=4"
        "-device"
        "virtio-net-pci,netdev=vnic-wan,mac=52:54:00:12:34:58,mq=on,vectors=10"
      ]) "vhost NIC did not render as -netdev tap with mq device using the adapter name from the binding"
      && require (fixture.vhost.vhostTapAttachments == [
        {
          tap = "tap-wan";
          bridge = "fixture-bridge-vhost";
        }
      ]) "vhost NIC did not report its tap-to-bridge attachment"
      && require ((builtins.head fixture.moved.provenance).nicId == "lan-trunk")
        "bridge movement changed stable NIC identity"
      && require ((builtins.head fixture.moved.provenance).attachment.name == "moved-bridge")
        "renderer ignored the explicit bridge movement"
    then "ok" else throw "unreachable"
' >/dev/null

echo "PASS FS-982-HDS-010-SDS-010-SMS-130 renderer VM NIC platform binding"

# A binding the renderer cannot materialize is a hard failure with its named
# diagnostic, never a warning beside suppressed NIC output. Each expression
# forces `networkingOptions`, which forces the verdict before any NIC argument.
expect_hard_failure() {
  local label="$1" code="$2" case_name="$3" output status
  set +e
  output="$(REPO_ROOT="${repo_root}" nix eval --impure --raw --expr "
    let
      repoRoot = builtins.getEnv \"REPO_ROOT\";
      fixture = import (repoRoot + \"/${fixtures_rel}\") { inherit repoRoot; };
    in
      fixture.failures.${case_name}.networkingOptions
  " 2>&1)"
  status=$?
  set -e
  if ((status == 0)); then
    echo "FAIL ${label}: the renderer produced NIC output instead of failing hard" >&2
    return 1
  fi
  if ! grep -q -- "${code}" <<<"${output}"; then
    echo "FAIL ${label}: missing ${code} in the renderer diagnostic" >&2
    printf '%s\n' "${output}" >&2
    return 1
  fi
  echo "PASS ${label}: ${code}"
}

expect_hard_failure "missing VM target" "VM_NIC_PLATFORM_BINDING_MISSING" "missingTarget"
expect_hard_failure "duplicate nicId" "VM_NIC_DUPLICATE_OWNER" "duplicateNicId"
expect_hard_failure "NIC cardinality mismatch" "VM_NIC_CARDINALITY_MISMATCH" "cardinality"
expect_hard_failure "vhost NIC without hostAdapter" "VM_NIC_ADAPTER_MISSING" "vhostWithoutHostAdapter"
expect_hard_failure "vhost NIC without model" "VM_NIC_MODEL_MISSING" "vhostWithoutModel"
expect_hard_failure "legacy binding without explicit NIC set" "VM_NIC_BINDING_INVALID" "legacyWithoutExplicitSet"

echo "PASS FS-982-HDS-010-SDS-010-SMS-130 unrenderable NIC bindings fail hard"
