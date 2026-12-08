{
  lib,
  interfaces,
  util,
}:

let
  inherit (util) sortedAttrNames interfaceNameFor;

  attrsOrEmpty = value: if builtins.isAttrs value then value else { };

  interfaceNames = sortedAttrNames interfaces;

  renderedInterfaceNames = builtins.listToAttrs (
    map (ifName: {
      name = ifName;
      value = interfaceNameFor interfaces.${ifName};
    }) interfaceNames
  );

  # THE MODEL'S OWN NAME FOR THE INTERFACE IS A LOOKUP KEY TOO.
  #
  # `renderedIfName` is the name the MODEL publishes for the interface. It is a
  # desired runtime name, not necessarily the one the target carries: FS-320
  # gives the renderer the deterministic valid runtime name when the platform
  # cannot carry the desired one, so an interface wanting `clients` (a name
  # radvd's grammar cannot address) is realized as `clie`. A canonical
  # collection that names an interface in the model's vocabulary -- the policy
  # plan's `iif` does exactly that -- must still resolve to the modelled
  # interface it names, so both name spaces are matched here.
  interfaceKeyForRenderedName =
    name:
    let
      # AN EXACT KEY, AN EXACT RENDERED NAME OR AN EXACT MODEL NAME, AND
      # EXACTLY ONE INTERFACE.
      #
      # The answer was the first match of `ifName == name || rendered == name`.
      # A logical name that equals another interface's rendered name makes both
      # branches true for different interfaces, and `builtins.head` then answered
      # with whichever came first in attribute order -- a fact the model never
      # stated, chosen by sorting. Ambiguity now answers nothing (null), which is
      # the same closed answer as "no match": FS-310-HDS-010-SDS-010-SMS-120.
      exact = lib.filter (ifName: ifName == name) interfaceNames;
      rendered = lib.filter (ifName: renderedInterfaceNames.${ifName} == name) interfaceNames;
      modelRendered = lib.filter (
        ifName:
        let
          desiredName = (attrsOrEmpty (interfaces.${ifName} or null)).renderedIfName or null;
        in
        builtins.isString desiredName && desiredName == name
      ) interfaceNames;
      matches = lib.unique (exact ++ rendered ++ modelRendered);
    in
    if builtins.length matches == 1 then builtins.head matches else null;

  backingRefForInterface =
    iface:
    if iface ? backingRef && builtins.isAttrs iface.backingRef then
      iface.backingRef
    else if
      iface ? connectivity
      && builtins.isAttrs iface.connectivity
      && iface.connectivity ? backingRef
      && builtins.isAttrs iface.connectivity.backingRef
    then
      iface.connectivity.backingRef
    else
      { };

  uplinkNamesForRenderedName =
    name:
    let
      ifName = interfaceKeyForRenderedName name;
      iface = if ifName == null then { } else interfaces.${ifName} or { };
      backingRef = backingRefForInterface iface;
      lane = backingRef.lane or { };
      explicitUplinks =
        if builtins.isList (backingRef.uplinks or null) then
          lib.filter builtins.isString backingRef.uplinks
        else
          [ ];
      laneUplinks =
        if builtins.isAttrs lane && builtins.isList (lane.uplinks or null) then
          lib.filter builtins.isString lane.uplinks
        else
          [ ];
    in
    lib.unique (explicitUplinks ++ laneUplinks);

  # THE MODEL'S LANE TABLE WINS OVER THE INTERFACE'S OWN ALLOCATION SLOT.
  #
  # An access-facing lane on a selector allocates its own slot (1001..1008) while the
  # lane's exit table -- the one whose default is installed -- is the policy-facing
  # lane's (1009..1016). The model publishes both; the rule must select the lane's
  # table or tenant traffic lands in a table with no default:
  #
  #   measured 2026-12-04 on the cobalt HAT, downstream-selector:
  #     alloc 1001, lane.tableId 1009
  #     rule `from 10.2.30.0/24 iif pacds lookup 1001`  (table 1001 has no default)
  #     defaults live in 1009..1016
  #   -> the tenant SYN from the access stopped at the selector.
  #
  # The allocation remains the fallback for an interface whose lane names no table.
  policyTableForRenderedName =
    name:
    let
      ifName = interfaceKeyForRenderedName name;
      iface = if ifName == null then { } else interfaces.${ifName} or { };
      backingRef = iface.backingRef or null;
      lane = if builtins.isAttrs backingRef && builtins.isAttrs (backingRef.lane or null) then backingRef.lane else { };
      laneTable = if builtins.isInt (lane.tableId or null) then lane.tableId else null;
      allocation = iface.policyRoutingAllocation or null;
      allocationTable =
        if builtins.isAttrs allocation && builtins.isInt (allocation.tableId or null) then
          allocation.tableId
        else
          null;
    in
    # A LANE THAT DECLARES NO POLICY SCOPE GETS NO RULE.
    #
    # The model publishes `policyRouting = "none"` (with a reason) for a lane that has
    # no exit default -- e.g. an access-edge lane on a selector, whose exit lives on the
    # policy-facing lane. Emitting a rule for it sends traffic into a table that has no
    # default:
    #
    #   measured 2026-12-04 on the cobalt HAT, downstream-selector:
    #     bundle lane: tableId=1009, policyRouting="none", reason="no-exit-default"
    #     rendered:    `from 10.2.30.0/24 iif pacds lookup 1001`   (the allocation)
    #   -> the tenant SYN from the access stopped at the selector.
    #
    # A `null` table makes every caller skip the rule; the interface keeps its routes.
    if (lane.policyRouting or null) == "none" then
      null
    else if laneTable != null then
      laneTable
    else
      allocationTable;

  sourceKindForRenderedName =
    name:
    let
      ifName = interfaceKeyForRenderedName name;
      iface = if ifName == null then { } else interfaces.${ifName} or { };
    in
    iface.sourceKind or null;
in
{
  inherit
    interfaces
    interfaceNames
    renderedInterfaceNames
    interfaceKeyForRenderedName
    policyTableForRenderedName
    sourceKindForRenderedName
    ;

  upstreamLanesMatch =
    targetName: sourceName:
    let
      targetUplinks = uplinkNamesForRenderedName targetName;
      sourceUplinks = uplinkNamesForRenderedName sourceName;
    in
    lib.any (uplink: builtins.elem uplink sourceUplinks) targetUplinks;
}
