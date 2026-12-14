{
  lib,
  common,
  interfaces,
}:

let
  inherit (common)
    asStringList
    sortedStrings
    boolLikeFromPaths
    lastStringSegment
    ;

  actualNameForInterface =
    ifName: iface:
    if
      iface ? containerInterfaceName
      && builtins.isString iface.containerInterfaceName
      && iface.containerInterfaceName != ""
    then
      iface.containerInterfaceName
    else if
      iface ? interfaceName && builtins.isString iface.interfaceName && iface.interfaceName != ""
    then
      iface.interfaceName
    else if
      iface ? hostInterfaceName
      && builtins.isString iface.hostInterfaceName
      && iface.hostInterfaceName != ""
    then
      iface.hostInterfaceName
    else if
      iface ? renderedIfName && builtins.isString iface.renderedIfName && iface.renderedIfName != ""
    then
      iface.renderedIfName
    else if iface ? ifName && builtins.isString iface.ifName && iface.ifName != "" then
      iface.ifName
    else
      ifName;

  semanticInterfaceFor =
    iface:
    if iface ? semanticInterface && builtins.isAttrs iface.semanticInterface then
      iface.semanticInterface
    else if iface ? semantic && builtins.isAttrs iface.semantic then
      iface.semantic
    else
      { };

  sourceKindForInterface =
    iface: semanticInterface:
    if semanticInterface ? kind && builtins.isString semanticInterface.kind then
      semanticInterface.kind
    else if iface ? sourceKind && builtins.isString iface.sourceKind then
      iface.sourceKind
    else if
      iface ? connectivity && builtins.isAttrs iface.connectivity && iface.connectivity ? sourceKind
    then
      iface.connectivity.sourceKind
    else
      null;

  rolePaths = {
    localAdapter = [
      [ "localAdapter" ]
      [ "local" ]
      [ "tenantFacing" ]
      [
        "forwarding"
        "localAdapter"
      ]
      [
        "forwarding"
        "participation"
        "localAdapter"
      ]
      [
        "forwarding"
        "traversal"
        "localAdapter"
      ]
      [
        "roles"
        "localAdapter"
      ]
      [
        "roles"
        "tenantFacing"
      ]
    ];
    uplink = [
      [ "uplink" ]
      [ "upstream" ]
      [
        "forwarding"
        "uplink"
      ]
      [
        "forwarding"
        "participation"
        "uplink"
      ]
      [
        "roles"
        "uplink"
      ]
      [
        "roles"
        "upstream"
      ]
      [
        "roles"
        "wan"
      ]
    ];
    transit = [
      [ "transit" ]
      [
        "forwarding"
        "transit"
      ]
      [
        "forwarding"
        "participation"
        "transit"
      ]
      [
        "forwarding"
        "participatesInTraversal"
      ]
      [
        "roles"
        "transit"
      ]
    ];
    exitEligible = [
      [ "exitEligible" ]
      [
        "egress"
        "exitEligible"
      ]
      [
        "egress"
        "upstreamSelectionEligible"
      ]
      [
        "forwarding"
        "exitEligible"
      ]
    ];
    natEnabled = [
      [ "nat" ]
      [
        "nat"
        "enable"
      ]
      [ "masquerade" ]
      [
        "masquerade"
        "enable"
      ]
      [
        "egress"
        "nat"
      ]
      [
        "egress"
        "nat"
        "enable"
      ]
      [
        "egress"
        "masquerade"
      ]
      [
        "egress"
        "masquerade"
        "enable"
      ]
    ];
    clampMss = [
      [ "clampMss" ]
      [ "tcpMssClamp" ]
      [
        "egress"
        "clampMss"
      ]
      [
        "egress"
        "tcpMssClamp"
      ]
    ];
    wan = [
      [ "wan" ]
      [
        "roles"
        "wan"
      ]
    ];
  };

  rawInterfaceEntries = map (
    ifName:
    let
      iface = interfaces.${ifName};
      semanticInterface = semanticInterfaceFor iface;
      backingRef =
        if iface ? backingRef && builtins.isAttrs iface.backingRef then iface.backingRef else { };
      backingRefIdTail =
        if backingRef ? id && builtins.isString backingRef.id then
          lastStringSegment "::" backingRef.id
        else
          null;
    in
    {
      key = ifName;
      name = actualNameForInterface ifName iface;
      inherit iface semanticInterface backingRef;
      sourceKind = sourceKindForInterface iface semanticInterface;
      refs = sortedStrings (
        [
          ifName
          (actualNameForInterface ifName iface)
          (iface.renderedIfName or null)
          (iface.interfaceName or null)
          (iface.containerInterfaceName or null)
          (iface.hostInterfaceName or null)
          (iface.ifName or null)
          (iface.realizationPortName or null)
          (iface.sourceInterface or null)
          (iface.connectivity.upstream or null)
          (backingRef.name or null)
          backingRefIdTail
          (backingRef.kind or null)
        ]
        ++ (asStringList (iface.interfaceAliases or [ ]))
      );
      # THE NAMES THAT IDENTIFY THE INTERFACE, AS OPPOSED TO THE ONES THAT RELATE IT.
      #
      # `refs` above is deliberately generous: a forwarding pair may name an
      # interface by a relationship (`connectivity.upstream`, a backing-ref
      # segment) and an nft interface expression can list every match, so the
      # loose set is harmless there. A canonical field that states ONE interface
      # (a firewall pair's `iifname`/`oifname`, a NAT surface, a policy rule's
      # ingress) is a different question: on the neon core target,
      # `oifname = "wan"` also matched `ppp0` through its backing-ref name, which
      # names the uplink the session rides on, not a second identity. Resolution
      # therefore reads only the names this interface is known by -- the modelled
      # key and the runtime names the model and the target publish for it -- and
      # deliberately not the alias list, which carries relationship names too.
      identityNames = sortedStrings [
        ifName
        (actualNameForInterface ifName iface)
        (iface.renderedIfName or null)
        (iface.runtimeIfName or null)
        (iface.interfaceName or null)
        (iface.containerInterfaceName or null)
        (iface.hostInterfaceName or null)
        (iface.realizationPortName or null)
      ];
    }
  ) (lib.sort builtins.lessThan (builtins.attrNames interfaces));

  interfaceEntries = map (
    entry:
    let
      roots = [
        entry.iface
        entry.semanticInterface
      ];
    in
    entry
    // {
      explicit = {
        explicitLocalAdapter = boolLikeFromPaths {
          inherit roots;
          paths = rolePaths.localAdapter;
        };
        explicitUplink = boolLikeFromPaths {
          inherit roots;
          paths = rolePaths.uplink;
        };
        explicitTransit = boolLikeFromPaths {
          inherit roots;
          paths = rolePaths.transit;
        };
        explicitExitEligible = boolLikeFromPaths {
          inherit roots;
          paths = rolePaths.exitEligible;
        };
        explicitNatEnabled = boolLikeFromPaths {
          inherit roots;
          paths = rolePaths.natEnabled;
        };
        explicitClampMss = boolLikeFromPaths {
          inherit roots;
          paths = rolePaths.clampMss;
        };
        explicitWan = boolLikeFromPaths {
          inherit roots;
          paths = rolePaths.wan;
        };
      };
    }
  ) rawInterfaceEntries;

  namesForInterfaceToken =
    token:
    sortedStrings (
      map (entry: entry.name) (lib.filter (entry: builtins.elem token entry.refs) interfaceEntries)
    );

  # A PROVIDER SESSION IS THE WAN SURFACE THE FIREWALL SPELLS.
  #
  # The canonical slice names the L2 handoff (`wan`: the bridge port networkd
  # creates), while a PPPoE core sends and receives payload on the session the
  # CPM publishes beside it (`ppp0`: `sourceKind = "pppoe-session"`,
  # `adapterClass = "provider-session"`, `runtimeAdapter = "ppp0"`). The model
  # states translation on the selected exit (FS-420); the concrete adapter is a
  # realization fact, and the CPM already publishes it as `runtimeAdapter` on
  # the logical WAN record. Emitting `oifname "wan"` there matches no packet:
  # the core's own ping leaves ppp0 and succeeds, while every forwarded tenant
  # packet leaves ppp0 with its private source and no masquerade.
  #
  # This is the same name-resolution duty as `clients` -> `clie`, using the
  # target's published adapter rather than inferring a role or a name.
  runtimeAdapterNameForEntry =
    entry:
    let
      adapter = entry.iface.runtimeAdapter or null;
    in
    if
      builtins.isString adapter
      && adapter != ""
      && adapter != entry.name
      && builtins.any (candidate: candidate.name == adapter) interfaceEntries
    then
      adapter
    else
      entry.name;

  resolveInterfaceTokens =
    tokens:
    let
      names = asStringList tokens;
      unresolved = sortedStrings (
        lib.filter (token: token != "" && namesForInterfaceToken token == [ ]) names
      );
    in
    if unresolved != [ ] then
      throw "FS-310-HDS-010-SDS-010-SMS-120: forwarding-intent interface token(s) ${
        builtins.concatStringsSep ", " (map (t: "'${t}'") unresolved)
      } name no modeled interface (${
        builtins.concatStringsSep ", " (map (entry: entry.name) interfaceEntries)
      }); the canonical bundle must name the interfaces it means"
    else
      sortedStrings (lib.concatMap (token: namesForInterfaceToken token) names);

  # A CANONICAL FIELD THAT STATES ONE INTERFACE GETS ONE INTERFACE.
  #
  # `resolveInterfaceTokens` answers with a list because a forwarding pair may
  # legitimately name an interface relationally and the emitter lists every
  # match. A pair record's `iifname`/`oifname`, a NAT masquerade surface and a
  # policy rule's `iif` name a single interface, so they resolve through the
  # identity names only, and zero or several identities is a diagnostic -- the
  # renderer never chooses one.
  resolveInterfaceName =
    token:
    let
      matches = lib.unique (
        map runtimeAdapterNameForEntry (
          lib.filter (entry: builtins.elem token entry.identityNames) interfaceEntries
        )
      );
    in
    if builtins.length matches == 1 then
      builtins.head matches
    else
      throw "FS-310-HDS-010-SDS-010-SMS-120: canonical interface name '${token}' resolves to ${toString (builtins.length matches)} interface(s) of this target (${
        builtins.concatStringsSep ", " matches
      }); a canonical field that states one interface must name exactly one, and the renderer will not choose";
in
{
  inherit
    interfaceEntries
    resolveInterfaceTokens
    resolveInterfaceName
    ;
  interfaceNames = sortedStrings (map (entry: entry.name) interfaceEntries);
}
