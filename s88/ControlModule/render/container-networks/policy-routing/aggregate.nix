{
  lib,
  canonicalPolicyRoutesByInterface ? { },
  interfaceNames,
  renderedInterfaceNames,
  isPolicy,
  isDownstreamSelectorPolicyInterface,
  isUpstreamSelectorCoreInterface,
  isUpstreamSelectorPolicyInterface,
  isPolicyUpstreamInterface,
  isPolicyDownstreamInterface,
  isAccessHostInterface,
  isDownstreamSelectorAccessInterface,
  sourceReachabilityRoutes,
  sourcePrefixes,
  forwardingSourceScope,
  returnRoutes ? null,
  forwardingRulesResolved ? [ ],
  interfaces ? { },
  ruleSourceScope,
  routesByOutputInterface,
  rawRoutesForPolicyTable,
  serviceDnsRoutes,
  localOriginDns ? {
    routesByInterface = _tableId: _sourceIfNames: { };
    rules =
      _tableId: _priority: _sourceIfNames:
      [ ];
  },
  policyRulesFor,
  dynamicPolicyRulesFor,
  hasAcceptForwardingRule,
  policyRoutingAllocations,
  forTarget,
  forTargetRules,
}:

let
  positiveInt =
    ifName: field: value:
    if builtins.isInt value && value > 0 then
      value
    else
      throw "FS-310-HDS-010-SDS-010-SMS-130: interface '${ifName}' policyRoutingAllocation.${field} must be a positive integer";

  policyRoutingAllocationFor =
    ifName:
    let
      allocation = policyRoutingAllocations.${ifName} or null;
      source = if builtins.isAttrs allocation then allocation.source or null else null;
    in
    if !(builtins.isAttrs allocation) || allocation == { } then
      throw "FS-310-HDS-010-SDS-010-SMS-130: interface '${ifName}' has NixOS policy-routing materialization but lacks CPM policyRoutingAllocation; renderer must not invent route table IDs or rule priorities"
    else if source != "control-plane-model" && source != "provider-contract" then
      throw "FS-310-HDS-010-SDS-010-SMS-130: interface '${ifName}' policyRoutingAllocation.source must be 'control-plane-model' or 'provider-contract'"
    else
      {
        tableId = positiveInt ifName "tableId" (allocation.tableId or null);
        priority = positiveInt ifName "priority" (allocation.priority or null);
        tableRulePriority = positiveInt ifName "tableRulePriority" (allocation.tableRulePriority or null);
        dynamicRulePriority = positiveInt ifName "dynamicRulePriority" (
          allocation.dynamicRulePriority or null
        );
        mainSuppressPriority = positiveInt ifName "mainSuppressPriority" (
          allocation.mainSuppressPriority or null
        );
      };
