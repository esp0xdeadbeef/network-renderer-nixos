{
  lib,
  interfaces,
  policyTableForRenderedName,
  peers,
}:

let
  stripPrefixLength =
    prefix: if builtins.isString prefix then lib.head (lib.splitString "/" prefix) else null;

  familyOf =
    source:
    let
      prefix = source.prefix or "";
    in
    if lib.hasInfix ":" prefix then
      6
    else if lib.hasInfix "." prefix then
      4
    else
      (source.family or null);

  isHostPrefix =
    source:
    let
      prefix = source.prefix or "";
      family = familyOf source;
    in
    builtins.isString prefix
    && ((family == 4 && lib.hasSuffix "/32" prefix) || (family == 6 && lib.hasSuffix "/128" prefix));

  containerLocalFabricAddresses = lib.unique (
    builtins.filter (addr: builtins.isString addr && addr != "") (
      lib.concatMap (
        ifName:
        let
          iface = interfaces.${ifName} or { };
          own4 = peers.addressForFamily 4 iface;
          own6 = peers.addressForFamily 6 iface;
        in
        [
          own4
          (peers.ipv4PeerFor31 own4)
          own6
          (peers.ipv6PeerFor127 own6)
        ]
      ) (builtins.attrNames interfaces)
    )
  );

  isContainerLocalFabricAddress =
    addr: builtins.isString addr && builtins.elem addr containerLocalFabricAddresses;

  matchesInterfaceOrigin =
    interfaceName: source:
    let
      accesses =
        if builtins.isAttrs (source.origin or null) && builtins.isList (source.origin.accesses or null) then
          source.origin.accesses
        else
          [ ];
      tableId = policyTableForRenderedName interfaceName;
      ownTable =
        if builtins.isAttrs (source.origin or null) && builtins.isInt (source.origin.tableId or null) then
          source.origin.tableId
        else
          null;
    in

    if ownTable != null then
      tableId != null && tableId == ownTable
    else
      accesses == [ ] || (tableId != null && builtins.elem tableId accesses);
in
{
  # THE NEXT HOP IS A MODEL FACT OR THERE IS NO ROUTE.
  #
  # This built the gateway from the interface's own /31 address
  # (`ipv4PeerFor31`), i.e. the renderer computed a p2p peer the model never
  # published and installed a route to it. AGENTS.md: a renderer maps named facts;
  # when the fact is absent it emits nothing, not a plausible substitute. A source
  # record that names its exit states `via4`/`via6` (or `gateway`); without one
  # this returns no route at all.
  routeFor =
    ifName: source:
    let
      iface = interfaces.${ifName};
      family = familyOf source;
      gateway =
        if builtins.isString (source.via6 or null) && source.via6 != "" then
          source.via6
        else if builtins.isString (source.via4 or null) && source.via4 != "" then
          source.via4
        else if builtins.isString (source.gateway or null) && source.gateway != "" then
          source.gateway
        else
          null;
      sourceAddress = stripPrefixLength (source.prefix or "");
    in
    if gateway == null || !(isHostPrefix source) || isContainerLocalFabricAddress sourceAddress then
      null
    else
      {
        dst = source.prefix;
        intent.kind = "runtime-origin-source-reachability";
      }
      // (if family == 6 then { via6 = gateway; } else { via4 = gateway; });

  inherit matchesInterfaceOrigin;
}
