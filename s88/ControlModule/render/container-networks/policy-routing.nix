{
  lib,
  containerModel,
  interfaces,
  interfaceNames,
  renderedInterfaceNames,
  # THE PLAN NAMES ITS INGRESS IN THE MODEL'S NAME SPACE; THIS FILE EMITS THE
  # NAME THE TARGET REALIZED.
  #
  # `iif` on a published rule is the model's name for the ingress interface: the
  # interface key itself (`tenant-vlan2`) or the name the model publishes for it
  # (`renderedIfName`, e.g. `access-vlan2`). That name is a DESIRED runtime name,
  # not necessarily the one the target carries: FS-320 lets this renderer derive
  # a deterministic valid runtime name when the platform cannot carry the
  # desired one, and it does -- an interface wanting `clients` (a name radvd's
  # grammar cannot address) is realized as `clie`. The consumers of
  # `policyRoutingByInterface.rules` look the set up by modelled interface key
  # and compare each rule's `IncomingInterface` against the REALIZED name, so the
  # split is explicit here: the map is keyed by the modelled interface `iif`
  # resolves to, and the value states the name the interface was created with --
  # the same translation `forwarding-rules.nix` applies through
  # `runtimeInterfaceToContainerName`.
  #
  # Resolving through `interfaceKeyForRenderedName` (rather than a local
  # inversion) is deliberate: it answers null on an ambiguous match instead of
  # picking by attribute order, so a logical name that collides with another
  # interface's realized name is a producer defect we report, not a fact we guess.
  interfaceKeyForRenderedName,
  ...
}:

