#!/usr/bin/env bash
# GAMP-ID: FS-982-HDS-010-SDS-010-SMS-130
# GAMP-SCOPE: software-module-test
set -euo pipefail

# FS-982-HDS-010-SDS-010-SMS-130 says the renderer "Emit exactly the declared
# NIC set", and lists "The host profile retains a local QEMU NIC override beside
# native output" as a failure condition. `vm-nics.nix` must therefore report
# `rendered` only when it actually materialized NIC options.
#
# This guards the flake-level gate, which reads `vmNicRender.rendered` to decide
# whether to emit `virtualisation.qemu.networkingOptions` into the host module.
# `rendered` used to be `builtins.seq _valid true`, and `_valid` returns true for
# a binding that declares no `vmTargets` at all -- the correct answer for a
# non-VM host such as the s-nodus board. So a host with zero VM NICs still got
# `virtualisation.qemu.networkingOptions` emitted, which fails to evaluate on any
# host that does not import the qemu-vm module:
#
#   The option `specialisation.<name>.configuration.virtualisation.qemu'
#   does not exist
#
# `rendered` is the question "did this binding produce NIC output?", so it must
# be false when there is no NIC output to emit.
repo_root="${NETWORK_RENDERER_NIXOS_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"

REPO_ROOT="${repo_root}" nix eval --impure --raw --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    render = platformBinding: hostName:
      import (repoRoot + "/s88/ControlModule/render/vm-nics.nix") {
        inherit lib platformBinding hostName;
      };
    nic = nicId: bridge: address: {
      inherit nicId;
      attachment = { kind = "bridge"; name = bridge; };
      model = "virtio-net-pci";
      mac = { sourceClass = "public"; inherit address; };
      stableMacRequired = true;
    };

    # A non-VM host: the validated binding declares no `vmTargets` at all. This
    # is the s-nodus board shape. There is nothing for this module to render, so
    # it must not claim to have rendered a NIC set.
    noVmTargets = render {
      bindingIdentity = "fixture-binding-identity";
      categories.deployment = { };
    } "board-host";

    # A binding that declares no `vmTargets` at all, for a second host name.
    # This is the same non-VM shape as `noVmTargets`; both must report no output.
    # (A binding that DOES declare `vmTargets` but omits this host is a different
    # case: per the spec it must fail closed with
    # VM_NIC_PLATFORM_BINDING_MISSING, and the primary test already covers it.)
    otherHostOnly = render {
      bindingIdentity = "fixture-binding-identity";
      categories.deployment = { };
    } "second-board-host";

    # The positive control: a real VM target with a NIC set does render, so the
    # gate above must still emit QEMU options for actual VMs.
    vmTarget = render {
      bindingIdentity = "fixture-binding-identity";
      categories.deployment.vmTargets.vm-host = {
        explicitNicSet = true;
        expectedNicCount = 1;
        nics = [ (nic "lan-trunk" "fixture-bridge-a" "52:54:00:12:34:56") ];
      };
    } "vm-host";

    require = condition: message: if condition then true else throw message;
  in
    if
    # The board shapes carry no NIC output, so they must not report `rendered`.
      require (!noVmTargets.rendered)
        "a binding that declares no vmTargets reported rendered=true, so the flake gate emits virtualisation.qemu options on a non-VM host"
      && require (noVmTargets.networkingOptions == [ ])
        "a binding with no vmTargets produced QEMU networking options"
      && require (!otherHostOnly.rendered)
        "a host with no vmTargets of its own inherited rendered=true from another host'\''s VM target"
      && require (otherHostOnly.networkingOptions == [ ])
        "a host with no vmTargets of its own produced QEMU networking options"

    # The positive control: a real VM target still renders, exactly as before.
      && require vmTarget.rendered
        "a valid VM target stopped rendering, so the gate would suppress real QEMU NIC output"
      && require (vmTarget.networkingOptions == [
        "-nic none"
        "-nic bridge,br=fixture-bridge-a,mac=52:54:00:12:34:56,model=virtio-net-pci"
      ]) "a valid VM target lost its QEMU NIC output"
    then "ok" else throw "unreachable"
' >/dev/null

echo "PASS FS-982-HDS-010-SDS-010-SMS-130-2 rendered gate emits QEMU options only for real VM NICs"
