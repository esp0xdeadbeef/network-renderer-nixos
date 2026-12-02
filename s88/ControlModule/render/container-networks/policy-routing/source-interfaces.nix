{
  lib,
  interfaces,
  interfaceNames,
  renderedInterfaceNames,
  addressForFamily,
  ipv4PeerFor31,
  ipv6PeerFor127,
  policyRoutingSources ? { },
  forwardingRules ? [ ],
}:

let
  renderedNameFor = name: renderedInterfaceNames.${name};

  routeUsesGateway =
    gateway: route:
    gateway != null && ((route.via4 or null) == gateway || (route.via6 or null) == gateway);

  interfacePeerForFamily =
    family: iface:
    let
      address = addressForFamily family iface;
    in
    if family == 6 then ipv6PeerFor127 address else ipv4PeerFor31 address;

  interfaceRoutesTowardTarget =
    targetName: sourceName:
    let
      targetIfKey = lib.findFirst (name: renderedNameFor name == targetName) null interfaceNames;
      targetIface = if targetIfKey == null then { } else interfaces.${targetIfKey} or { };
      sourceIface = interfaces.${sourceName} or { };
      routes = sourceIface.routes or [ ];
      targetPeer4 = interfacePeerForFamily 4 targetIface;
      targetPeer6 = interfacePeerForFamily 6 targetIface;
    in
    builtins.any (
      route:
      builtins.isAttrs route && (routeUsesGateway targetPeer4 route || routeUsesGateway targetPeer6 route)
    ) routes;

  namesFor =
    name:
    lib.unique (
      [ name ] ++ lib.optionals (builtins.hasAttr name renderedInterfaceNames) [ (renderedNameFor name) ]
    );

  interfaceKeysForRenderedName =
    renderedName: lib.filter (name: renderedNameFor name == renderedName) interfaceNames;

  routeList =
    routes:
    if builtins.isList routes then
      routes
    else if builtins.isAttrs routes then
      (routes.ipv4 or [ ]) ++ (routes.ipv6 or [ ])
    else
      [ ];

  isServiceDnsReachabilityRoute =
    route:
    builtins.isAttrs route && (((route.intent or { }).kind or null) == "service-dns-reachability");

  routeReachesTarget =
    targetName: route:
    let
      targetIfKey = lib.findFirst (name: renderedNameFor name == targetName) null interfaceNames;
      targetIface = if targetIfKey == null then { } else interfaces.${targetIfKey} or { };
      gateway =
        if builtins.isString (route.via4 or null) then
          route.via4
        else if builtins.isString (route.via6 or null) then
          route.via6
        else
          null;
      peer4 = interfacePeerForFamily 4 targetIface;
      peer6 = interfacePeerForFamily 6 targetIface;
    in
    gateway != null && (gateway == peer4 || gateway == peer6);

  interfaceHasServiceDnsRouteFor =
    targetName: sourceName:
    builtins.any (route: isServiceDnsReachabilityRoute route && routeReachesTarget targetName route) (
      routeList ((interfaces.${sourceName} or { }).routes or [ ])
    );

  interfaceKeyFor =
    name:
    if builtins.hasAttr name renderedInterfaceNames then
      name
    else
      let
        matches = interfaceKeysForRenderedName name;
      in
      if builtins.length matches == 1 then
        builtins.head matches
      else if matches == [ ] then
        # A NAME THAT RESOLVES TO NO INTERFACE IS NOT AN INTERFACE.
        #
        # This returned `name` unchanged, so a forwarding rule that referred to
        # an interface the bundle never published still produced a rule whose
        # source or target was that raw token -- a rule no canonical record
        # backs, and one the platform silently drops. FS-310-HDS-010-SDS-010-
        # SMS-120: the renderer does not forward a token it could not resolve.
        throw
          "FS-310-HDS-010-SDS-010-SMS-120: policy-routing interface token '${name}' resolves to no modeled interface on this target; the renderer must not forward an unbacked name"
      else
        throw "FS-310-HDS-010-SDS-010-SMS-120: policy-routing interface token '${name}' resolves to ${toString (builtins.length matches)} modeled interfaces; the lookup must be unique";

  normalizeInterfaceKeys = names: lib.unique (map interfaceKeyFor names);

  hasAcceptForwardingRule =
    fromNames: toNames:
    builtins.any (
      rule:
      builtins.isAttrs rule
      && (rule.action or null) == "accept"
      && routeSelectableForwardingRule rule
      && builtins.elem (rule.fromInterface or null) fromNames
      && builtins.elem (rule.toInterface or null) toNames
    ) forwardingRules;

  hasServiceDnsForwardingRule =
    fromNames: toNames:
    builtins.any (
      rule:
      builtins.isAttrs rule
      && (rule.action or null) == "accept"
      && (rule.trafficType or null) == "dns"
      && builtins.elem (rule.fromInterface or null) fromNames
      && builtins.elem (rule.toInterface or null) toNames
    ) forwardingRules;

  hasSourceScope =
    rule:
    builtins.isList (rule.sourcePrefixes or null) && rule.sourcePrefixes != [ ]
    || builtins.isList (rule.sourceFiles or null) && rule.sourceFiles != [ ];

  hasSpecificTrafficType =
    rule:
    builtins.isString (rule.trafficType or null) && rule.trafficType != "" && rule.trafficType != "any";

  hasLayer4Scope =
    rule: hasSpecificTrafficType rule || (builtins.isList (rule.match or null) && rule.match != [ ]);

  routeSelectableForwardingRule =
    rule:

    !(hasLayer4Scope rule) || hasSourceScope rule;

  acceptedForwardSourcesFor =
    targetName:
    let
      targetNames = lib.unique ([ targetName ] ++ interfaceKeysForRenderedName targetName);
    in
    lib.filter (name: hasAcceptForwardingRule (namesFor name) targetNames) interfaceNames;

  acceptedForwardTargetsFor =
    targetName:
    let
      sourceNames = lib.unique ([ targetName ] ++ interfaceKeysForRenderedName targetName);
    in
    lib.filter (name: hasAcceptForwardingRule sourceNames (namesFor name)) interfaceNames;

  serviceDnsForwardTargetsFor =
    targetName:
    let
      sourceNames = lib.unique ([ targetName ] ++ interfaceKeysForRenderedName targetName);
    in
    lib.filter (
      name:
      hasServiceDnsForwardingRule sourceNames (namesFor name)
      && interfaceHasServiceDnsRouteFor targetName name
    ) interfaceNames;