# THE POLICY PLAN IS THE MODEL'S; THIS FILE ONLY SPELLS IT IN SYSTEMD'S SYNTAX.
#
# Everything this module used to do — elect a lane table, decide which ingress
# carries a source scope, order a tenant scope before its lanes, emit the
# suppress-main rule, build return routes — was policy, and policy is now a
# canonical collection:
#
#     canonicalPolicyRules      (network-realization-schema b041584)
#       = [ { priority; table; from?; iif?; suppressPrefixLength?; family? } ]
#
# published by network-control-plane-model and projected unchanged by
# network-realization-model. The ten modules that built the rules instead are
# replaced by `throw` stubs that name this file; nothing may import them again.
#
# FAIL CLOSED, WITH THE POINTER. A target that carries policy scope (any interface
# publishes an allocation table or a lane table) and whose bundle publishes no
# plan cannot be rendered: the renderer has no rules to map and will not construct
# them. A target with no policy scope renders nothing here, which is exactly right
# for a plain `wan -> lan` router.
let
  attrsOrEmpty = value: if builtins.isAttrs value then value else { };
  listOrEmpty = value: if builtins.isList value then value else [ ];

  plan = containerModel.canonicalPolicyRules or null;

  hasPolicyScope = builtins.any (
    name:
    let
      iface = attrsOrEmpty (interfaces.${name} or null);
      alloc = attrsOrEmpty (iface.policyRoutingAllocation or null);
      lane = attrsOrEmpty ((attrsOrEmpty (iface.backingRef or null)).lane or null);
    in
    builtins.isInt (alloc.tableId or null) || builtins.isInt (lane.tableId or null)
  ) interfaceNames;

  targetLabel = containerModel.unitName or containerModel.containerName or "unknown";

  interfaceTableOf =
    name:
    let
      iface = attrsOrEmpty interfaces.${name};
      allocation = attrsOrEmpty (iface.policyRoutingAllocation or null);
      lane = attrsOrEmpty ((attrsOrEmpty (iface.backingRef or null)).lane or null);
    in
    if builtins.isInt (allocation.tableId or null) then
      allocation.tableId
    else if builtins.isInt (lane.tableId or null) then
      lane.tableId
    else
      null;

  interfaceCarriesDefault =
    name:
    let
      iface = attrsOrEmpty interfaces.${name};
      routes = attrsOrEmpty (iface.routes or null);
      hasFamilyDefault =
        family:
        let
          field = if family == 4 then "ipv4" else "ipv6";
          destination = if family == 4 then "0.0.0.0/0" else "::/0";
        in
        lib.any
          (route: (route.dst or null) == destination)
          (listOrEmpty (routes.${field} or [ ]));
    in
    hasFamilyDefault 4 || hasFamilyDefault 6;

  # A GLOBAL RULE HAS NO INGRESS.
  #
  # The router's own resolver query is sourced from its service identity and
  # does not arrive on an interface, so the plan states no `iif` and the rule
  # must not state `IncomingInterface`. It still needs a `.network` unit to live
  # in: attach it to the interface that publishes the table (prefer the one that
  # carries the default), which is target placement, not policy.
  interfaceKeyForTable =
    table:
    let
      owners = builtins.filter (name: interfaceTableOf name == table) interfaceNames;
      defaultOwners = builtins.filter interfaceCarriesDefault owners;
    in
    if defaultOwners != [ ] then
      builtins.head defaultOwners
    else if owners != [ ] then
      builtins.head owners
    else
      null;

  # THE NAME IN `IncomingInterface=` IS THE REALIZED NAME, NOT THE PLAN'S.
  #
  # networkd compares `IncomingInterface=` against the kernel name, and every
  # consumer in `interface-units.nix` compares it against
  # `renderedInterfaceNames`; emitting the plan's name would install a rule that
  # matches nothing whenever the target had to realize a different valid name
  # (FS-320). `modelKey` is the modelled interface the plan's `iif` resolves to,
  # so its realized name is the one to state.
  rulesOf =
    { modelKey, rule, omitIif ? false }:
    let
      family = rule.family or null;
    in
    {
      # THE OPTION NAMES ARE SYSTEMD'S, NOT THE PLAN'S. The plan states
      # `priority`/`table` in the model's vocabulary; `[RoutingPolicyRule]`
      # states `Priority=`/`Table=`. Emitting the model spelling here made
      # networkd report the entry as `extra fields [priority table]` and the
      # NixOS option type reject it -- a spelling this file owns, not policy.
      Priority = rule.priority;
      Table = rule.table;
      Family =
        if builtins.isInt family then
          (
            if family == 6 then
              "ipv6"
            else if family == 4 then
              "ipv4"
            else
              throw "FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for '${targetLabel}' states an unsupported family ${builtins.toJSON family}"
          )
        else
          "both";
    }
    // lib.optionalAttrs (builtins.isString (rule.from or null)) { From = rule.from; }
    // lib.optionalAttrs (builtins.isString (rule.to or null)) { To = rule.to; }
    // (if omitIif then { } else { IncomingInterface = renderedInterfaceNames.${modelKey}; })
    // lib.optionalAttrs (builtins.isBool (rule.invert or null)) { InvertRule = rule.invert; }
    // lib.optionalAttrs (builtins.isInt (rule.suppressPrefixLength or null)) {
      SuppressPrefixLength = rule.suppressPrefixLength;
    }
    // lib.optionalAttrs (builtins.isInt (rule.suppressInterface or null)) {
      SuppressInterfaceGroup = rule.suppressInterface;
    };

  validated =
    if plan == null then
      (if hasPolicyScope then
        throw "FS-310-HDS-040-SDS-010-SMS-101: the bundle publishes no 'canonicalPolicyRules' for target '${targetLabel}', which carries policy scope; the renderer will not build policy rules (network-realization-schema b041584)"
       else
        [ ])
    else if !(builtins.isList plan) then
      throw "FS-310-HDS-040-SDS-010-SMS-101: 'canonicalPolicyRules' for target '${targetLabel}' must be a list (got ${builtins.toJSON plan})"
    else
      plan;

  # Both name spaces, per modelled interface, so a producer defect shows the
  # names it could have used instead of only the realized ones.
  nameLineOf =
    ifName:
    let
      iface = if builtins.isAttrs (interfaces.${ifName} or null) then interfaces.${ifName} else { };
      desiredName = iface.renderedIfName or "-";
      realizedName = renderedInterfaceNames.${ifName} or "-";
    in
    "${ifName} (model '${desiredName}', realizes '${realizedName}')";

  # `from`/`to` is a runtime-published prefix file path, not an IPv6 prefix.
  # systemd-networkd cannot express `From=/run/secrets/...`; these rules are
  # projected to the dynamic policy-rule service that resolves the prefix
  # before installing it (the same mechanism dynamic delegated routes use).
  isDynamicPrefixPath =
    value:
    builtins.isString value
    && builtins.stringLength value > 0
    && builtins.substring 0 1 value == "/";

  isDynamicRule =
    rule:
    builtins.isAttrs rule
    && (isDynamicPrefixPath (rule.from or null) || isDynamicPrefixPath (rule.to or null));

  staticValidated = builtins.filter (rule: !(isDynamicRule rule)) validated;
  dynamicValidated = builtins.filter isDynamicRule validated;

  runtimeDerivationBySourceFile =
    sourceFile:
    let
      matches = builtins.concatMap
        (ifName:
          let
            iface = attrsOrEmpty interfaces.${ifName};
            rawRoutes = iface.routes or null;
            routeList =
              if builtins.isList rawRoutes then
                rawRoutes
              else if builtins.isAttrs rawRoutes then
                let entries = rawRoutes.ipv6 or null; in if builtins.isList entries then entries else [ ]
              else
                [ ];
          in
          map
            (route: {
              delegatedPrefixLength = route.delegatedPrefixLength or null;
              perTenantPrefixLength = route.perTenantPrefixLength or null;
              slot = route.slot or null;
            })
            (builtins.filter
              (route:
                builtins.isAttrs route
                && (route.sourceFile or null) == sourceFile
                && ((attrsOrEmpty (route.intent or null)).kind or null) == "runtime-routed-prefix-return")
              routeList))
        interfaceNames;
      valid = builtins.filter
        (m:
          builtins.isInt m.delegatedPrefixLength
          && builtins.isInt m.perTenantPrefixLength
          && builtins.isInt m.slot)
        matches;
    in
    if valid == [ ] then null else builtins.head valid;

  rulesByInterface = builtins.foldl' (
    acc: rule:
    let
      iif = rule.iif or null;
      hasIif = builtins.isString iif && iif != "";
      modelKey = if hasIif then interfaceKeyForRenderedName iif else interfaceKeyForTable (rule.table or null);
    in
    if !(builtins.isAttrs rule) || !(builtins.isInt (rule.priority or null)) || !(builtins.isInt (rule.table or null)) then
      throw "FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for '${targetLabel}' must state an integer priority and table (got ${builtins.toJSON rule})"
    else if !hasIif && modelKey == null then
      # A global rule must name a table some modelled interface of this target
      # publishes; otherwise there is no unit to carry it and no authority for
      # the table.
      throw "FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for '${targetLabel}' states no ingress interface and table ${toString (rule.table or null)}, which no modelled interface publishes (interfaces: ${builtins.concatStringsSep ", " (map nameLineOf interfaceNames)}); the renderer will not invent a table owner (got ${builtins.toJSON rule})"
    else if hasIif && modelKey == null then
      # A rule whose `iif` names no published interface name of this target is a
      # producer defect, not something to rename here -- the same closed answer
      # the route slice gives.
      throw "FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for '${targetLabel}' names ingress '${iif}', which resolves to no modelled interface of this target (interfaces: ${builtins.concatStringsSep ", " (map nameLineOf interfaceNames)}); the renderer will not attach a rule set to an interface it cannot identify (got ${builtins.toJSON rule})"
    else
      acc
      // {
        ${modelKey} = (acc.${modelKey} or [ ]) ++ [ (rulesOf { inherit modelKey rule; omitIif = !hasIif; }) ];
      }
  ) { } staticValidated;

  dynamicSourceRules = map (
    rule:
    let
      iif = rule.iif or null;
      hasIif = builtins.isString iif && iif != "";
      modelKey = if hasIif then interfaceKeyForRenderedName iif else interfaceKeyForTable (rule.table or null);
      fromIsPath = isDynamicPrefixPath (rule.from or null);
      toIsPath = isDynamicPrefixPath (rule.to or null);
      sourceFile = if fromIsPath then rule.from else rule.to;
      match = if fromIsPath then "from" else "to";
      derivation = runtimeDerivationBySourceFile sourceFile;
    in
    if fromIsPath && toIsPath then
      throw "FS-310-HDS-040-SDS-010-SMS-101: dynamic canonicalPolicyRules entry for '${targetLabel}' cannot have both a file-backed from and to (got ${builtins.toJSON rule})"
    else if !(builtins.isInt (rule.priority or null)) || !(builtins.isInt (rule.table or null)) then
      throw "FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for '${targetLabel}' must state an integer priority and table (got ${builtins.toJSON rule})"
    else if !hasIif && modelKey == null then
      throw "FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for '${targetLabel}' states no ingress interface and table ${toString (rule.table or null)}, which no modelled interface publishes; the renderer will not invent a table owner"
    else if hasIif && modelKey == null then
      throw "FS-310-HDS-040-SDS-010-SMS-101: canonicalPolicyRules entry for '${targetLabel}' names ingress '${iif}', which resolves to no modelled interface of this target"
    else if !(builtins.isInt (rule.family or null)) then
      throw "FS-310-HDS-040-SDS-010-SMS-101: dynamic canonicalPolicyRules entry for '${targetLabel}' must state an integer family (got ${builtins.toJSON rule})"
    else
      {
        interfaceName = renderedInterfaceNames.${modelKey};
        inherit sourceFile match;
        inherit (rule) priority table family;
      }
      // lib.optionalAttrs (builtins.isInt (rule.suppressPrefixLength or null)) {
        inherit (rule) suppressPrefixLength;
      }
      // lib.optionalAttrs (derivation != null) {
        deriveTenantPrefix = true;
        inherit (derivation) delegatedPrefixLength perTenantPrefixLength slot;
      }
  ) dynamicValidated;
