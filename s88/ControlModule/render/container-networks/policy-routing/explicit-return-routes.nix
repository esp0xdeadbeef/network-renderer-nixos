{
  lib,
  interfaces,
  interfaceNames,
  renderedInterfaceNames,
  addressForFamily,
  ipv4PeerFor31,
  ipv6PeerFor127,
}:

let
  isDefaultRoute =
    route:
    (route.dst or null) == "0.0.0.0/0"
    || (route.dst or null) == "::/0"
    || (route.dst or null) == "0000:0000:0000:0000:0000:0000:0000:0000/0";

  isServiceDnsReachabilityRoute =
    route:
    builtins.isAttrs route && (((route.intent or { }).kind or null) == "service-dns-reachability");
  isServiceEndpointReachabilityRoute =
    route:
    builtins.isAttrs route && (((route.intent or { }).kind or null) == "service-endpoint-reachability");
  isPolicyTableComplementRoute =
    route: builtins.isAttrs route && (((route.intent or { }).source or null) == "policy-default-lane");

  explicitDestinationsForPolicyTenant = tenantKey: [ ];
in
{
  forPolicyInterface =
    sourceIfName:
    let
      sourceIface = interfaces.${sourceIfName} or { };
      sourceRenderedName = renderedInterfaceNames.${sourceIfName};
      peer4 = ipv4PeerFor31 (addressForFamily 4 sourceIface);
      peer6 = ipv6PeerFor127 (addressForFamily 6 sourceIface);
    in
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
      ) (explicitDestinationsForPolicyTenant sourceRenderedName)
    );
}
