{
  lib,
  containerModel,
  interfaces,
  renderedInterfaceNames,
  interfaceKeyForRenderedName,
  isUpstreamSelector,
  isUpstreamSelectorCoreInterface,
  addressForFamily,
  ipv4PeerFor31,
  ipv6PeerFor127,
}:

let

  # THE RETURN DESTINATIONS ARE THE MODEL'S, READ BY MODEL KEY.
  #
  # They used to come from `policy-routing/site-destinations.nix`, which mixed a
  # model read (tenant prefixes whose `owner` is this access) with a name search
  # (`stringContains "-access-<tenant>"` over runtime-target ids). 9aac961b
  # deleted that file because of the name search, and left this import dangling;
  # the dangling import is what broke the render. The model read is kept here and
  # the name search is not: a destination is a record whose `owner` is the access,
  # or a `dns.allowFrom` prefix of the target whose model key is the access.
  siteAttrs =
    if builtins.isAttrs (containerModel.site or null) then containerModel.site else { };

  tenantPrefixOwners = if builtins.isAttrs (siteAttrs.tenantPrefixOwners or null) then siteAttrs.tenantPrefixOwners else { };

  runtimeTargets =
    if builtins.isAttrs (siteAttrs.runtimeTargets or null) then siteAttrs.runtimeTargets else { };

  tenantPrefixesForAccessUnit =
    accessUnit:
    lib.concatMap (
      owner:
      if (owner.owner or null) == accessUnit && builtins.isString (owner.dst or null) then [ owner.dst ] else [ ]
    ) (builtins.attrValues tenantPrefixOwners);

  dnsAllowFromForAccessUnit =
    accessUnit:
    let
      target = runtimeTargets.${accessUnit} or null;
      dns = if builtins.isAttrs (target.services.dns or null) then target.services.dns else { };
    in
    if builtins.isList (dns.allowFrom or null) then lib.filter builtins.isString dns.allowFrom else [ ];

  returnDestinationsForAccessUnit =
    accessUnit: lib.unique (tenantPrefixesForAccessUnit accessUnit ++ dnsAllowFromForAccessUnit accessUnit);

  accessUnitForInterface =
    renderedName:
    let
      key = interfaceKeyForRenderedName renderedName;
      lane = if key == null then { } else (interfaces.${key}.backingRef or { }).lane or { };
    in
    if builtins.isAttrs lane && builtins.isString (lane.access or null) && lane.access != "" then
      lane.access
    else
      null;

  destinationsForInterface =
    renderedName:
    let
      accessUnit = accessUnitForInterface renderedName;
      ownerDestinations = if accessUnit == null then [ ] else returnDestinationsForAccessUnit accessUnit;
    in
    lib.unique ownerDestinations;

  routesForDestinationsViaInterface =
    destinations: sourceIfName:
    let
      sourceIface = interfaces.${sourceIfName} or { };
      peer4 = ipv4PeerFor31 (addressForFamily 4 sourceIface);
      peer6 = ipv6PeerFor127 (addressForFamily 6 sourceIface);
    in
    if destinations == [ ] then
      [ ]
    else
      lib.filter (route: route != null) (
        map (
          dst:
          let
            isIpv6 = builtins.isString dst && lib.hasInfix ":" dst;
            gateway = if isIpv6 then peer6 else peer4;
          in
          if gateway == null then
            null
          else if isIpv6 then
            {
              inherit dst;
              via6 = gateway;
            }
          else
            {
              inherit dst;
              via4 = gateway;
            }
        ) destinations
      );

  routesForTenantInterface =
    sourceIfName:
    let
      sourceRenderedName = renderedInterfaceNames.${sourceIfName};
    in
    routesForDestinationsViaInterface (destinationsForInterface sourceRenderedName) sourceIfName;

  routesForScopesViaInterface =
    { sourceIfName, scopes }:
    let
      sourceRenderedName = renderedInterfaceNames.${sourceIfName};
      ownUnit = accessUnitForInterface sourceRenderedName;
      destinations = lib.unique (
        lib.concatMap (
          scope:
          let
            unit = accessUnitForInterface scope;
          in
          if unit != null && unit != ownUnit then returnDestinationsForAccessUnit unit else [ ]
        ) scopes
      );
    in
    routesForDestinationsViaInterface destinations sourceIfName;
in
{
  destinationsFor = destinationsForInterface;

  forDestinationsViaInterface = routesForDestinationsViaInterface;

  forTenantInterface = routesForTenantInterface;

  forScopesViaInterface = routesForScopesViaInterface;

  forTenantOfInterfaceViaInterface =
    tenantInterfaceName: sourceIfName:
    routesForDestinationsViaInterface (destinationsForInterface tenantInterfaceName) sourceIfName;

  forUpstreamCore =
    targetName: sourceIfName:
    if !(isUpstreamSelector && isUpstreamSelectorCoreInterface targetName) then
      [ ]
    else
      routesForTenantInterface sourceIfName;
}
