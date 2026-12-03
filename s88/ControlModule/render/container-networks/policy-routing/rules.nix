{
  lib,
  renderedInterfaceNames,
  isSelector,
  isUpstreamSelector,
  isDownstreamSelectorPolicyInterface,
  isUpstreamSelectorPolicyInterface,
}:

interfaceName: tableId: tableRulePriority: mainSuppressPriority: sourceIfNames: sourcePrefixes: destinationPrefixes:
let
  ingressInterfaces = lib.unique (
    map (name: renderedInterfaceNames.${name} or name) (
      if sourceIfNames == [ ] then [ ] else sourceIfNames
    )
  );
  # A LANE RULE MUST NOT CAPTURE THE LANE TABLE'S DEFAULT.
  #
  # The rule selects the lane's table for traffic entering on its interface. That
  # table carries the lane's destinations *and*, on an uplink lane, a default toward
  # the core. Without the suppression, a packet with no specific route in the table
  # takes that default instead of falling through:
  #
  #   measured 2026-12-03 on the cobalt HAT, upstream-selector:
  #     rule 1001: from all iif p2p-cor-ups-sel lookup 1001   (this rule)
  #     table 1001: default via 10.1.0.16 dev p2p-cor-ups-sel
  #   -> the core resolver's reply (src 10.1.1.8, dst 10.1.0.40) was sent back to the
  #      core (nft counters: oif p2p-cor-ups-sel = 1, oif ppusaacug = 0) and
  #      `dig @10.1.1.8` from the policy timed out. Adding
  #      `ip rule add iif p2p-cor-ups-sel lookup main priority 1000` at runtime made
  #      the same dig answer NOERROR with A 1.1.1.1.
  #
  # `SuppressPrefixLength = 0` gives exactly that: specific routes in the lane table
  # still apply, its default does not, and the lookup continues to main. The
  # neighboring `mainFallbackRuleFor` already uses the same mechanism.
  tableRuleFor = incomingInterface: {
    Family = "both";
    IncomingInterface = incomingInterface;
    Priority = tableRulePriority;
    Table = tableId;
    SuppressPrefixLength = 0;
  };
  mainFallbackRuleFor = incomingInterface: {
    Family = "both";
    IncomingInterface = incomingInterface;
    Priority = mainSuppressPriority;
    Table = 254;
    SuppressPrefixLength = 0;
  };
  scoped = sourcePrefixes != [ ];
  destinationScoped = destinationPrefixes != [ ];
  scopeRule =
    prefix: rule:
    rule
    // {
      Family = if (prefix.family or 4) == 6 then "ipv6" else "ipv4";
      From = prefix.prefix;
    };
  destinationScopeRule =
    prefix: rule:
    rule
    // {
      Family = if (prefix.family or 4) == 6 then "ipv6" else "ipv4";
      To = prefix.prefix;
    };
  rulesForIngress =
    incomingInterface:
    let
      tableRule = tableRuleFor incomingInterface;
      mainFallbackRule = mainFallbackRuleFor incomingInterface;
    in
    [
      tableRule
      mainFallbackRule
    ];
  unscopedRules = lib.concatMap rulesForIngress ingressInterfaces;
in
if sourceIfNames == [ ] then
  [ ]
else if destinationScoped then
  lib.concatMap (prefix: map (destinationScopeRule prefix) unscopedRules) destinationPrefixes
else if scoped then
  lib.concatMap (
    prefix: (map (scopeRule prefix) unscopedRules) ++ (map (destinationScopeRule prefix) unscopedRules)
  ) sourcePrefixes
else
  unscopedRules
