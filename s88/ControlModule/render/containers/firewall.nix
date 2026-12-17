{
  lib,
  pkgs ? null,
  cpm ? null,
  source ? { },
  uplinks ? { },
  canonicalSites ? { },
  # FS-310-HDS-010-SDS-010-SMS-110: this target slice of the published firewall
  # rule set, in the model vocabulary. `null` means the producer published none,
  # which the firewall module reports if the target needs one.
  canonicalFirewallRules ? null,
  canonicalOverlays ? { },
  runtimeTargetName ? null,
  renderedModel,
}:

let
  firewall = import ../../firewall/default.nix { inherit lib; };
  providerOverlayRuntimeInterfaces = import ../provider-overlay-runtime-interfaces.nix {
    inherit lib;
  };

  attrsOrEmpty = value: if builtins.isAttrs value then value else { };

  runtimeInterfaces =
    if
      renderedModel ? runtimeTarget
      && builtins.isAttrs renderedModel.runtimeTarget
      && builtins.isAttrs (
        (renderedModel.runtimeTarget.effectiveRuntimeRealization or { }).interfaces or null
      )
    then
      renderedModel.runtimeTarget.effectiveRuntimeRealization.interfaces
    else
      { };

  runtimeTarget =
    if renderedModel ? runtimeTarget && builtins.isAttrs renderedModel.runtimeTarget then
      renderedModel.runtimeTarget
    else
      { };

  interfaces =
    let
      renderedInterfaces =
        if
          renderedModel ? interfaces
          && builtins.isAttrs renderedModel.interfaces
          && renderedModel.interfaces != { }
        then
          renderedModel.interfaces
        else
          runtimeInterfaces;
      providerInterfaces = providerOverlayRuntimeInterfaces.materializeMissingProviderOverlayInterfaces {
        inherit runtimeInterfaces renderedInterfaces;
      };
    in
    renderedInterfaces // providerInterfaces;

  wanIfs =
    if renderedModel ? wanInterfaceNames && builtins.isList renderedModel.wanInterfaceNames then
      renderedModel.wanInterfaceNames
    else
      [ ];

  # A provider-created overlay terminator (WireGuard/OpenVPN provider runtime)
  # originates traffic itself over two surfaces named by its canonical provider
  # contract: the underlay WAN interface (WireGuard outer UDP) and the VPN
  # interface (resolver/health probes and host-originated tunnel payload).  Those
  # interfaces do not carry roles.wan because the underlay is a tenant
  # attachment and the VPN device is an overlay adapter, so the generic realized
  # WAN list omits them and the container's output policy drops the tunnel
  # handshake before it can leave.  Read them from the canonical overlay record
  # for the overlay that terminates on this target; do not infer names.
  providerEgressInterfaces =
    let
      overlays = (attrsOrEmpty canonicalOverlays).byOverlay or { };
      targetNames = lib.filter (name: builtins.isString name && name != "") [
        runtimeTargetName
        (attrsOrEmpty (attrsOrEmpty (renderedModel.runtimeTarget or null)).logicalNode or null).name
      ];
      terminatesHere = overlay:
        builtins.any (name: builtins.elem name (overlay.terminateOn or [ ])) targetNames;
      contractOf = overlay:
        attrsOrEmpty (overlay.providerContract or null);
      contractInterfaces = overlay:
        attrsOrEmpty ((contractOf overlay).interfaces or null);
      rawNames = lib.unique (
        lib.concatMap
          (overlay:
            lib.filter
              (name: builtins.isString name && name != "")
              [
                ((contractInterfaces overlay).wan or null)
                ((contractInterfaces overlay).vpn or null)
              ])
          (builtins.filter terminatesHere (builtins.attrValues overlays))
      );
      resolveName =
        name:
        let
          matching = builtins.filter
            (ifName:
              let
                iface = attrsOrEmpty (interfaces.${ifName} or null);
                aliases = if builtins.isList (iface.interfaceAliases or null) then iface.interfaceAliases else [ ];
              in
              ifName == name
              || (iface.runtimeIfName or null) == name
              || (iface.renderedIfName or null) == name
              || (iface.containerInterfaceName or null) == name
              || builtins.elem name aliases)
            (builtins.attrNames interfaces);
          resolved =
            if matching == [ ] then { }
            else attrsOrEmpty (interfaces.${builtins.head matching} or null);
          choose =
            value: builtins.isString value && value != "";
        in
        if choose (resolved.renderedIfName or null) then resolved.renderedIfName
        else if choose (resolved.runtimeIfName or null) then resolved.runtimeIfName
        else if choose (resolved.containerInterfaceName or null) then resolved.containerInterfaceName
        else name;
    in
    map resolveName rawNames;

  lanIfs =
    if renderedModel ? lanInterfaceNames && builtins.isList renderedModel.lanInterfaceNames then
      renderedModel.lanInterfaceNames
    else
      [ ];

  unitKey = if renderedModel ? unitKey then renderedModel.unitKey else null;
  unitName = if renderedModel ? unitName then renderedModel.unitName else null;
  roleName = if renderedModel ? roleName then renderedModel.roleName else null;
  networkBehavior =
    if renderedModel ? networkBehavior && builtins.isAttrs renderedModel.networkBehavior then
      renderedModel.networkBehavior
    else
      { };
  policyModulePath = renderedModel.firewallPolicyPath or null;
  assumptionFamily = renderedModel.assumptionFamily or null;
  preferSiteNode = renderedModel.preferSiteNode or false;
  strictEndpointBindings = renderedModel.strictEndpointBindings or false;

  forwardingIntent = import ../../firewall/lookup/forwarding-intent.nix {
    inherit
      lib
      runtimeTarget
      interfaces
      wanIfs
      lanIfs
      uplinks
      ;
  };

  communication = import ../../firewall/lookup/communication-contract.nix {
    inherit
      lib
      cpm
      runtimeTarget
      ;
    canonicalCollections = { inherit canonicalSites; };
  };

  interfaceView = import ../../firewall/lookup/interface-view.nix {
    inherit
      lib
      interfaces
      wanIfs
      lanIfs
      ;
  };

  endpointMap = import ../../firewall/mapping/policy-endpoints.nix {
    inherit
      lib
      interfaceView
      runtimeTarget
      roleName
      unitName
      preferSiteNode
      strictEndpointBindings
      ;
    currentSite = communication.currentSite;
    communicationContract = communication.communicationContract;
    ownership = communication.ownership;
  };

  policyRelationForwardPairs = import ../../firewall/policy/relation-forward-pairs.nix {
    inherit lib endpointMap;
    communicationContract = communication.communicationContract;
  };

  routeForwardingIntent = forwardingIntent // {
    policyRelationForwardPairs =
      if
        builtins.isList (forwardingIntent.normalizedExplicitForwardPairs or null)
        && forwardingIntent.normalizedExplicitForwardPairs != [ ]
        && (forwardingIntent.nodeForwarding.mode or null) == "explicit-selector-forwarding"
        && (
          (networkBehavior.isSelector or false)
          || (networkBehavior.isUpstreamSelector or false)
          || (networkBehavior.isDownstreamSelector or false)
        )
      then
        [ ]
      else
        policyRelationForwardPairs;
  };

  dnsFacts = import ./dns-services/facts.nix {
    inherit lib renderedModel;
    forwardingIntent = routeForwardingIntent;
  };

  dnsNft =
    if dnsFacts == null then
      null
    else
      import ./dns-services/nft-rules.nix {
        inherit lib pkgs;
        facts = dnsFacts;
      };

  dnsExtraRules =
    if dnsNft == null || !(dnsNft ? inputRules) then
      {
        extraInputRules = [ ];
        extraForwardRules = [ ];
        extraOutputRules = [ ];
      }
    else
      {
        extraInputRules = dnsNft.inputRules;
        extraForwardRules = dnsNft.forwardRules;
        extraOutputRules = dnsNft.outputRules;
      };

  dnsRuntimeAddressSets =
    if dnsNft == null then { } else dnsNft.runtimeAddressSets or { };

  mkFirewallArg =
    nftRuleset: forwardingIntent:
    (
      if builtins.isString nftRuleset && nftRuleset != "" then
        {
          enable = true;
          ruleset = nftRuleset;
        }
      else
        {
          enable = false;
          ruleset = null;
        }
    )
    // {
      inherit forwardingIntent;
      lookup = {
        inherit
          interfaceView
          communication
          endpointMap
          ;
        forwardingIntent = routeForwardingIntent;
      };
    };
in
if cpm == null then
  if renderedModel ? firewall && builtins.isAttrs renderedModel.firewall then
    renderedModel.firewall
  else
    {
      enable = false;
      ruleset = null;
    }
else
  mkFirewallArg (firewall {
    inherit cpm source uplinks;
    canonicalCollections = {
      inherit canonicalSites;
    }
    // (
      if canonicalFirewallRules == null then { } else { inherit canonicalFirewallRules; }
    );
    inherit interfaceView endpointMap;
    communication = communication;
    forwardingIntent = routeForwardingIntent;
    inherit
      unitKey
      unitName
      roleName
      policyModulePath
      assumptionFamily
      preferSiteNode
      strictEndpointBindings
      ;
    inherit
      runtimeTarget
      interfaces
      wanIfs
      lanIfs
      ;
    extraOutputEgressInterfaces = providerEgressInterfaces;
    inherit (dnsExtraRules)
      extraInputRules
      extraForwardRules
      extraOutputRules
      ;
    extraRuntimeAddressSets = dnsRuntimeAddressSets;
  }) routeForwardingIntent
