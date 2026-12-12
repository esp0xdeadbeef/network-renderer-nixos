# Construction fixtures for FS-982-HDS-010-SDS-010-SMS-130.
#
# The VM NIC renderer is imported from the repository under test, so each
# attribute is that module's real verdict for one platform binding. The values
# are lazy: a case is evaluated only when its output is forced, and the renderer
# forces its own verdict before it produces any NIC argument.
{ repoRoot }:
let
  lib = (builtins.getFlake ("path:" + repoRoot)).inputs.nixpkgs.lib;
  render =
    platformBinding: hostName:
    import (repoRoot + "/s88/ControlModule/render/vm-nics.nix") {
      inherit lib platformBinding hostName;
    };
  nic = nicId: bridge: address: {
    inherit nicId;
    attachment = {
      kind = "bridge";
      name = bridge;
    };
    model = "virtio-net-pci";
    mac = {
      sourceClass = "public";
      inherit address;
    };
    stableMacRequired = true;
  };
  nics = [
    (nic "lan-trunk" "fixture-bridge-a" "52:54:00:12:34:56")
    (nic "upstream-core" "fixture-bridge-b" "52:54:00:12:34:57")
  ];
  bindingFor = target: {
    bindingIdentity = "fixture-binding-identity";
    categories.deployment.vmTargets.fixture-host = target;
  };
  # vhost-net NICs cannot use `-nic`/`-netdev bridge` (qemu rejects vhost and
  # queues there), so they render as `-netdev tap` + `-device` with mq and the
  # tap must be reported for bridge attachment. The adapter name is a binding
  # fact (FS-982-HDS-010-SDS-010-SMS-130): the fixture states it instead of
  # expecting the renderer to compose `tap-<nicId>` for the binding.
  vhostNic = (nic "wan" "fixture-bridge-vhost" "52:54:00:12:34:58") // {
    vhost = true;
    queues = 4;
    hostAdapter = "tap-wan";
  };
in
{
  complete = render
    (bindingFor {
      explicitNicSet = true;
      expectedNicCount = 2;
      inherit nics;
    }) "fixture-host";
  moved = render
    (bindingFor {
      explicitNicSet = true;
      expectedNicCount = 2;
      nics = [
        (nic "lan-trunk" "moved-bridge" "52:54:00:12:34:56")
        (builtins.elemAt nics 1)
      ];
    }) "fixture-host";
  vhost = render
    (bindingFor {
      explicitNicSet = true;
      expectedNicCount = 1;
      nics = [ vhostNic ];
    }) "fixture-host";
  # Every binding below cannot be materialized, so forcing its
  # `networkingOptions` must throw the named diagnostic rather than yield
  # suppressed NIC output beside a warning.
  failures = {
    missingTarget = render
      {
        bindingIdentity = "fixture-binding-identity";
        categories.deployment.vmTargets.another-host = {
          explicitNicSet = true;
          inherit nics;
        };
      } "fixture-host";
    duplicateNicId = render
      (bindingFor {
        explicitNicSet = true;
        nics = [
          (builtins.head nics)
          (builtins.head nics)
        ];
      }) "fixture-host";
    cardinality = render
      (bindingFor {
        explicitNicSet = true;
        expectedNicCount = 3;
        inherit nics;
      }) "fixture-host";
    vhostWithoutHostAdapter = render
      (bindingFor {
        explicitNicSet = true;
        expectedNicCount = 1;
        nics = [ (builtins.removeAttrs vhostNic [ "hostAdapter" ]) ];
      }) "fixture-host";
    vhostWithoutModel = render
      (bindingFor {
        explicitNicSet = true;
        expectedNicCount = 1;
        nics = [ (builtins.removeAttrs vhostNic [ "model" ]) ];
      }) "fixture-host";
    legacyWithoutExplicitSet = render
      (bindingFor {
        explicitNicSet = false;
        inherit nics;
      }) "fixture-host";
  };
}