in
builtins.foldl'
  (
    acc: entry:
    let
      index = entry.index;
      ifName = entry.ifName;
      interfaceName = renderedInterfaceNames.${ifName};
      policyRoutingAllocation = policyRoutingAllocationFor ifName;
      tableId = policyRoutingAllocation.tableId;
      routeSourceIfNames = forTarget interfaceName;
      baseSourceIfNames = forTargetRules interfaceName;
      policyIngressLocalSourceIfNames =
        lib.optionals (isPolicy && isPolicyUpstreamInterface interfaceName)
          (
            lib.filter (
              name:
              isPolicyDownstreamInterface renderedInterfaceNames.${name}
              && hasAcceptForwardingRule renderedInterfaceNames.${name} interfaceName
            ) interfaceNames
          );
      sourceIfNames = lib.unique (baseSourceIfNames ++ policyIngressLocalSourceIfNames);
      # A SCOPE-LESS LANE GETS NO SOURCE-SCOPED RULES -- BUT KEEPS ITS OWN.
      #
      # FS-370 still requires the interface's per-lane diagnostic/return rules
      # (`To=10.1.0.0/32 iif=pdspaac ...`), which is why withholding *all* rules for the
      # interface failed closed. The rule that misroutes tenant traffic is the
      # source-scoped one:
      #
      #   measured 2026-12-04 on the cobalt HAT, downstream-selector:
      #     bundle lane (p2p-access-clients-downstream-selector): tableId=1009,
      #     policyRouting="none", reason="no-exit-default"
      #     rendered: `from 10.2.30.0/24 iif pacds lookup 1001 suppress_prefixlength 0`
      #   -> table 1001 has no default, so the tenant SYN that had left the access
      #      stopped at the selector (https -> 000).
      #
      # An empty source scope removes exactly those `from <prefix>` rules and leaves the
      # table/destination rules untouched.
      laneSaysNoScope =
        ((interfaces.${ifName}.backingRef or { }).lane or { }).policyRouting or null;
      sourceScope =
        if laneSaysNoScope == "none" then
          {
            staticPrefixes = [ ];
            sourceFiles = [ ];
          }
        else
          sourcePrefixes.forInterface interfaceName;
      # The source-scoped rules also come from the forwarding pairs, not only from the
      # tenant prefix scope -- so a scope-less lane must drop both sources.
      forwardingMainScope =
        if
          ((interfaces.${ifName}.backingRef or { }).lane or { }).policyRouting or null
          == "none"
        then
          {
            staticPrefixes = [ ];
            sourceFiles = [ ];
          }
        else
          forwardingSourceScope.forSourceInterface interfaceName;
      scopedRuleSource = ruleSourceScope.forInterface interfaceName sourceScope;
      emptyScope = {
        staticPrefixes = [ ];
        sourceFiles = [ ];
      };
      scopeHasEntries = scope: (scope.staticPrefixes or [ ]) != [ ] || (scope.sourceFiles or [ ]) != [ ];
      isReturnSideRuleIngress =
        sourceIfName:
        let
          sourceInterfaceName = renderedInterfaceNames.${sourceIfName};
        in
        sourceIfName != ifName
        && (
          (
            isDownstreamSelectorPolicyInterface interfaceName
            && isDownstreamSelectorPolicyInterface sourceInterfaceName
          )
          || (isPolicyUpstreamInterface interfaceName && isPolicyUpstreamInterface sourceInterfaceName)
          || (
            isUpstreamSelectorCoreInterface interfaceName && isUpstreamSelectorCoreInterface sourceInterfaceName
          )
        );
      isReturnSideSelfIngress =
        (
          isDownstreamSelectorPolicyInterface interfaceName
          && !(isPolicy || isUpstreamSelectorCoreInterface interfaceName)
        )
        || (isPolicy && isPolicyDownstreamInterface interfaceName)
        || (isPolicy && isPolicyUpstreamInterface interfaceName)
        || (
          isUpstreamSelectorCoreInterface interfaceName
          && !(isPolicy || isDownstreamSelectorPolicyInterface interfaceName)
        );

      effectiveMainSourceScope = sourceScope // {
        staticPrefixes = lib.unique (sourceScope.staticPrefixes ++ forwardingMainScope.staticPrefixes);
        sourceFiles = lib.unique (sourceScope.sourceFiles ++ forwardingMainScope.sourceFiles);
      };
      isCoreToCoreReturnSideIngress =
        sourceIfName:
        sourceIfName != ifName
        && isUpstreamSelectorCoreInterface interfaceName
        && isUpstreamSelectorCoreInterface (renderedInterfaceNames.${sourceIfName});
      ruleSourceScopeForIngress =
        sourceIfName:
        let
          sourceInterfaceName = renderedInterfaceNames.${sourceIfName};
          ingressSourceScope = sourcePrefixes.forInterface sourceInterfaceName;
          baseScope =
            if sourceIfName == ifName && isReturnSideSelfIngress then
              emptyScope
            else if isCoreToCoreReturnSideIngress sourceIfName then
              emptyScope
            else if isReturnSideRuleIngress sourceIfName then
              scopedRuleSource
            else if scopeHasEntries ingressSourceScope then
              ingressSourceScope
            else
              sourceScope;
          pairScope =
            if isDownstreamSelectorPolicyInterface interfaceName then
              {
                staticPrefixes = [ ];
                sourceFiles = [ ];
              }
            else
              forwardingSourceScope.forPair sourceInterfaceName interfaceName;
          forwardingScopeForIngress =
            if isReturnSideRuleIngress sourceIfName then
              forwardingMainScope
            else if sourceIfName == ifName then
              {
                staticPrefixes =
                  if isUpstreamSelectorPolicyInterface interfaceName then [ ] else forwardingMainScope.staticPrefixes;
                sourceFiles =
                  if isUpstreamSelectorPolicyInterface interfaceName then [ ] else forwardingMainScope.sourceFiles;
              }
            else
              emptyScope;
        in
        baseScope
        // {
          staticPrefixes = lib.unique (
            (baseScope.staticPrefixes or [ ])
            ++ forwardingScopeForIngress.staticPrefixes
            ++ pairScope.staticPrefixes
          );
          sourceFiles = lib.unique (
            (baseScope.sourceFiles or [ ]) ++ forwardingScopeForIngress.sourceFiles ++ pairScope.sourceFiles
          );
        };

      admittedOutPeerIfNames = lib.unique (
        lib.filter (n: n != null && n != interfaceName) (
          map (peer: lib.findFirst (n: renderedInterfaceNames.${n} == peer) null interfaceNames) (
            map (rule: rule.toInterface or null) (
              lib.filter (rule: (rule.fromInterface or null) == interfaceName) forwardingRulesResolved
            )
          )
        )
      );

      accessLaneTableId =
        let
          candidates = lib.filter (
            name:
            builtins.hasAttr name interfaces
            && isDownstreamSelectorAccessInterface (renderedInterfaceNames.${name} or name)
          ) interfaceNames;
        in
        if candidates == [ ] then
          tableId
        else
          (policyRoutingAllocationFor (builtins.head candidates)).tableId;

      tableIdForRoute =
        route:
        if builtins.isInt (route.tableId or null) then
          route.tableId
        else if
          builtins.isAttrs (route.intent or null) && builtins.isInt (route.intent.tableId or null)
        then
          route.intent.tableId
        else
          null;

      extraTableForRoute =
        route:
        if
          accessLaneTableId != tableId
          && tableIdForRoute route == accessLaneTableId
          && ((route.intent or { }).policyTableComplement or false)
          && (route.dst or route.Destination or null) != "0.0.0.0/0"
          && (route.dst or route.Destination or null) != "::/0"
        then
          accessLaneTableId
        else
          null;

      tableForRoute =
        route:
        let
          routeTable = tableIdForRoute route;
          isInternal = ((route.intent or { }).kind or null) == "internal-reachability";
        in
        if ((route.intent or { }).kind or null) == "service-endpoint-reachability" then
          tableId
        else if isInternal && routeTable != null then
          routeTable
        else
          null;

      modeledScopedDestinations = lib.unique (
        lib.concatMap (
          name:
          map (route: route.dst) (
            builtins.filter
              (
                route:
                builtins.isString (route.dst or null)
                && tableIdForRoute route == tableId
                && ((route.intent or { }).kind or null) == "internal-reachability"
              )
              (
                ((interfaces.${name}.routes or { }).ipv4 or [ ]) ++ ((interfaces.${name}.routes or { }).ipv6 or [ ])
              )
          )
        ) interfaceNames
      );
      cidrParts =
        value:
        if !(builtins.isString value) then
          null
        else
          let
            parts = lib.splitString "/" value;
          in
          if builtins.length parts != 2 then
            null
          else
            {
              addr = builtins.head parts;
              len = lib.toInt (builtins.elemAt parts 1);
            };
      ipv4Octets = addr: map (part: lib.toInt part) (lib.splitString "." addr);
      cidrCovers =
        cidr: address:
        let
          parsedCidr = cidrParts cidr;
          parsedAddress = cidrParts address;
        in
        parsedCidr != null
        && parsedAddress != null
        && parsedAddress.len > parsedCidr.len
        && (
          if lib.hasInfix ":" parsedCidr.addr then
            lib.take 4 (lib.splitString ":" parsedCidr.addr)
            == lib.take 4 (lib.splitString ":" parsedAddress.addr)
          else
            (parsedCidr.len / 8) * 8 == parsedCidr.len
            &&
              lib.take (parsedCidr.len / 8) (ipv4Octets parsedCidr.addr)
              == lib.take (parsedCidr.len / 8) (ipv4Octets parsedAddress.addr)
        );
      admittedOutDestinations =
        if returnRoutes == null then
          [ ]
        else
          lib.filter (dst: !(builtins.any (m: cidrCovers m.dst dst) modeledScopedDestinations)) (
            lib.unique (
              lib.concatMap (
                peer: returnRoutes.destinationsFor (renderedInterfaceNames.${peer} or peer)
              ) admittedOutPeerIfNames
            )
          );
      routesByInterface = routesByOutputInterface {
        inherit
          interfaceName
          rawRoutesForPolicyTable
          tableId
          ;
        sourceIfNames = routeSourceIfNames;
        inherit admittedOutDestinations modeledScopedDestinations extraTableForRoute;
        inherit tableForRoute;

        tableForOutputIfName =
          outputIfName:
          if
            isPolicy
            || isUpstreamSelectorCoreInterface interfaceName
            || isUpstreamSelectorPolicyInterface interfaceName
          then
            tableId
          else
            (policyRoutingAllocationFor outputIfName).tableId;
      };
      routesByInterfacePreferred = serviceDnsRoutes.preferAcrossInterfaces routesByInterface;

      modeledTableKey = ifName: (policyRoutingAllocationFor ifName).tableId;
      scopeSiblings =
        let
          scope = modeledTableKey ifName;
        in
        if scope == null then
          [ ]
        else
          lib.filter (n: n != ifName && modeledTableKey n == scope) interfaceNames;
      siblingServiceDnsRoutes = lib.concatMap (
        sibling:
        lib.filter (route: ((route.intent or { }).kind or null) == "service-dns-reachability") (
          routesByInterfacePreferred.${sibling} or [ ]
        )
      ) scopeSiblings;
      routesByInterfaceScoped = lib.mapAttrs (
        _: routes: routes ++ siblingServiceDnsRoutes
      ) routesByInterfacePreferred;
      localOriginSourceIfNames = lib.unique (routeSourceIfNames ++ sourceIfNames);
      localOriginRoutesByInterface = localOriginDns.routesByInterface tableId localOriginSourceIfNames;
      localOriginRules =
        localOriginDns.rules tableId policyRoutingAllocation.tableRulePriority
          localOriginSourceIfNames;
      destinationScopeForIngress =
        sourceIfName:
        let

          sourceRenderedOrSelf =
            let
              renderedName = renderedInterfaceNames.${sourceIfName} or null;
            in
            if renderedName != null then renderedName else sourceIfName;
          crossesAccess =
            isDownstreamSelectorAccessInterface interfaceName
            && isDownstreamSelectorPolicyInterface sourceRenderedOrSelf;
          _diag = true;
          routesForTargetOutput = routesByInterface.${ifName} or [ ];
          routeDestinations = map (route: route.Destination or null) routesForTargetOutput;
        in
        if crossesAccess then
          [ ]
        else
          lib.filter (prefix: builtins.elem prefix.prefix routeDestinations) (
            (ruleSourceScopeForIngress sourceIfName).staticPrefixes
          );
      rulesForThisInterface = lib.concatMap (
        sourceIfName:
        let
          ownPrefixes = (sourcePrefixes.forInterface interfaceName).staticPrefixes;
          ownPrefixSet = map (p: p.prefix) ownPrefixes;

          destinationScope =
            if sourceIfName == ifName then
              [ ]
            else
              lib.filter (prefix: builtins.elem prefix.prefix ownPrefixSet) (
                destinationScopeForIngress sourceIfName
              );
          sourceScopeForRule = (ruleSourceScopeForIngress sourceIfName).staticPrefixes;
          destinationScopedRules =
            policyRulesFor interfaceName tableId policyRoutingAllocation.tableRulePriority
              policyRoutingAllocation.mainSuppressPriority [ sourceIfName ] [ ]
              destinationScope;
          sourceScopedRules =
            policyRulesFor interfaceName tableId policyRoutingAllocation.tableRulePriority
              policyRoutingAllocation.mainSuppressPriority
              [ sourceIfName ]
              sourceScopeForRule
              [ ];
        in
        if
          sourceIfName == ifName
          && isReturnSideSelfIngress
          && !(isUpstreamSelectorCoreInterface interfaceName)
        then
          [ ]
        else if
          sourceIfName == ifName
          && isUpstreamSelectorPolicyInterface interfaceName
          && scopeHasEntries forwardingMainScope
        then
          [ ]
        else if isCoreToCoreReturnSideIngress sourceIfName then

          lib.optionals (destinationScope != [ ]) destinationScopedRules
        else if destinationScope != [ ] && sourceScopeForRule != [ ] then
          destinationScopedRules ++ sourceScopedRules
        else
          policyRulesFor interfaceName tableId policyRoutingAllocation.tableRulePriority
            policyRoutingAllocation.mainSuppressPriority
            [ sourceIfName ]
            sourceScopeForRule
            destinationScope
      ) sourceIfNames;
      forwardingIngressRules =
        let
          tableRuleFor = prefix: {
            Family = if (prefix.family or 4) == 6 then "ipv6" else "ipv4";
            From = prefix.prefix;
            IncomingInterface = interfaceName;
            Priority = policyRoutingAllocation.dynamicRulePriority;
            Table = tableId;
          };
          mainFallbackRuleFor = prefix: {
            Family = if (prefix.family or 4) == 6 then "ipv6" else "ipv4";
            From = prefix.prefix;
            IncomingInterface = interfaceName;
            Priority = policyRoutingAllocation.mainSuppressPriority;
            SuppressPrefixLength = 0;
            Table = 254;
          };
        in
        builtins.concatMap (prefix: [
          (tableRuleFor prefix)
          (mainFallbackRuleFor prefix)
        ]) forwardingMainScope.staticPrefixes;
      ownReachabilityPrefixes =
        map (p: p.prefix)
          (sourcePrefixes.forInterface interfaceName).staticPrefixes;

      dropForeignDestinationRule =
        rule: (rule.To or null) == null || builtins.elem rule.To ownReachabilityPrefixes;
      # A TENANT DATA-PATH RULE TAKES THE LANE'S TABLE; THE DNS RETURN RULES DO NOT.
      #
      # An access-edge lane on a selector allocates its own slot (1001) while the lane's
      # table -- the one whose default is installed -- is the policy-facing lane's (1009).
      # Retargeting every rule (4a2a9856) fixed the data path and broke the resolver,
      # because the DNS local-origin return rules also carry `From` and depend on the
      # allocation:
      #
      #   measured 2026-12-04 on the cobalt HAT, downstream-selector:
      #     all rules -> 1009: tenant `dig @10.2.30.1` answered nothing and
      #     `curl https://…` became `(28) Resolving timed out`
      #
      # So only the data-path rules (`rulesForThisInterface` and the forwarding-pair
      # ingress rules) are retargeted; `localOriginRules` keep their table.
      laneTableForThisInterface =
        let
          lane = ((interfaces.${ifName}.backingRef or { }).lane or { });
        in
        if builtins.isInt (lane.tableId or null) then lane.tableId else null;
      # A HOST-SOURCE RULE IS A RESOLVER IDENTITY, NOT TENANT TRAFFIC.
      #
      # Retargeting the single-address rules too moved the access resolver's own outgoing
      # queries (`from 10.2.30.1`) into the lane table, which carries the default but not
      # the tenant namespaces, so the cross-tenant `unlock.home.arpa` lookups stopped
      # resolving while general DNS stayed green:
      #
      #   measured 2026-12-04 on the cobalt HAT: after retargeting every scoped rule,
      #   `client cobalt` -> tang-dns NO-RESOLUTION, tang-dns6 NO-RESOLUTION (they were
      #   RESOLVED before the retarget), dns still RESOLVED.
      #
      # Only rules scoped by a *prefix* (a tenant subnet) move to the lane's table.
      isHostSource =
        from:
        lib.hasSuffix "/32" from || lib.hasSuffix "/128" from;
      retargetToLaneTable =
        rule:
        let
          from = rule.From or null;
        in
        if
          laneTableForThisInterface != null
          && builtins.isString from
          && !(isHostSource from)
          && (rule.Table or null) == tableId
        then
          rule // { Table = laneTableForThisInterface; }
        else
          rule;
      allRulesForThisInterface = lib.unique (
        builtins.filter dropForeignDestinationRule (
          (map retargetToLaneTable (rulesForThisInterface ++ forwardingIngressRules))
          ++ localOriginRules
        )
      );
      hasMainLookupRuleForSource =
        source:
        builtins.any (
          rule:
          (rule.From or null) == (source.prefix or null)
          && (rule.Table or null) == 254
          && (rule.SuppressPrefixLength or null) == 0
        ) allRulesForThisInterface;
      mainSourceRoutes = lib.filter (route: route != null) (
        map (sourceReachabilityRoutes.routeFor ifName) (
          lib.filter (
            source:
            hasMainLookupRuleForSource source
            && sourceReachabilityRoutes.matchesInterfaceOrigin interfaceName source
          ) effectiveMainSourceScope.staticPrefixes
        )
      );
    in
    {
      routes =
        let
          routesWithPolicyTables = builtins.foldl' (
            routesAcc: outputIfName:
            routesAcc
            // {
              ${outputIfName} =
                (routesAcc.${outputIfName} or [ ]) ++ (routesByInterfaceScoped.${outputIfName} or [ ]);
            }
          ) acc.routes (builtins.attrNames routesByInterfaceScoped);
        in
        builtins.foldl' (
          routesAcc: outputIfName:
          routesAcc
          // {
            ${outputIfName} =
              (routesAcc.${outputIfName} or [ ]) ++ (localOriginRoutesByInterface.${outputIfName} or [ ]);
          }
        ) routesWithPolicyTables (builtins.attrNames localOriginRoutesByInterface);
      mainRoutes = acc.mainRoutes // {
        ${ifName} = (acc.mainRoutes.${ifName} or [ ]) ++ mainSourceRoutes;
      };
      rules = acc.rules // {
        ${ifName} = (acc.rules.${ifName} or [ ]) ++ allRulesForThisInterface;
      };
      dynamicSourceRules =
        acc.dynamicSourceRules
        ++ lib.concatMap (
          sourceIfName:
          dynamicPolicyRulesFor interfaceName tableId policyRoutingAllocation.dynamicRulePriority
            policyRoutingAllocation.mainSuppressPriority
            [ sourceIfName ]
            (ruleSourceScopeForIngress sourceIfName).sourceFiles
        ) sourceIfNames;
    }
  )
  {
    routes = { };
    mainRoutes = { };
    rules = { };
    dynamicSourceRules = [ ];
  }
  (lib.imap0 (index: ifName: { inherit index ifName; }) interfaceNames)
