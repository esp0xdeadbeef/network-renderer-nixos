{
  lib,
  util,
  containerModel,
  forwardingIntent ? null,
  firewallRuleset ? null,
  canonicalRoutingAuthoritative ? false,
  interfaces,
  interfaceNames,
  renderedInterfaceNames,
  policyTableForRenderedName,
  interfaceKeyForRenderedName,
  upstreamLanesMatch,
  isSelector,
  isUpstreamSelector,
  isPolicy,
  isDownstreamSelectorAccessInterface,
  isDownstreamSelectorPolicyInterface,
  isUpstreamSelectorCoreInterface,
  isUpstreamSelectorPolicyInterface,
  isPolicyDownstreamInterface,
  isPolicyUpstreamInterface,
  isOverlayInterface,
  isCoreTransitInterface,
  isAccessHostInterface,
  mkRoute,
  isExternalValidationDelegatedPrefixRoute,
  sourceKindForRenderedName,
  runtimeInterfaceToContainerName ? { },
}:
let
  peers = import ./policy-routing/peers.nix { inherit lib util; };
  forwardingRuleSet = import ./policy-routing/forwarding-rules.nix {
    inherit
      lib
      containerModel
      forwardingIntent
      runtimeInterfaceToContainerName
      ;
  };
  inherit (forwardingRuleSet)
    forwardingRulesResolved
    hasAcceptForwardingRule
    hasAcceptForwardingRuleForRoute
    ;
  routeSources = import ./policy-routing/source-interfaces.nix {
    inherit
      lib
      interfaces
      interfaceNames
      renderedInterfaceNames
      interfaceKeyForRenderedName
      ;
    inherit (peers) addressForFamily ipv4PeerFor31 ipv6PeerFor127;
    policyRoutingSources = containerModel.policyRoutingSources or { };
    forwardingRules = forwardingRulesResolved;
  };
  sourceReachabilityRoutes = import ./policy-routing/source-reachability-routes.nix {
    inherit
      lib
      interfaces
      policyTableForRenderedName
      peers
      ;
  };
  siteDestinations = import ./policy-routing/site-destinations.nix {
    inherit lib util containerModel;
  };
  returnRoutes = import ./policy-routing/return-routes.nix {
    inherit
      lib
      interfaces
      renderedInterfaceNames
      interfaceKeyForRenderedName
      isUpstreamSelector
      isUpstreamSelectorCoreInterface
      ;
    inherit (peers) addressForFamily ipv4PeerFor31 ipv6PeerFor127;
    inherit (siteDestinations) returnDestinationsForAccessUnit returnDestinationsForTenant;
  };
  routeHelpers = import ./policy-routing/route-helpers.nix {
    inherit
      lib
      interfaces
      interfaceNames
      peers
      ;
  };
  inherit (routeHelpers) routeOutputInterface;
  serviceDnsRoutes = import ./policy-routing/service-dns-routes.nix {
    inherit lib routeHelpers;
  };
  localOriginDns = import ./policy-routing/local-origin-dns.nix {
    inherit lib interfaces routeHelpers;
    services = containerModel.services or { };
  };
  explicitReturnRoutes = import ./policy-routing/explicit-return-routes.nix {
    inherit
      lib
      interfaces
      interfaceNames
      renderedInterfaceNames
      ;
    inherit (peers) addressForFamily ipv4PeerFor31 ipv6PeerFor127;
  };
  policyOnlyProjection = import ./policy-routing/policy-only-projection.nix {
    inherit renderedInterfaceNames;
    policyRoutingSources = containerModel.policyRoutingSources or { };
  };
  # THE MODEL NAMES THE PREFIXES; THIS IS THE MAPPING, NOTHING ELSE.
  #
  # The import used to receive `policyTableForRenderedName`, `sourceKindForRenderedName`
  # and the rendered-name -> model-interface lookup so the file could decide a scope
  # from the interface's lane, its table, or its `sourceKind` -- i.e. so the renderer
  # could answer "what kind of router is this interface on?". It receives the
  # container model and reads `policyRoutingSourcePrefixes` from it.
  sourcePrefixes = import ./policy-routing/source-prefixes.nix {
    inherit lib containerModel;
  };
  forwardingSourceScope = import ./policy-routing/forwarding-source-scope.nix {
    inherit lib forwardingRulesResolved;
  };
  ruleSourceScope = import ./policy-routing/rule-source-scope.nix {
    inherit
      isSelector
      isPolicy
      isDownstreamSelectorPolicyInterface
      isPolicyUpstreamInterface
      ;
  };
  rawRoutesForPolicyTable = import ./policy-routing/raw-routes.nix {
    inherit canonicalRoutingAuthoritative;
    inherit
      lib
      interfaces
      interfaceNames
      renderedInterfaceNames
      interfaceKeyForRenderedName
      ;
    inherit
      isSelector
      isUpstreamSelector
      isPolicy
      isDownstreamSelectorAccessInterface
      isDownstreamSelectorPolicyInterface
      ;
    inherit
      isUpstreamSelectorCoreInterface
      isUpstreamSelectorPolicyInterface
      isPolicyDownstreamInterface
      isPolicyUpstreamInterface
      isAccessHostInterface
      ;
    inherit
      returnRoutes
      explicitReturnRoutes
      policyOnlyProjection
      routeHelpers
      routeOutputInterface
      hasAcceptForwardingRule
      hasAcceptForwardingRuleForRoute
      ;
    inherit isExternalValidationDelegatedPrefixRoute;

    selectedScopes = selectedScopesOf resolvedReachability;
  };
  routesByOutputInterface = import ./policy-routing/routes-by-output-interface.nix {
    inherit mkRoute routeOutputInterface;
  };
  policyRulesFor = import ./policy-routing/rules.nix {
    inherit
      lib
      renderedInterfaceNames
      isSelector
      isUpstreamSelector
      isDownstreamSelectorPolicyInterface
      isUpstreamSelectorPolicyInterface
      ;
  };
  dynamicPolicyRulesFor = import ./policy-routing/dynamic-rules.nix {
    inherit
      lib
      renderedInterfaceNames
      isSelector
      isUpstreamSelector
      isDownstreamSelectorPolicyInterface
      isUpstreamSelectorPolicyInterface
      ;
  };
  aggregatePolicyRouting = import ./policy-routing/aggregate.nix {
    inherit
      lib
      interfaceNames
      renderedInterfaceNames
      isPolicy
      isDownstreamSelectorPolicyInterface
      isUpstreamSelectorCoreInterface
      isUpstreamSelectorPolicyInterface
      isPolicyUpstreamInterface
      isPolicyDownstreamInterface
      isAccessHostInterface
      isDownstreamSelectorAccessInterface
      returnRoutes
      forwardingRulesResolved
      interfaces
      sourceReachabilityRoutes
      sourcePrefixes
      forwardingSourceScope
      ruleSourceScope
      routesByOutputInterface
      rawRoutesForPolicyTable
      serviceDnsRoutes
      localOriginDns
      policyRulesFor
      dynamicPolicyRulesFor
      hasAcceptForwardingRule
      ;
    policyRoutingAllocations = lib.mapAttrs (
      _: iface: if iface ? policyRoutingAllocation then iface.policyRoutingAllocation else null
    ) interfaces;
    inherit (routeSources) forTarget forTargetRules;
  };

  modeledLaneRoutes = builtins.concatMap (
    name:
    map
      (route: {
        lane = (route.lane or { }).access or null;
        inherit (route) dst via4 via6;
      })
      (
        builtins.filter
          (
            route:
            ((route.lane or { }).access or null) != null
            && ((route.intent or { }).kind or null) == "internal-reachability"
          )
          (
            ((interfaces.${name}.routes or { }).ipv4 or [ ]) ++ ((interfaces.${name}.routes or { }).ipv6 or [ ])
          )
      )
  ) interfaceNames;
  modeledScopedDestinationsByLane = builtins.listToAttrs (
    map (lane: {
      name = lane;
      value = map (route: { inherit (route) dst via4 via6; }) (
        builtins.filter (route: route.lane == lane) modeledLaneRoutes
      );
    }) (lib.unique (map (route: route.lane) modeledLaneRoutes))
  );
  effectiveRuntimeRealization =
    if
      containerModel ? runtimeTarget
      && builtins.isAttrs containerModel.runtimeTarget
      && builtins.isAttrs (containerModel.runtimeTarget.effectiveRuntimeRealization or null)
    then
      containerModel.runtimeTarget.effectiveRuntimeRealization
    else
      { };
  resolvedReachability =
    let
      value = effectiveRuntimeRealization.resolvedReachability or { };
    in
    if builtins.isAttrs value then value else { };

  selectedScopesOf =
    reachability:
    lib.unique (
      builtins.filter builtins.isString (
        map (entry: entry.scope or null) (
          if builtins.isList (reachability.selects or null) then reachability.selects else [ ]
        )
      )
    );
  relationSelectionRulesRaw = effectiveRuntimeRealization.routeSelectionRules or [ ];
  relationSelectionRules =
    if builtins.isList relationSelectionRulesRaw then
      import ./policy-routing/relation-selection-rules.nix {
        inherit
          lib
          interfaces
          renderedInterfaceNames
          ;
        routeSelectionRules = relationSelectionRulesRaw;
      }
    else
      throw "FS-270-HDS-010-SDS-010-SMS-020: effectiveRuntimeRealization.routeSelectionRules must be a list";
  relationRuleKeys = builtins.attrNames relationSelectionRules.rulesByInterface;
  targetOriginatedSelection = import ./policy-routing/target-originated-selection.nix {
    inherit
      lib
      interfaces
      renderedInterfaceNames
      ;
    targetOriginatedSelection = effectiveRuntimeRealization.targetOriginatedSelection or null;
  };
  targetOriginatedRuleKeys = builtins.attrNames targetOriginatedSelection.rulesByInterface;
  allRuleKeys = lib.unique (
    (builtins.attrNames aggregatePolicyRouting.rules) ++ relationRuleKeys ++ targetOriginatedRuleKeys
  );
  policyRoutingWithRelationSelection = aggregatePolicyRouting // {
    rules = builtins.listToAttrs (
      map (ifName: {
        name = ifName;
        value =
          (aggregatePolicyRouting.rules.${ifName} or [ ])
          ++ (relationSelectionRules.rulesByInterface.${ifName} or [ ])
          ++ (targetOriginatedSelection.rulesByInterface.${ifName} or [ ]);
      }) allRuleKeys
    );
  };
in
{
  policyRoutingByInterface =
    let
      merged = import ./policy-routing/multipath-merge.nix {
        inherit lib renderedInterfaceNames;
        routesByInterface = policyRoutingWithRelationSelection.routes or { };
      };
    in
    policyRoutingWithRelationSelection // { routes = merged; };

  rawRoutesByInterface = policyRoutingWithRelationSelection.routes or { };
  inherit modeledScopedDestinationsByLane;
}