in
{
  forTarget =
    targetName:
    let
      unitSourcesRaw = policyRoutingSources.${targetName} or null;
      unitSources = if unitSourcesRaw == null then null else normalizeInterfaceKeys unitSourcesRaw;
      selfSources = lib.filter (name: renderedNameFor name == targetName) interfaceNames;
      acceptedForwardSources = acceptedForwardSourcesFor targetName;
      acceptedForwardTargets = acceptedForwardTargetsFor targetName;
      serviceDnsForwardTargets = serviceDnsForwardTargetsFor targetName;
    in
    if unitSources != null then
      lib.unique (
        unitSources ++ acceptedForwardSources ++ acceptedForwardTargets ++ serviceDnsForwardTargets
      )
    else
      lib.unique (
        selfSources ++ acceptedForwardSources ++ acceptedForwardTargets ++ serviceDnsForwardTargets
      );

  forTargetRules =
    targetName:
    let
      unitSourcesRaw = policyRoutingSources.${targetName} or null;
      unitSources = if unitSourcesRaw == null then null else normalizeInterfaceKeys unitSourcesRaw;
      selfSources = lib.filter (name: renderedNameFor name == targetName) interfaceNames;
      acceptedForwardSources = acceptedForwardSourcesFor targetName;
    in
    if acceptedForwardSources != [ ] then
      lib.unique (selfSources ++ acceptedForwardSources)
    else if unitSources != null then
      lib.unique unitSources
    else
      selfSources;
}
