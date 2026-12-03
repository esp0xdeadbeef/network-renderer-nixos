{
  lib,
  containerModel,
  canonicalPolicyRoutesByInterface ? { },
  canonicalTenantLaneTableByInterface ? { },
  canonicalTenantLaneFamilyTableByInterface ? { },
  modelledTenantPrefixes ? [ ],

  relationEgressInterfaces ? [ ],
  interfaces,
  interfaceNames,
  renderedInterfaceNames,
  networkManagerInterfaces,
  keepInterfaceRoutesInMain,
  isUpstreamSelectorCoreInterface,
  isAccessGateway,
  advertisedOnlinkRoutesByInterface,
  policyRoutingByInterface,
  modeledScopedDestinationsByLane,
  mkRoute,
  isExternalValidationDelegatedPrefixRoute,
  delegatedPrefixSourceForRoute,
  mkDynamicWanNetworkConfig,
  mkDynamicWanDhcpV4Config,
  mkDynamicWanIpv6AcceptRAConfig,
  needsIpv6AcceptRA,
  isDynamicallyAddressed,
  util,
  skipInterfaceNames ? [ ],
}:

let
  inherit (util) interfaceNameFor;
  peers = import ./policy-routing/peers.nix {
    inherit lib util;
  };

  routeGateway =
    route:
    if builtins.isString (route.via4 or null) && route.via4 != "" then
      {
        family = 4;
        gateway = route.via4;
      }
    else if builtins.isString (route.via6 or null) && route.via6 != "" then
      {
        family = 6;
        gateway = route.via6;
      }
    else if builtins.isString (route.Gateway or null) && route.Gateway != "" then
      {
        family = if lib.hasInfix ":" route.Gateway then 6 else 4;
        gateway = route.Gateway;
      }
    else
      null;

  interfacePeerForFamily =
    family: iface:
    let
      address = peers.addressForFamily family iface;
    in
    if family == 6 then peers.ipv6PeerFor127 address else peers.ipv4PeerFor31 address;

  isPointToPointIf =
    iface: lib.any (a: lib.hasSuffix "/127" a || lib.hasSuffix "/31" a) (iface.addresses or [ ]);

  routeGatewayMatchesInterface =
    iface: route:
    let
      gateway = routeGateway route;
    in
    gateway == null || interfacePeerForFamily gateway.family iface == gateway.gateway;
  routeGatewayExplicitlyMatchesInterface =
    iface: route:
    let
      gateway = routeGateway route;
    in
    gateway != null && interfacePeerForFamily gateway.family iface == gateway.gateway;

  isPolicyOnlyRoute =
    route:
    builtins.isAttrs route
    && ((route.policyOnly or false) == true || (route._s88PolicyOnly or false) == true);

  isServiceIngressRoute =
    route:
    builtins.isAttrs route
    && (route.proto or null) == "service-ingress"
    && (route.policyOnly or false) != true
    && (route._s88PolicyOnly or false) != true;

  isHostDestination =
    destination:
    builtins.isString destination
    && destination != ""
    && (
      !(lib.hasInfix "/" destination)
      || lib.hasSuffix "/32" destination
      || lib.hasSuffix "/128" destination
    );

  isServiceIngressMainRoute =
    route: isServiceIngressRoute route && isHostDestination (route.dst or route.Destination or null);

  isMainTableRoute = route: !(route ? Table) || route.Table == 254;

  isDefaultRoute =
    route:
    (route.Destination or null) == "0.0.0.0/0"
    || (route.Destination or null) == "::/0"
    || (route.Destination or null) == "0000:0000:0000:0000:0000:0000:0000:0000/0";

  isMainTableDefaultRoute = route: isMainTableRoute route && isDefaultRoute route;

  isRoutedDefaultRoute =
    route:
    builtins.isAttrs route
    && ((route.intent or { }).kind or null) == "default-reachability"
    && (route.dst or null) != null
    && (route.dst or null) != "0.0.0.0/0"
    && (route.dst or null) != "::/0"
    && (route.dst or null) != "0000:0000:0000:0000:0000:0000:0000:0000/0";

  localOriginEgressRuleFor =
    ifName: interfaceName: iface:
    let
      tableId = policyRuleDhcpTableForInterface ifName interfaceName;
      networkConfig = mkDynamicWanNetworkConfig iface;
      isDynamicWan = (networkConfig.DHCP or "no") != "no";
    in
    if isDynamicWan && tableId != null then
      {
        Family = "both";
        Priority = 32765;
        Table = tableId;
      }
    else
      null;

  policyRuleDhcpTableForInterface =
    ifName: interfaceName:
    let
      tables = lib.unique (
        lib.filter builtins.isInt (
          map (
            rule:
            if
              (rule.IncomingInterface or null) == interfaceName
              && builtins.isInt (rule.Table or null)
              && rule.Table != 254
            then
              rule.Table
            else
              null
          ) (policyRoutingByInterface.rules.${ifName} or [ ])
        )
      );
    in
    if builtins.length tables == 1 then builtins.head tables else null;

  stripRouteMetadata =
    route:
    builtins.removeAttrs route [
      "_s88PolicyOnly"
      "_s88IntentKind"
      "_s88Multipath"
      "_s88Table"
      "sourceFile"
      "delegatedPrefix"
      "family"
      "proto"
      "intent"
      "reason"
      "lane"
      "policyOnly"
    ];
  placementAgreement = import ./placement-agreement.nix { inherit lib; };

  tenantPrefixOwners =
    if builtins.isAttrs (((containerModel.site or { }).tenantPrefixOwners or null)) then
      (containerModel.site or { }).tenantPrefixOwners
    else
      { };
  prefixOwnerForRoute =
    route:
    let
      destination = route.Destination or route.dst or null;
      family =
        if !(builtins.isString destination) then
          null
        else if lib.hasInfix ":" destination then
          6
        else
          4;
      key = if family == null then null else "${toString family}|${destination}";
      entry =
        if key != null && builtins.hasAttr key tenantPrefixOwners then tenantPrefixOwners.${key} else { };
    in
    entry.owner or null;
  routeReturnsToInterfaceLane =
    iface: route:
    let
      lane = (iface.backingRef or { }).lane or { };
      laneAccess = if builtins.isAttrs lane then lane.access or null else null;
      owner = prefixOwnerForRoute route;
    in
    builtins.isString laneAccess && laneAccess != "" && owner == laneAccess;

  isFabricHostRoute =
    route:
    isHostDestination (route.dst or route.Destination or null)
    && ((route.intent or { }).kind or null) == "internal-reachability";

  isDiagnosticMainRoute =
    iface: route:
    builtins.isAttrs route
    && !(isPolicyOnlyRoute route)
    && !(isDefaultRoute route)
    && (route._s88IntentKind or null) == "internal-reachability"
    && (
      routeReturnsToInterfaceLane iface route

      || (isAccessGateway && prefixOwnerForRoute route != null)
    )
    && routeGatewayExplicitlyMatchesInterface iface route;

  nixosOwnsInterface =
    iface:
    let
      materialization = ((iface.materialization or { }).nixos or { });
    in
    (materialization.ownsInterface or false) == true
    || (materialization.owner or null) == "network-renderer-nixos";

  isProviderCreatedInterface =
    iface: (iface.sourceKind or null) == "overlay" && !nixosOwnsInterface iface;

  isPppoeSessionInterface =
    iface:
    (iface.sourceKind or null) == "pppoe-session"
    || ((iface.connectivity or { }).sourceKind or null) == "pppoe-session"
    || ((iface.backingRef or { }).kind or null) == "pppoe-session";

  interfaceUnits = builtins.listToAttrs (
    lib.filter (entry: entry != null) (
      lib.imap0 (
        index: ifName:
        let
          iface = interfaces.${ifName};
          interfaceName = renderedInterfaceNames.${ifName};

          canonicalTenantLaneTable = canonicalTenantLaneTableByInterface.${ifName} or null;
          # Per-family lane tables: a lane whose exit exists for one family only
          # must not get a rule for the other (FS-540-045 family cardinality;
          # measured on the cobalt HAT bundle 2026-12-02: access-clients uplink
          # tables carried an IPv6 default and no IPv4 default).
          canonicalTenantLaneFamilyTable =
            let
              fam = canonicalTenantLaneFamilyTableByInterface.${ifName} or { };
            in
            if builtins.isAttrs fam then fam else { };
          laneFamilyRule = family: tableId: {
            Family = family;
            IncomingInterface = interfaceName;
            Priority = canonicalTenantLaneTable + 20000;
            Table = tableId;
          };
          dropDerivedDefault = route: canonicalTenantLaneTable != null && isDefaultRoute route;

          dhcpOwnsDefault = isDynamicallyAddressed iface;
          dropGatewaylessDefault =
            route:
            dhcpOwnsDefault
            && (route.Gateway or null) == null
            && ((route.Destination or "") == "0.0.0.0/0" || (route.Destination or "") == "::/0");
          rawRoutes = (iface.routes or [ ]) ++ (advertisedOnlinkRoutesByInterface.${ifName} or [ ]);
          renderedInterfaceName = renderedInterfaceNames.${ifName};
          keepStaticRoutesInMain =
            keepInterfaceRoutesInMain || isUpstreamSelectorCoreInterface renderedInterfaceName;
          mainStaticRawRoutes =
            if keepInterfaceRoutesInMain then
              staticRawRoutes
            else
              lib.filter (route: routeGatewayMatchesInterface iface route) staticRawRoutes;
          serviceIngressMainRawRoutes = lib.filter (
            route: isServiceIngressMainRoute route && routeGatewayMatchesInterface iface route
          ) staticRawRoutes;
          fabricHostMainRoutes = lib.filter (
            route: isFabricHostRoute route && routeGatewayMatchesInterface iface route
          ) staticRawRoutes;
          routedDefaultMainRawRoutes =
            if keepStaticRoutesInMain then
              [ ]
            else
              lib.filter (
                route: isRoutedDefaultRoute route && routeGatewayMatchesInterface iface route
              ) staticRawRoutes;

          interfaceLane = ((interfaces.${ifName}.backingRef or { }).lane or { }).access or null;
          modeledLaneDestinations = modeledScopedDestinationsByLane.${interfaceLane} or [ ];
          isSupersededByModelRoute =
            route:
            let
              dst = route.dst or route.Destination or null;
              gateway = route.via4 or route.via6 or route.Gateway or null;
              modeled = builtins.filter (m: (m.dst or null) == dst) modeledLaneDestinations;
            in
            builtins.any (m: gateway != null && gateway != (m.via4 or m.via6 or null)) modeled;
          hasPolicyOnlyTwin =
            route:
            builtins.any (
              other:
              builtins.isAttrs other
              && isPolicyOnlyRoute other
              && (other.dst or other.Destination or null) == (route.dst or route.Destination or null)
            ) (policyRoutingByInterface.routes.${ifName} or [ ]);
          staticRawRoutes = lib.filter (
            route:
            !(isExternalValidationDelegatedPrefixRoute route)
            && !(isPolicyOnlyRoute route)
            && !(hasPolicyOnlyTwin route)
          ) rawRoutes;
          policyMainRoutes = lib.optionals keepInterfaceRoutesInMain (
            map (route: builtins.removeAttrs route [ "Table" ]) (
              lib.filter (route: !(isPolicyOnlyRoute route) && !(dropDerivedDefault route)) (
                policyRoutingByInterface.routes.${ifName} or [ ]
              )
            )
          );
          diagnosticMainRoutes = map (route: builtins.removeAttrs route [ "Table" ]) (
            lib.filter (isDiagnosticMainRoute iface) (policyRoutingByInterface.routes.${ifName} or [ ])
          );

          installedDerivedRoutes = builtins.filter (
            route:
            let
              dst = route.dst or route.Destination or null;
              isHost = builtins.isString dst && (lib.hasSuffix "/32" dst || lib.hasSuffix "/128" dst);
            in
            !(dropDerivedDefault route)
            && !(
              isHost
              && builtins.any (
                other:
                let
                  od = other.dst or other.Destination or null;
                in
                builtins.isString od
                && lib.hasInfix "/31" od
                && lib.hasPrefix (builtins.head (lib.splitString "/" dst)) od
              ) (fabricHostMainRoutes ++ serviceIngressMainRawRoutes)
            )
          ) (dropDerivedCopies ifName (policyRoutingByInterface.routes.${ifName} or [ ]));

          renderedRoutes =
            (lib.optionals keepStaticRoutesInMain (
              lib.filter (route: route != null) (map mkRoute mainStaticRawRoutes)
            ))
            ++ (lib.optionals (!keepStaticRoutesInMain) (
              lib.filter (route: route != null) (map mkRoute serviceIngressMainRawRoutes)
            ))
            ++ (lib.optionals (!keepStaticRoutesInMain) (
              lib.filter (route: route != null) (map mkRoute fabricHostMainRoutes)
            ))
            ++ (lib.filter (route: route != null) (map mkRoute routedDefaultMainRawRoutes))
            ++ policyMainRoutes
            ++ diagnosticMainRoutes
            ++ (lib.filter (route: route != null) (
              map mkRoute (policyRoutingByInterface.mainRoutes.${ifName} or [ ])
            ))

            ++ (map (
              route:
              route
              // lib.optionalAttrs (
                builtins.isInt (route.table or null) && !(builtins.isInt (route.Table or null))
              ) { Table = route.table; }
            ) installedDerivedRoutes)
            ++ (canonicalPolicyRoutesByInterface.${ifName} or [ ]);

          _placementAgrees = placementAgreement.assertAgrees {
            inherit ifName;
            canonicalRoutes = canonicalPolicyRoutesByInterface.${ifName} or [ ];
            derivedRoutes = installedDerivedRoutes;
          };
        in
        if
          builtins.elem ifName skipInterfaceNames
          || builtins.elem interfaceName networkManagerInterfaces
          || isProviderCreatedInterface iface
        then
          null
        else
          {
            name = "10-${interfaceName}";
            value = {
              matchConfig.Name = interfaceName;
              networkConfig = {
                ConfigureWithoutCarrier = true;
              }
              // mkDynamicWanNetworkConfig iface;
              dhcpV4Config = mkDynamicWanDhcpV4Config iface (
                policyRuleDhcpTableForInterface ifName interfaceName
              );
              ipv6AcceptRAConfig = mkDynamicWanIpv6AcceptRAConfig iface (
                policyRuleDhcpTableForInterface ifName interfaceName
              );
              linkConfig = lib.optionalAttrs (builtins.isInt (iface.mtu or null)) {
                MTUBytes = iface.mtu;
              };
              addresses = map (
                addr:
                {
                  Address = addr;
                }
                // lib.optionalAttrs (isPointToPointIf iface) {
                  DuplicateAddressDetection = "none";
                }
              ) (if isPppoeSessionInterface iface then [ ] else (iface.addresses or [ ]));
              routes = map stripRouteMetadata (
                builtins.seq _placementAgrees (
                  lib.filter (
                    route:
                    let
                      dstHere = route.Destination or route.dst or null;
                      ownAddress =
                        iface.addr4 or iface.addr6 or (
                          let
                            a = iface.addresses or [ ];
                          in
                          if a == [ ] then null else (builtins.head a).Address or null
                        );
                      ownNetwork =
                        if !(builtins.isString ownAddress) || !(lib.hasInfix "/" ownAddress) then
                          null
                        else
                          let
                            parts = lib.splitString "/" ownAddress;
                            octets = lib.splitString "." (builtins.head parts);
                          in
                          if builtins.elemAt parts 1 == "31" && builtins.length octets == 4 then
                            let
                              last = builtins.fromJSON (builtins.elemAt octets 3);
                            in
                            "${builtins.elemAt octets 0}.${builtins.elemAt octets 1}."
                            + "${builtins.elemAt octets 2}.${toString (last - builtins.bitAnd last 1)}/31"
                          else
                            null;
                      isForeignFabric31 =
                        value:
                        builtins.isString value && lib.hasSuffix "/31" value && ownNetwork != null && value != ownNetwork;

                      cls = if builtins.isAttrs (iface.interfaceClass or null) then iface.interfaceClass else { };
                      isPolicyPoint =
                        (cls.coreTransit or false) || (cls.coreFacing or false) || (iface.owningRole or null) == "policy";
                    in
                    (keepStaticRoutesInMain || !(isMainTableDefaultRoute route))
                    && !(dropGatewaylessDefault route)
                    && (isPolicyPoint || !(isForeignFabric31 dstHere))
                  ) renderedRoutes
                )
              );
              routingPolicyRules =
                (policyRoutingByInterface.rules.${ifName} or [ ])
                ++ lib.optionals (canonicalTenantLaneTable != null) (
                  let
                    table4 = canonicalTenantLaneFamilyTable."4" or null;
                    table6 = canonicalTenantLaneFamilyTable."6" or null;
                  in
                  if table4 != null && table6 != null && table4 == table6 then
                    # Symmetric lane: one rule for both families, as before.
                    [
                      {
                        Family = "both";
                        IncomingInterface = interfaceName;

                        Priority = canonicalTenantLaneTable + 20000;
                        Table = canonicalTenantLaneTable;
                      }
                    ]
                  else
                    lib.optional (table4 != null) (laneFamilyRule "ipv4" table4)
                    ++ lib.optional (table6 != null) (laneFamilyRule "ipv6" table6)
                )
                ++
                  # A LANE IS SCOPED BY WHERE THE TRAFFIC GOES, NOT BY ITS SOURCE.
                  #
                  # These rules took each route's Destination and published it as
                  # `From = <destination>`, so traffic *sourced* from a routed
                  # destination was sent into the lane's table. On the cobalt HAT that
                  # turned the internal-reachability route to the core resolver into
                  # `from 10.1.1.8 lookup 1001`, and the resolver's own replies
                  # (src 10.1.1.8) were then routed by the exit table whose default
                  # points back at the core:
                  #
                  #   measured 2026-12-03, upstream-selector:
                  #     iif p2p-cor-ups-sel oif p2p-cor-ups-sel = 1 packet (loop back)
                  #     iif p2p-cor-ups-sel oif ppusaacug       = 0
                  #     /etc/systemd/network/10-p2p-cor-ups-sel.network: From=10.1.1.8/32
                  #   -> policy/access `dig @10.1.1.8` timed out while the core answered
                  #      and the query traversed the fabric correctly.
                  #
                  # `To` is the destination-scoped form the neighboring rule set
                  # already uses (`policy-routing/rules.nix` destinationScopeRule).
                  map
                    (destination: {
                      Family = if lib.hasInfix ":" destination then "ipv6" else "ipv4";
                      To = destination;
                      Priority = canonicalTenantLaneTable + 20000;
                      Table = canonicalTenantLaneTable;
                    })
                    (
                      lib.optionals (canonicalTenantLaneTable != null) (
                        lib.unique (
                          map (route: route.Destination or "") (canonicalPolicyRoutesByInterface.${ifName} or [ ])
                        )
                      )
                    )
                ++ lib.optional (localOriginEgressRuleFor ifName interfaceName iface != null) (
                  localOriginEgressRuleFor ifName interfaceName iface
                );
            };
          }
      ) interfaceNames
    )
  );

  dynamicDelegatedRoutes = import ./interface-units/dynamic-delegated-routes.nix {
    inherit
      lib
      interfaces
      interfaceNames
      renderedInterfaceNames
      policyRoutingByInterface
      ;
    inherit delegatedPrefixSourceForRoute isExternalValidationDelegatedPrefixRoute;
  };

  staticProviderRoutes = lib.concatLists (
    map (
      ifName:
      let
        iface = interfaces.${ifName};
        interfaceName = renderedInterfaceNames.${ifName};
        isProviderCreated = (iface.sourceKind or null) == "overlay";
      in
      if !isProviderCreated then
        [ ]
      else
        lib.imap0 (
          index: route:
          if
            !builtins.isAttrs route
            || !(builtins.isString (route.Destination or null))

            || (
              !(route ? Gateway)
              && builtins.elem (route.Destination or null) [
                "0.0.0.0/0"
                "::/0"
              ]
            )
          then
            null
          else
            {
              name = "provider-route-${interfaceName}-${builtins.toString index}";
              inherit interfaceName;
              destination = route.Destination;
              gateway = route.Gateway or null;
              scope = route.Scope or null;
              table = route.Table or null;
              metric = route.Metric or null;
            }
        ) (policyRoutingByInterface.routes.${ifName} or [ ])
    ) interfaceNames
  );

  staticProviderPolicyRules = lib.concatLists (
    map (
      ifName:
      let
        iface = interfaces.${ifName};
        interfaceName = renderedInterfaceNames.${ifName};
        isProviderCreated = (iface.sourceKind or null) == "overlay";
      in
      if !isProviderCreated then
        [ ]
      else
        lib.imap0 (
          index: rule:
          if !builtins.isAttrs rule then
            null
          else
            rule
            // {
              name = "provider-policy-rule-${interfaceName}-${builtins.toString index}";
              outputInterfaceName = interfaceName;
            }
        ) (policyRoutingByInterface.rules.${ifName} or [ ])
    ) interfaceNames
  );

  canonicalRouteKeysForTarget = builtins.listToAttrs (
    builtins.concatMap (
      otherIfName:
      map (r: {
        name =
          "${r.Destination or ""}" + "|${toString (r.Gateway or null)}" + "|${toString (r.Metric or null)}";
        value = otherIfName;
      }) (canonicalPolicyRoutesByInterface.${otherIfName} or [ ])
    ) (builtins.attrNames canonicalPolicyRoutesByInterface)
  );

  dropDerivedCopies =
    ifName: routes:
    let
      canonicalFor = canonicalRouteKeysForTarget;

      keyOf =
        r:
        "${r.Destination or r.dst or ""}"
        + "|${toString (r.Gateway or r.gateway or null)}"
        + "|${toString (r.Metric or r.metric or null)}";

      isModelledDestination = r: builtins.elem (r.Destination or r.dst or null) modelledTenantPrefixes;
    in
    builtins.filter (r: isModelledDestination r || !(canonicalFor ? ${keyOf r})) routes;

  leaseDefaultTables = builtins.listToAttrs (
    builtins.concatMap (
      ifName:
      let
        iface = interfaces.${ifName};
        interfaceName = renderedInterfaceNames.${ifName};
        dynamicAddressing =
          (iface.ipv4.method or null) == "dhcp"
          || builtins.elem (iface.ipv6.method or null) [
            "dhcpv6"
            "slaac"
          ]
          || isPppoeSessionInterface iface;
        tables = lib.unique (
          map (route: route.Table) (
            lib.filter (
              route:
              builtins.isAttrs route
              && builtins.isInt (route.Table or null)
              && route.Table != 254
              && !(route ? Gateway)
              && builtins.elem (route.Destination or null) [
                "0.0.0.0/0"
                "::/0"
              ]
            ) (canonicalPolicyRoutesByInterface.${ifName} or [ ])
          )
        );
      in
      if !dynamicAddressing || tables == [ ] then
        [ ]
      else

        [
          {
            name = interfaceName;
            value = tables;
          }
          {
            name = ifName;
            value = tables;
          }
        ]
    ) interfaceNames
  );

  dynamicLinkTableRoutes = lib.concatLists (
    map (
      ifName:
      let
        iface = interfaces.${ifName};
        interfaceName = renderedInterfaceNames.${ifName};
        dynamicAddressing =
          (iface.ipv4.method or null) == "dhcp"
          || builtins.elem (iface.ipv6.method or null) [
            "dhcpv6"
            "slaac"
          ]
          || isPppoeSessionInterface iface;
        routes = lib.filter (
          route:
          builtins.isAttrs route
          && builtins.isString (route.Destination or null)
          && builtins.isInt (route.Table or null)
          && route.Table != 254
          && !(route ? Gateway)

          && !builtins.elem route.Destination [
            "0.0.0.0/0"
            "::/0"
          ]
        ) (canonicalPolicyRoutesByInterface.${ifName} or [ ]);
      in
      if !dynamicAddressing then
        [ ]
      else
        lib.imap0 (index: route: {
          name = "dynamic-link-route-${interfaceName}-${builtins.toString index}";
          inherit interfaceName;
          destination = route.Destination;
          gateway = route.Gateway or null;
          scope = route.Scope or null;
          table = route.Table or null;
          metric = route.Metric or null;
        }) routes
    ) interfaceNames
  );

in
{
  inherit interfaceUnits;

  ipv6AcceptRAInterfaces = map interfaceNameFor (
    lib.filter (
      iface:
      let
        interfaceName = interfaceNameFor iface;
      in
      needsIpv6AcceptRA iface && !(builtins.elem interfaceName networkManagerInterfaces)
    ) (builtins.attrValues interfaces)
  );

  inherit dynamicDelegatedRoutes leaseDefaultTables;
  staticProviderRoutes = lib.filter (route: route != null) (
    staticProviderRoutes ++ dynamicLinkTableRoutes
  );
  staticProviderPolicyRules = lib.filter (rule: rule != null) staticProviderPolicyRules;
}