in
{
  # The interface keys are the modelled interfaces the plan's ingress names
  # resolve to; a rule whose `iif` names no published interface of this target
  # is a producer defect, not something to rename here.
  policyRoutingByInterface = {
    routes = { };
    mainRoutes = { };
    rules = rulesByInterface;
    dynamicSourceRules = dynamicSourceRules;
  };

  rawRoutesByInterface = { };

  # PER-LANE DESTINATIONS ARE A GROUPING OF `canonicalRoutes`, NOT A DECISION.
  #
  # This used to be computed from a renderer-side route pool filtered by
  # `route.lane`; the same records are the canonical collection, so the grouping
  # is a map over published data and nothing else. A bundle with no lane routes
  # yields no destinations (a plain `wan -> lan` target), which is "nothing", not
  # "a guess".
  modeledScopedDestinationsByLane =
    let
      candidates =
        if builtins.isList (containerModel.canonicalRoutes or null) then
          containerModel.canonicalRoutes
        else if builtins.isList (containerModel.routes or null) then
          containerModel.routes
        else
          [ ];
      laneRoutes = builtins.filter (
        route: builtins.isAttrs route && builtins.isString (route.lane or null)
      ) candidates;
      lanes = lib.unique (map (route: route.lane) laneRoutes);
    in
    builtins.listToAttrs (
      map (lane: {
        name = lane;
        value = map (route: { inherit (route) dst via4 via6; }) (
          builtins.filter (route: (route.lane or null) == lane) laneRoutes
        );
      }) lanes
    );
}
