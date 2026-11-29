{
  lib,
  containerModel,
  canonicalPolicyRoutesByInterface ? { },
  canonicalTenantLaneTableByInterface ? { },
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
  common,
  skipInterfaceNames ? [ ],
}:

let
  inherit (common) interfaceNameFor;
  peers = import ./policy-routing/peers.nix {
    inherit lib common;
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

          tableOwners = lib.filter (n: builtins.isInt n) (
            map (
              n:
              let
                allocation = interfaces.${n}.policyRoutingAllocation or null;
              in
              if builtins.isAttrs allocation then allocation.tableId or null else null
            ) (builtins.attrNames interfaces)
          );

          ownAllocationTable =
            let
              own = interfaces.${ifName}.policyRoutingAllocation or null;
            in
            if builtins.isAttrs own then own.tableId or null else null;
          relocatedInRoutes =
            lib.filter
              (
                route:
                let
                  table =
                    if builtins.isInt (route.Table or null) then
                      route.Table
                    else if builtins.isInt (route.table or null) then
                      route.table
                    else
                      null;
                in
                table != null && table == ownAllocationTable
              )
              (
                lib.concatLists (
                  map (n: policyRoutingByInterface.routes.${n} or [ ]) (builtins.attrNames interfaces)
                )
              );
          dropForeignTableRoute =
            route:
            let
              table =
                if builtins.isInt (route.Table or null) then
                  route.Table
                else if builtins.isInt (route.table or null) then
                  route.table
                else
                  null;
              own = interfaces.${ifName}.policyRoutingAllocation or null;
              ownTable = if builtins.isAttrs own then own.tableId or null else null;
            in
            table != null && builtins.elem table tableOwners && ownTable != table;

          installedDerivedRoutes = builtins.filter (
            route:
            !(dropForeignTableRoute route)
            && (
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
            ++ relocatedInRoutes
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
                ++ lib.optional (canonicalTenantLaneTable != null) {
                  Family = "both";
                  IncomingInterface = interfaceName;

                  Priority = canonicalTenantLaneTable + 20000;
                  Table = canonicalTenantLaneTable;
                }
                ++
                  map
                    (destination: {
                      Family = if lib.hasInfix ":" destination then "ipv6" else "ipv4";
                      From = destination;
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
          if !builtins.isAttrs route || !(builtins.isString (route.Destination or null)) then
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

  inherit dynamicDelegatedRoutes;
  staticProviderRoutes = lib.filter (route: route != null) (
    staticProviderRoutes ++ dynamicLinkTableRoutes
  );
  staticProviderPolicyRules = lib.filter (rule: rule != null) staticProviderPolicyRules;
}
