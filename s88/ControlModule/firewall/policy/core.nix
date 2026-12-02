{
  lib,
  interfaceView ? null,
  forwardingIntent ? null,
  communicationContract ? { },
  ownership ? { },
  source ? { },
  unitName ? null,
  runtimeTarget ? { },
  interfaces ? { },
  wanIfs ? [ ],
  lanIfs ? [ ],
  uplinks ? { },
  ...
}:

let
  common = import ./core/common.nix { inherit lib; };

  interfaceSet = import ./core/interfaces.nix {
    inherit
      lib
      interfaceView
      interfaces
      wanIfs
      lanIfs
      common
      ;
  };

  catalog = import ./core/catalog.nix {
    inherit
      communicationContract
      ownership
      source
      common
      ;
  };

  serviceNat = import ./core/service-nat.nix {
    inherit
      lib
      catalog
      interfaceSet
      common
      ;
    natIntent = runtimeTarget.natIntent or { };
  };

  forwarding = import ./core/forwarding.nix {
    inherit
      lib
      forwardingIntent
      uplinks
      interfaceView
      ;
    inherit (interfaceSet)
      wanNames
      lanNames
      forwardEgressNames
      overlayIngressNames
      adapterNames
      ;
  };

  renderedNat = import ./core/render-nat.nix {
    inherit lib serviceNat;
    inherit (common) relationNameOf;
  };

  underlayInput = import ./core/underlay-input.nix {
    inherit lib catalog;
  };
  renderInterfaceSet =
    names:
    if builtins.length names == 1 then
      "\"${builtins.head names}\""
    else
      "{ ${builtins.concatStringsSep ", " (map (name: "\"${name}\"") names)} }";
  renderPortSet =
    ports:
    if builtins.length ports == 1 then
      toString (builtins.head ports)
    else
      "{ ${builtins.concatStringsSep ", " (map toString ports)} }";
  explicitTransitUnderlayNames =
    if forwardingIntent != null && builtins.isAttrs forwardingIntent then
      lib.filter (name: builtins.elem name interfaceSet.adapterNames) (
        (forwardingIntent.explicitTransitNames or [ ]) ++ (forwardingIntent.resolvedTransitNames or [ ])
      )
    else
      [ ];
  overlayUnderlayNames =
    if explicitTransitUnderlayNames != [ ] then
      common.sortedStrings explicitTransitUnderlayNames
    else if interfaceSet.overlayIngressNames == [ ] then
      interfaceSet.lanNames
    else
      common.sortedStrings (
        lib.subtractLists interfaceSet.overlayIngressNames interfaceSet.forwardEgressNames
      );

  hasTrafficType =
    name: builtins.any (t: (t.name or null) == name) (communicationContract.trafficTypes or [ ]);

  inputRules = [
    ''
      icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit, nd-router-advert } accept comment "allow-ipv6-nd-ra"
    ''
  ]
  ++ lib.optional (interfaceSet.overlayIngressNames != [ ]) ''
    iifname ${renderInterfaceSet interfaceSet.overlayIngressNames} accept comment "allow-overlay-to-core"
  ''
  ++ lib.optional (overlayUnderlayNames != [ ] && underlayInput.udpPorts != [ ]) ''
    iifname ${renderInterfaceSet overlayUnderlayNames} meta l4proto udp udp dport ${renderPortSet underlayInput.udpPorts} accept comment "allow-overlay-underlay-to-core"
  ''
  ++ lib.optional (overlayUnderlayNames != [ ] && hasTrafficType "icmp") ''
    iifname ${renderInterfaceSet overlayUnderlayNames} meta nfproto ipv4 ip protocol icmp accept comment "allow-selector-lane-health-probe"
  ''
  ++ lib.optional (overlayUnderlayNames != [ ] && hasTrafficType "bfd") ''
    iifname ${renderInterfaceSet overlayUnderlayNames} meta l4proto udp udp dport 3784 accept comment "allow-selector-bfd"
  '';

in
# A CORE ALWAYS HAS A FIREWALL POSTURE; NO WAN/LAN IS NOT "NO FIREWALL".
#
# This returned `null` when the target carried neither a WAN nor a LAN
# interface, and `firewall/default.nix` turns `null` into "no policy module" ->
# `nftables.enable = false`. A core whose interfaces are all overlay/fabric then
# ran with no firewall at all -- no baseline `policy drop`, and no acceptance for
# the provider-created overlay it forwards for, which is what
# FS-710-HDS-010-SDS-010-SMS-020 requires and FS-320-HDS-010-SDS-010-SMS-030
# asserts:
#
#   FWPROBE s-router-core-nebula enable=0 role=core policy=.../policy/core.nix rulesetLen=0
#   FWPROBE b-router-core-nebula enable=0 role=core policy=.../policy/core.nix rulesetLen=0
#   (access roles on the same fixture: rulesetLen=2256 / 2335)
#
# The rule lists below are built from the interface sets and forwarding facts, so
# a core with no WAN/LAN still emits the baseline chains and whatever it does
# carry (overlay ingress, mangle/clamp, NAT) -- nothing is invented, and the
# absence of a fact no longer disables the posture.
{
  tableName = "router";
  inputPolicy = "drop";
  outputPolicy = "accept";
  forwardPolicy = "drop";
  inherit inputRules;
  inherit (forwarding)
    forwardPairs
    natInterfaces
    nat4SourcePrefixes
    nat6Interfaces
    nat6SourcePrefixes
    clampMssInterfaces
    ;
  clampMssMtuByName = interfaceSet.mtuByName;
  inherit (renderedNat)
    natPostroutingRules4
    natPostroutingRules6
    natPreroutingRules4
    natPreroutingRules6
    ;
  forwardRules = renderedNat.portForwardForwardRules;
}
