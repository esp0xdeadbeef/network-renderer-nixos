{
  lib,
  containerModel,

  canonicalRoutes ? [ ],
  canonicalForwarding ? { },
  canonicalPolicyRules ? [ ],

  canonicalSites ? { },
  uplinks,
  wanUplinkName,
  forwardingIntent ? null,
  firewallRuleset ? null,
}:

let
  util = import ./container-networks/util.nix { inherit lib; };
  providerOverlayRuntimeInterfaces = import ./provider-overlay-runtime-interfaces.nix {
    inherit lib;
  };

  attrsOrEmpty = value: if builtins.isAttrs value then value else { };
  listOrEmpty = value: if builtins.isList value then value else [ ];

  firewallTableName =
    let
      ruleset = if builtins.isString firewallRuleset then firewallRuleset else "";

      afterTable = builtins.elemAt (lib.splitString "table inet " ruleset) 1;

      name = builtins.elemAt (lib.splitString " " afterTable) 0;
    in
    if name == "" then "router" else name;

  baseInterfaces = containerModel.interfaces or { };
  pppoeService = attrsOrEmpty ((attrsOrEmpty (containerModel.services or null)).pppoe or null);
  pppoeOwnedInterfaceNames = lib.unique (
    lib.filter (name: builtins.isString name && name != "") [
      ((attrsOrEmpty (pppoeService.client or null)).interface or null)
      ((attrsOrEmpty (pppoeService.server or null)).interface or null)
    ]
  );
  pppoeMarkedInterfaces = lib.mapAttrs (
    name: iface:
    if builtins.elem name pppoeOwnedInterfaceNames then iface // { _s88PppoeOwned = true; } else iface
  ) baseInterfaces;
  runtimeInterfaces = attrsOrEmpty (
    (attrsOrEmpty (
      (attrsOrEmpty (containerModel.runtimeTarget or null)).effectiveRuntimeRealization or null
    )).interfaces or null
  );

  addressListForInterface =
    iface:
    lib.unique (
      listOrEmpty (iface.addresses or null)
      ++ lib.optional (builtins.isString (iface.addr4 or null) && iface.addr4 != "") iface.addr4
      ++ lib.optional (builtins.isString (iface.addr6 or null) && iface.addr6 != "") iface.addr6
    );

  routeListForInterface =
    iface:
    let
      routes = iface.routes or [ ];
    in
    if builtins.isList routes then
      routes
    else if builtins.isAttrs routes then
      listOrEmpty (routes.ipv4 or null) ++ listOrEmpty (routes.ipv6 or null)
    else
      [ ];

  providerOverlayRoutes = import ./container-networks/provider-overlay-routes.nix;

  providerInterfaces = providerOverlayRuntimeInterfaces.materializeMissingProviderOverlayInterfaces {
    inherit runtimeInterfaces;
    renderedInterfaces = baseInterfaces;
    decorate =
      { iface, ... }:
      {
        addresses = addressListForInterface iface;
        routes = providerOverlayRoutes.normalize (routeListForInterface iface);
        materialization = (attrsOrEmpty (iface.materialization or null)) // {
          nixos = (attrsOrEmpty ((attrsOrEmpty (iface.materialization or null)).nixos or null)) // {
            ownsInterface = false;
          };
        };
      };
  };

  interfaces = pppoeMarkedInterfaces // providerInterfaces;
  interfaceView = import ./container-networks/interface-view.nix {
    inherit lib interfaces util;
  };
  renderedInterfaceNames = interfaceView.renderedInterfaceNames;

  runtimeInterfaceToContainerName = lib.listToAttrs (
    lib.filter
      (entry: entry.name != null && entry.name != "" && entry.value != null && entry.value != "")
      (
        map (
          name:
          let
            iface = interfaces.${name} or { };
          in
          {
            name = iface.renderedIfName or null;
            value = iface.containerInterfaceName or (iface.interfaceName or null);
          }
        ) (builtins.attrNames interfaces)
      )
  );

  networkManagerInterfaces =
    if
      containerModel ? networkManagerWanInterfaces
      && builtins.isList containerModel.networkManagerWanInterfaces
    then
      lib.filter builtins.isString containerModel.networkManagerWanInterfaces
    else
      [ ];

  routeRender = import ./container-networks/routes.nix {
    inherit lib containerModel util;
  };

  dynamicWan = import ./container-networks/dynamic-wan.nix {
    inherit
      lib
      uplinks
      wanUplinkName
      util
      ;
  };

  hostBridgeWan = import ./container-networks/host-bridge-wan.nix {
    inherit
      lib
      containerModel
      uplinks
      wanUplinkName
      ;
  };

  advertisements = import ./container-networks/advertisements.nix {
    inherit lib containerModel;
    inherit (interfaceView) interfaceKeyForRenderedName;
  };

  classes = import ./container-networks/classes.nix {
    inherit lib util containerModel;
    inherit interfaces;
    inherit (interfaceView) interfaceNames renderedInterfaceNames;
  };

  canonicalRoutingAuthoritative =
    let
      mine =
        if selfRuntimeTarget == null then
          [ ]
        else
          builtins.filter (r: (r.target or null) == selfRuntimeTarget) canonicalRoutes;
    in
    mine != [ ];

  policyRouting = import ./container-networks/policy-routing.nix {
    inherit canonicalRoutingAuthoritative;
    inherit
      lib
      util
      forwardingIntent
      firewallRuleset
      ;
    # THE POLICY PLAN IS THE MODEL'S, SO THE RENDERER ONLY SELECTS THE TARGET'S
    # SLICE OF IT -- a filter over a published collection, the same operation
    # `canonicalRoutes` gets three lines below. It is deliberately NOT a
    # reconstruction: an absent slice stays absent, and the module fails closed
    # (FS-310) when the target carries policy scope.
    containerModel = containerModel // {
      canonicalPolicyRules =
        if canonicalPolicyRules == [ ] then
          null
        else
          builtins.filter (
            rule: selfRuntimeTarget != null && (rule.target or null) == selfRuntimeTarget
          ) canonicalPolicyRules;
    };
    inherit (interfaceView)
      interfaces
      interfaceNames
      renderedInterfaceNames
      interfaceKeyForRenderedName
      policyTableForRenderedName
      sourceKindForRenderedName
      upstreamLanesMatch
      ;
    inherit (classes)
      isSelector
      isUpstreamSelector
      isPolicy
      isDownstreamSelectorAccessInterface
      isDownstreamSelectorPolicyInterface
      isUpstreamSelectorCoreInterface
      isUpstreamSelectorPolicyInterface
      isPolicyDownstreamInterface
      isPolicyUpstreamInterface
      isOverlayInterface
      isCoreTransitInterface
      isAccessHostInterface
      ;
    inherit (routeRender) mkRoute;
    inherit (routeRender) isExternalValidationDelegatedPrefixRoute;
    inherit runtimeInterfaceToContainerName;
  };

  # THE RENDERER DOES NOT RE-VALIDATE THE MODEL'S SEMANTICS.
  #
  # `fs370-validation.nix` re-derived lanes, prefixes and expected rules from the
  # container model and threw when the rendered units disagreed. That is a second
  # authority inside the renderer: it decided what the model meant, and to do it
  # it looked facts up by name (`interfaceKeysFor` matched a unit called `10-ens5`
  # to the interface `ens5`; `prefixFamily` read a colon out of the address text).
  # AGENTS.md: a renderer maps named facts and never decides them; a fact that is
  # missing is fixed upstream.
  #
  # The predicates are kept, unchanged, as a test of the rendered output
  # (`tests/ControlModule/render/container-networks/policy-routing/fs370-validation.nix`).
  # Production renders the bundle.

  loopback = import ./container-networks/loopback.nix {
    inherit lib containerModel;
  };

  pppoeVlanBridge = import ./container-networks/pppoe-vlan-bridge.nix {
    inherit
      lib
      interfaces
      uplinks
      wanUplinkName
      ;
    inherit (interfaceView) interfaceNames renderedInterfaceNames;
  };

  interfaceUnits = import ./container-networks/interface-units.nix {
    inherit
      lib
      containerModel
      interfaces
      networkManagerInterfaces
      util
      ;
    inherit (interfaceView) interfaceNames renderedInterfaceNames;
    inherit canonicalPolicyRoutesByInterface modelledTenantPrefixes;
    inherit (canonicalRouteProjection) laneRuleDestinationsByInterface;
    inherit canonicalTenantLaneTableByInterface;
    canonicalTenantLaneFamilyTableByInterface = canonicalRouteProjection.laneFamilyTableByInterface;
    inherit relationEgressInterfaces;
    skipInterfaceNames = builtins.attrNames (pppoeVlanBridge.bridgeInterfaces or { });
    inherit (routeRender)
      mkRoute
      isExternalValidationDelegatedPrefixRoute
      delegatedPrefixSourceForRoute
      ;
    inherit (dynamicWan)
      isDynamicallyAddressed
      mkDynamicWanNetworkConfig
      mkDynamicWanDhcpV4Config
      mkDynamicWanIpv6AcceptRAConfig
      needsIpv6AcceptRA
      ;
    inherit (advertisements) advertisedOnlinkRoutesByInterface;
    inherit (policyRouting) policyRoutingByInterface modeledScopedDestinationsByLane;
    inherit (classes) keepInterfaceRoutesInMain isUpstreamSelectorCoreInterface isAccessGateway;
  };

  publishedExplicitForwardPairs =
    intent:
    if intent == null then
      [ ]
    else if !(builtins.isAttrs intent) then
      throw "FS-310: forwardingIntent is not an attribute set where normalizedExplicitForwardPairs was expected"
    else if builtins.isList (intent.normalizedExplicitForwardPairs or null) then
      intent.normalizedExplicitForwardPairs
    else
      throw "FS-310: forwarding-intent layer published a forwardingIntent without normalizedExplicitForwardPairs, which it always emits; refusing to read that as 'no explicit forwarding pairs'";

  dynamicSourceForwardRules =
    let
      pairs = publishedExplicitForwardPairs forwardingIntent;
      fromSourceFiles = lib.concatMap (
        pair:
        if !(builtins.isAttrs pair) || !(builtins.isList (pair.sourceFiles or null)) then
          [ ]
        else
          lib.concatMap (
            sourceFile:
            lib.concatMap (
              inIf:
              map (outIf: {
                inherit sourceFile inIf outIf;
                action =
                  pair.action
                    or (throw "FS-310: pair.action required by CPM provider contract, cannot default to 'accept'");
                family =
                  pair.family
                    or (throw "FS-310: pair.family required by CPM provider contract, cannot default to 6");
                comment = pair.comment or "runtime-routed-prefix-public-egress";
              }) (pair."out" or [ ])
            ) (pair."in" or [ ])
          ) pair.sourceFiles
      ) pairs;
      fromSourceRuntimePrefixes = lib.concatMap (
        pair:
        if !(builtins.isAttrs pair) || !(builtins.isList (pair.sourceRuntimePrefixes or null)) then
          [ ]
        else
          lib.concatMap (
            runtimePrefix:
            lib.concatMap (
              inIf:
              map (outIf: {
                sourceFile = runtimePrefix.sourceFile or null;
                inherit inIf outIf;
                action =
                  pair.action
                    or (throw "FS-310: pair.action required by CPM provider contract, cannot default to 'accept'");
                family = runtimePrefix.family or 6;
                comment = pair.comment or "runtime-routed-prefix-public-egress";
                deriveTenantPrefix = true;
                delegatedPrefixLength = runtimePrefix.delegatedPrefixLength or null;
                perTenantPrefixLength = runtimePrefix.perTenantPrefixLength or null;
                slot = runtimePrefix.slot or null;
              }) (pair."out" or [ ])
            ) (pair."in" or [ ])
          ) pair.sourceRuntimePrefixes
      ) pairs;
    in
    fromSourceFiles ++ fromSourceRuntimePrefixes;

  dynamicDestinationForwardRules = import ./container-networks/runtime-destination-forwarding.nix {
    inherit lib;
    pairs = publishedExplicitForwardPairs forwardingIntent;
  };

  selfRuntimeTarget =
    let
      rt = containerModel.runtimeTarget or null;
    in
    if builtins.isAttrs rt && builtins.isString (rt.target or null) then rt.target else null;

  canonicalRouteProjection =
    let
      mine =
        if selfRuntimeTarget == null then
          [ ]
        else
          builtins.filter (r: (r.target or null) == selfRuntimeTarget) canonicalRoutes;

      modelledNameFor =
        r:
        let
          rendered = r.runtimeIfName or null;
          renderedHits =
            if builtins.isString rendered && rendered != "" then
              builtins.filter (n: (renderedInterfaceNames.${n} or null) == rendered) interfaceView.interfaceNames
            else
              [ ];
          own = r.interface or null;
        in
        if renderedHits != [ ] then
          builtins.head renderedHits
        else if builtins.isString own && own != "" then
          own
        else
          null;
      factsOf = r: if builtins.isAttrs (r.facts or null) then r.facts else { };
      toRoute =
        r:
        let

          gateway =
            if builtins.isString (r.gateway or null) && r.gateway != "" then
              r.gateway
            else if builtins.isString (r.via4 or null) && r.via4 != "" then
              r.via4
            else if builtins.isString (r.via6 or null) && r.via6 != "" then
              r.via6
            else
              null;
          routeFacts = factsOf r;
          routeLiveness = routeFacts.liveness or null;
          routeMultipath = routeFacts.multipath or null;
          frrManaged =
            (builtins.isAttrs routeLiveness && (routeLiveness.required or false) == true)
            || (builtins.isAttrs routeMultipath && builtins.isString (routeMultipath.authority or null));
        in
        {
          Destination = r.dst;
          Table = r.tableId;
        }
        // lib.optionalAttrs (gateway != null) {
          Gateway = gateway;
        }
        # ON-LINK AND SCOPE ARE MODEL FACTS OR THEY ARE ABSENT.
        #
        # `GatewayOnLink` was inferred from "has a preferred source", and
        # `Scope = "link"` was invented for every gateway-less IPv4 route (the
        # family itself read out of the address text with `hasInfix ":"`). Both are
        # properties of the modelled route, not of a string that looks like one:
        # the renderer emits them only when the model states them (`onLink`,
        # `facts.scope`) and omits the directive otherwise. Omitting means "this
        # bundle does not say", which is honest; inventing is not.
        // lib.optionalAttrs (builtins.isBool (r.onLink or (factsOf r).onLink or null)) {
          GatewayOnLink = if builtins.isBool (r.onLink or null) then r.onLink else (factsOf r).onLink;
        }
        // lib.optionalAttrs (builtins.isInt (r.metric or null)) { Metric = r.metric; }
        // lib.optionalAttrs (builtins.isString (r.preferredSource or null) && r.preferredSource != "") {
          PreferredSource = r.preferredSource;
        }
        // lib.optionalAttrs (builtins.isString ((factsOf r).scope or null) && (factsOf r).scope != "") {
          Scope = (factsOf r).scope;
        }
        // lib.optionalAttrs frrManaged {
          _s88FrrManaged = true;
        };
      keyed = builtins.concatMap (
        r:
        let
          renderedName = modelledNameFor r;
        in
        if renderedName == null then
          [ ]
        else
          [
            {
              _ifName = renderedName;
              route = toRoute r;
            }
          ]
      ) (builtins.filter (r: builtins.isInt (r.tableId or null)) mine);

      advertisedDefaults = builtins.filter (
        r:
        (r.dst or null) == "0.0.0.0/0"
        && ((r.facts or { }).advertisedToClients or false)
        && builtins.isInt (r.tableId or null)
      ) mine;

      tenantIfNames = builtins.filter (n: builtins.isString n && n != "") (
        lib.unique (map modelledNameFor (builtins.filter (r: (r.sourceKind or null) == "tenant") mine))
      );

      laneDefaults = builtins.filter (
        r:
        (r.dst or null) == "0.0.0.0/0"
        && builtins.isInt (r.tableId or null)
        && builtins.isString ((r.facts or { }).lane.access or null)
      ) mine;

      laneOwnedDefaults = builtins.filter (
        r: ((r.facts or { }).lane.kind or null) == "access-uplink"
      ) laneDefaults;

      laneTableFor =
        lane:
        let
          candidatesFor =
            pool:
            builtins.filter (
              x:
              ((x.facts or { }).lane.access or null) == (lane.access or null)
              && (
                !(builtins.isString (lane.uplink or null)) || ((x.facts or { }).lane.uplink or null) == lane.uplink
              )
            ) pool;
          owned = candidatesFor laneOwnedDefaults;
          any_ = candidatesFor laneDefaults;
          ownedTables = lib.unique (map (x: x.tableId) owned);
        in
        if builtins.length ownedTables == 1 then
          builtins.head ownedTables
        else if any_ == [ ] then
          null
        else
          (builtins.head any_).tableId;

      targetLabel = if selfRuntimeTarget == null then "unknown" else selfRuntimeTarget;
      laneLaneTableProjection =
        let
          entries = map (
            ifName:
            let
              laneRef = (interfaces.${ifName}.backingRef or { }).lane or { };
              laneAccess = laneRef.access or null;
              laneTableId = laneRef.tableId or null;

              laneKeysOfRecord =
                lane:
                lib.unique (
                  builtins.filter (value: builtins.isString value && value != "") [
                    (lane.access or null)
                    (lane.scope or null)
                  ]
                );
              laneKeys = laneKeysOfRecord laneRef;
              localLaneDefaults = builtins.filter (
                x:
                let
                  routeKeys = laneKeysOfRecord ((x.facts or { }).lane or { });
                in
                builtins.any (key: builtins.elem key routeKeys) laneKeys
              ) laneDefaults;
              modeledTablesForLane = lib.unique (map (x: x.tableId) localLaneDefaults);

              laneDefaultEvidence =
                "mine=${toString (builtins.length mine)} defaults=${toString (builtins.length laneDefaults)}"
                + " local=${toString (builtins.length localLaneDefaults)}"
                + " families=${
                   builtins.concatStringsSep "," (lib.unique (map (x: toString (x.family or "?")) localLaneDefaults))
                 }";
            in
            {
              name = ifName;
              familyValue =
                let
                  fam = laneRef.policyRoutingFamilyTable or { };
                in
                if builtins.isAttrs fam then fam else { };
              value =
                if !(builtins.isString laneAccess) || laneAccess == "" then
                  null
                else if

                  (laneRef.policyRouting or null) == "none"
                then
                  null
                else if !(builtins.isInt laneTableId) then
                  throw "FS-310: lane '${laneAccess}' on interface '${ifName}' (target '${targetLabel}') carries no lane.tableId; the canonical bundle must publish the lane's policy table and the renderer must not elect one from route facts"
                else if modeledTablesForLane == [ ] then
                  throw "FS-310: lane '${laneAccess}' on interface '${ifName}' (target '${targetLabel}') publishes tableId ${toString laneTableId}, but no modeled canonical route installs a default in a lane on '${laneAccess}'; the lane's table and the lane's routes must come from the same canonical facts"
                else if lib.elem laneTableId modeledTablesForLane then
                  laneTableId
                else
                  throw "FS-310: lane '${laneAccess}' on interface '${ifName}' (target '${targetLabel}') publishes tableId ${toString laneTableId}, but the modeled canonical routes for that lane install tables ${builtins.concatStringsSep "," (map toString modeledTablesForLane)} (${laneDefaultEvidence}); the renderer will not reconcile the two by choosing one";
            }
          ) (builtins.attrNames interfaces);
        in
        {
          byInterface = builtins.listToAttrs (builtins.filter (e: e.value != null) entries);

          familyByInterface = builtins.listToAttrs (
            map (e: {
              inherit (e) name;
              value = e.familyValue;
            }) (builtins.filter (e: e.value != null && e.familyValue != { }) entries)
          );
        };
    in
    {
      # Routes marked FRR-managed (BFD-gated or ECMP authority) are installed by
      # FRR staticd, not systemd-networkd. Keeping them out of networkd units
      # avoids the un-gated duplicate default and the duplicate ECMP owner.
      byInterface = lib.mapAttrs (_: es:
        builtins.map (e: e.route)
          (builtins.filter (e: (e.route._s88FrrManaged or false) != true) es)
      ) (lib.groupBy (e: e._ifName) keyed);

      # ONLY REAL LANE DESTINATIONS BECOME LANE RULES.
      #
      # `interface-units.nix` turns the destinations of the routes on an interface
      # into scoped policy rules. An internal-reachability route is not a lane
      # destination: it is how a hop reaches a modelled host, and the resolver's
      # owner prefix is exactly that. Publishing it as a rule sent the core
      # resolver's replies (src 10.1.1.8) into the lane's exit table, whose default
      # points back at the core:
      #
      #   measured 2026-12-03 on the cobalt HAT, upstream-selector:
      #     iif p2p-cor-ups-sel oif p2p-cor-ups-sel = 1 packet (reply looped back)
      #     iif p2p-cor-ups-sel oif ppusaacug       = 0
      #     /etc/systemd/network/10-p2p-cor-ups-sel.network:7944 From=10.1.1.8/32
      #   and `dig @10.1.1.8` from the policy timed out while the core answered.
      laneRuleDestinationsByInterface =
        let
          entries = builtins.concatMap
            (r:
              let renderedName = modelledNameFor r; in
              if renderedName == null
              || !(builtins.isInt (r.tableId or null))
              # ANY *-REACHABILITY ROUTE IS TRANSPORT, NOT A LANE DESTINATION.
              #
              # Filtering only `internal-reachability` left `10.1.1.8/32` with kind
              # `service-endpoint-reachability` in the rule set, which is what still
              # produced `From=10.1.1.8/32 Priority=21001 Table=1001` in
              # `/etc/systemd/network/10-pcvgcus.network` on the upstream-selector and
              # looped the core resolver's replies back to the core.
              || lib.hasSuffix "-reachability" (r.kind or "")
              then [ ]
              else [ { ifName = renderedName; dst = r.dst or null; } ])
            mine;
        in
        lib.mapAttrs (_: es: lib.unique (builtins.filter builtins.isString (map (e: e.dst) es)))
          (lib.groupBy (e: e.ifName) entries);

      tenantLaneTableByInterface =
        if advertisedDefaults == [ ] || tenantIfNames == [ ] then
          { }
        else
          lib.genAttrs tenantIfNames (_: (builtins.head advertisedDefaults).tableId);

      relationIngressTableByInterface =
        let
          rels = builtins.filter (r: (r.target or null) == selfRuntimeTarget) (
            canonicalForwarding.relations or [ ]
          );

          nameToIfName = builtins.listToAttrs (
            builtins.concatMap (
              ifName:
              let
                rendered = renderedInterfaceNames.${ifName} or null;
              in
              [
                {
                  name = ifName;
                  value = ifName;
                }
              ]
              ++ lib.optional (builtins.isString rendered && rendered != "") {
                name = rendered;
                value = ifName;
              }
            ) (builtins.attrNames interfaces)
          );

          tableForEgressRuntime =
            runtimeInterface:
            let
              egressIfName =
                if builtins.isString runtimeInterface && runtimeInterface != "" then
                  nameToIfName.${runtimeInterface} or null
                else
                  null;
              hits = builtins.filter (
                x:
                (egressIfName == null || modelledNameFor x == egressIfName)
                && (x.dst or null) == "0.0.0.0/0"
                && builtins.isInt (x.tableId or null)
              ) mine;
            in
            if hits == [ ] || egressIfName == null then null else (builtins.head hits).tableId;

          entries = builtins.filter (e: builtins.isString e.name && e.name != "" && e.value != null) (
            map (rel: {
              name =
                if builtins.isString (rel.fromInterface or null) && (rel.fromInterface or null) != "" then
                  nameToIfName.${rel.fromInterface} or null
                else
                  null;
              value = tableForEgressRuntime (rel.egressRuntimeInterface or null);
            }) rels
          );
        in
        builtins.listToAttrs entries;

      singleExitTableByInterface =
        let
          allDefaults = builtins.filter (
            r: (r.dst or null) == "0.0.0.0/0" && builtins.isInt (r.tableId or null)
          ) mine;
        in
        if builtins.length allDefaults != 1 then
          { }
        else
          let
            only = builtins.head allDefaults;
            egressIfName = modelledNameFor only;
          in
          lib.genAttrs (builtins.filter (n: n != egressIfName) (builtins.attrNames interfaces)) (
            _: only.tableId
          );

      laneLaneTableByInterface = laneLaneTableProjection.byInterface;
      laneFamilyTableByInterface = laneLaneTableProjection.familyByInterface;
    };

  canonicalPolicyRoutesByInterface = canonicalRouteProjection.byInterface;
  inherit (canonicalRouteProjection) tenantLaneTableByInterface;

  canonicalTenantLaneTableByInterface =
    canonicalRouteProjection.singleExitTableByInterface
    // canonicalRouteProjection.relationIngressTableByInterface
    // canonicalRouteProjection.laneLaneTableByInterface
    // canonicalRouteProjection.tenantLaneTableByInterface;

  relationEgressInterfaces =
    let
      logicalName = containerModel.unitName or containerModel.containerName or null;
      relations = canonicalForwarding.relations or [ ];

      selfTarget =
        let
          rt = containerModel.runtimeTarget or null;
        in
        if builtins.isAttrs rt && builtins.isString (rt.target or null) then rt.target else null;
      mine =
        if selfTarget == null then [ ] else builtins.filter (r: (r.target or null) == selfTarget) relations;
    in
    builtins.filter (x: x != null) (map (r: r.egressRuntimeInterface or null) mine);

  modelledTenantPrefixes =
    let
      sites = canonicalSites.sites or [ ];
      collect =
        value:
        if builtins.isAttrs value then
          builtins.concatLists (map (n: collect value.${n}) (builtins.attrNames value))
        else if builtins.isList value then
          builtins.concatLists (map collect value)
        else if builtins.isString value && lib.hasInfix "/" value then

          [ value ]
        else
          [ ];
    in
    lib.unique (builtins.concatMap (s: collect (s.facts.domains or { })) sites);

  allNetworks =
    loopback.loopbackUnit
    // hostBridgeWan.networks
    // (pppoeVlanBridge.networks or { })
    // interfaceUnits.interfaceUnits;

  interfaceUnitsWithUniquePolicyRoutes =
    let

      canonicalOwnerName =
        dst: table: gateway: metric:
        lib.findFirst (name: name != null) null (
          map (
            modelKey:
            let
              routes = canonicalPolicyRoutesByInterface.${modelKey} or [ ];
              matches = builtins.any (
                route:
                (route.Destination or null) == dst
                && (route.Table or null) == table
                && (route.Gateway or null) == gateway
                && (route.Metric or null) == metric
              ) routes;
            in
            if matches then renderedInterfaceNames.${modelKey} or null else null
          ) (builtins.attrNames interfaces)
        );

      routeKey =
        route:
        "${toString (route.Table or 0)}|${route.Destination or ""}|${toString (route.Metric or 0)}"
        + "|${toString (route._s88PolicyOnly or false)}"
        + "|${toString (route._s88IntentKind or "-")}"

        + "|${toString (route.Gateway or "-")}"
        + "|${toString (route.PreferredSource or "-")}";

      isTable =
        value: builtins.isInt value || (builtins.isString value && builtins.match "[0-9]+" value != null);
      claimed = route: isTable (route.Table or null);
      step =
        acc: name:
        let
          unit = allNetworks.${name};

          routes = unit.routes or [ ];
          ownUnique =
            builtins.foldl'
              (
                state: route:
                if builtins.elem (routeKey route) state.seen then
                  state
                else
                  {
                    seen = state.seen ++ [ (routeKey route) ];
                    routes = state.routes ++ [ route ];
                  }
              )
              {
                seen = [ ];
                routes = [ ];
              }
              routes;

          keep = builtins.filter (
            route:
            let
              owner =
                if claimed route then
                  canonicalOwnerName (route.Destination or null) (route.Table or null)
                    (route.Gateway or null) (route.Metric or null)
                else
                  null;
            in
            if owner != null then name == "10-${owner}" else !(builtins.elem (routeKey route) acc.seen)
          ) ownUnique.routes;
        in
        {
          seen = acc.seen ++ map routeKey (builtins.filter claimed keep);
          units = acc.units // {
            ${name} = unit // {
              routes = keep;
            };
          };
        };
    in
    (builtins.foldl' step {
      seen = [ ];
      units = { };
    } (lib.sort (a: b: a < b) (builtins.attrNames allNetworks))).units;

  ecmpMembers =
    let
      mine =
        if selfRuntimeTarget == null then
          [ ]
        else
          builtins.filter (r: (r.target or null) == selfRuntimeTarget) canonicalRoutes;
      selectedRoutes = builtins.filter (
        r:
        let
          facts = if builtins.isAttrs (r.facts or null) then r.facts else { };
          multipath = facts.multipath or null;
          liveness = facts.liveness or null;
        in
        (builtins.isAttrs multipath && builtins.isString (multipath.authority or null))
        || (builtins.isAttrs liveness && (liveness.required or false) == true)
      ) mine;
      p2pPeers = import ./container-networks/policy-routing/peers.nix { inherit lib util; };
      interfaceAndLocalForGateway =
        gateway:
        let
          family = if lib.hasInfix ":" gateway then 6 else 4;
          matches = lib.filter (
            name:
            (
              if family == 6 then
                p2pPeers.ipv6PeerFor127 (p2pPeers.addressForFamily 6 (interfaces.${name} or { }))
              else
                p2pPeers.ipv4PeerFor31 (p2pPeers.addressForFamily 4 (interfaces.${name} or { }))
            ) == gateway
          ) interfaceView.interfaceNames;
        in
        if matches == [ ] then
          throw "FS-481: ECMP/liveness gateway ${gateway} does not resolve to a modeled p2p interface; declare the peer interface in the CPM forwarding model instead of assuming one"
        else if builtins.length matches > 1 then
          throw
            "FS-481: ECMP/liveness gateway ${gateway} resolves to ${toString (builtins.length matches)} modeled p2p interfaces; the renderer will not choose one"
        else
          let
            name = builtins.head matches;
          in
          {
            interface = renderedInterfaceNames.${name};
            localAddress = p2pPeers.addressForFamily family (interfaces.${name} or { });
          };
    in
    lib.unique (
      map (
        r:
        let
          facts = if builtins.isAttrs (r.facts or null) then r.facts else { };
          gateway =
            if builtins.isString (r.gateway or null) && r.gateway != "" then
              r.gateway
            else if builtins.isString (facts.via4 or null) && facts.via4 != "" then
              facts.via4
            else if builtins.isString (facts.via6 or null) && facts.via6 != "" then
              facts.via6
            else
              throw "FS-481: ECMP/liveness member is missing a gateway";
          table =
            if builtins.isInt (r.tableId or null) then
              r.tableId
            else
              throw "FS-481: ECMP/liveness member is missing its policy routing table";
          destination =
            if builtins.isString (r.dst or null) then
              r.dst
            else
              throw "FS-481: ECMP/liveness member is missing its destination prefix";
          liveness = facts.liveness or null;
          multipath = facts.multipath or null;
          loc = interfaceAndLocalForGateway gateway;
        in
        {
          inherit destination gateway table;
          interface = loc.interface;
          localAddress = loc.localAddress;
          livenessRequired = builtins.isAttrs liveness && (liveness.required or false) == true;
          multipathAuthority =
            if builtins.isAttrs multipath then multipath.authority or null else null;
        }
      ) selectedRoutes
    );

  output = {
    netdevs = pppoeVlanBridge.netdevs or { };
    networks = interfaceUnitsWithUniquePolicyRoutes;
    coreLaneInterfaces =
      if classes.isUpstreamSelector then
        lib.filter (
          name: classes.isUpstreamSelectorUplinkLane (renderedInterfaceNames.${name})
        ) interfaceView.interfaceNames
      else
        [ ];
    inherit renderedInterfaceNames;
    hasMultipathRoute =
      lib.any (
        network: lib.any (route: (route.MultiPathRoute or null) != null) (network.routes or [ ])
      ) (builtins.attrValues interfaceUnits.interfaceUnits)
      || lib.any (member: member.multipathAuthority != null) ecmpMembers;
    inherit ecmpMembers;
    fabricBfdPeers =
      let
        p2pPeers = import ./container-networks/policy-routing/peers.nix { inherit lib util; };
        fabricIfNames = lib.filter (
          name: classes.isUpstreamSelectorCoreInterface (renderedInterfaceNames.${name})
        ) interfaceView.interfaceNames;
        peersForFamily =
          family: name:
          let
            localAddress = p2pPeers.addressForFamily family (interfaces.${name} or { });
            peer =
              if family == 6 then p2pPeers.ipv6PeerFor127 localAddress else p2pPeers.ipv4PeerFor31 localAddress;
          in
          if peer == null || localAddress == null then
            null
          else
            {
              inherit peer;
              interface = renderedInterfaceNames.${name};
              inherit localAddress;
            };
      in
      lib.unique (
        lib.filter (entry: entry != null) (
          lib.concatMap (name: [
            (peersForFamily 4 name)
            (peersForFamily 6 name)
          ]) fabricIfNames
        )
      );
    ipv6AcceptRAInterfaces = lib.unique (
      hostBridgeWan.ipv6AcceptRAInterfaces ++ interfaceUnits.ipv6AcceptRAInterfaces
    );
    inherit (interfaceUnits) dynamicDelegatedRoutes;
    inherit (interfaceUnits) staticProviderRoutes;
    inherit (interfaceUnits) staticProviderPolicyRules;
    inherit dynamicSourceForwardRules;
    inherit dynamicDestinationForwardRules;
    inherit firewallTableName;
    dynamicPolicySourceRules = policyRouting.policyRoutingByInterface.dynamicSourceRules or [ ];
  };
in
output
