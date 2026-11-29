{
  lib,
  pkgs,
  facts,
}:

let
  nftString =
    value: ''"${lib.replaceStrings [ ''\'' "\\" ''"'' ] [ ''\\'' "\\\\" ''\"'' ] (toString value)}"'';

  inherit (facts)
    listen4
    listen6
    ingressInterfaceNames
    forwarder4
    forwarder6
    registeredUpstreams4
    registeredUpstreams6
    dnsEgressSources4
    dnsEgressSources6
    dnsServiceForwardEgressRules
    dnsEgressPolicy
    strictEgress
    ;

  sourceMatch =
    rule:
    let
      source = rule.source;
    in
    if (source.family or 4) == 6 then "ip6 saddr ${source.prefix}" else "ip saddr ${source.prefix}";

  dnsServiceForwardEgressRulesDeclarative = lib.concatMap (rule: [
    "iifname ${nftString rule.inInterface} oifname ${nftString rule.outInterface} ${sourceMatch rule} udp dport 53 accept comment \"allow-dns-service-forward-egress\""
    "iifname ${nftString rule.inInterface} oifname ${nftString rule.outInterface} ${sourceMatch rule} tcp dport 53 accept comment \"allow-dns-service-forward-egress\""
  ]) dnsServiceForwardEgressRules;

  listenerAccepts =
    (map (addr: "ip daddr ${addr} udp dport 53 accept comment \"allow-dns-service\"") listen4)
    ++ (map (addr: "ip daddr ${addr} tcp dport 53 accept comment \"allow-dns-service\"") listen4)
    ++ (map (addr: "ip6 daddr ${addr} udp dport 53 accept comment \"allow-dns-service\"") listen6)
    ++ (map (addr: "ip6 daddr ${addr} tcp dport 53 accept comment \"allow-dns-service\"") listen6);

  denyDirectEgress = lib.concatMap (ifName: [
    "iifname ${nftString ifName} udp dport 53 drop comment \"deny-direct-dns-egress\""
    "iifname ${nftString ifName} tcp dport 53 drop comment \"deny-direct-dns-egress\""
  ]) ingressInterfaceNames;

  forwarderAccepts =
    (lib.concatMap (
      source:
      lib.concatMap (fwd: [
        "ip saddr ${source} ip daddr ${fwd} udp dport 53 accept comment \"allow-dns-service-egress\""
        "ip saddr ${source} ip daddr ${fwd} tcp dport 53 accept comment \"allow-dns-service-egress\""
      ]) forwarder4
    ) dnsEgressSources4)
    ++ (lib.concatMap (
      source:
      lib.concatMap (fwd: [
        "ip6 saddr ${source} ip6 daddr ${fwd} udp dport 53 accept comment \"allow-dns-service-egress\""
        "ip6 saddr ${source} ip6 daddr ${fwd} tcp dport 53 accept comment \"allow-dns-service-egress\""
      ]) forwarder6
    ) dnsEgressSources6);

  registeredUpstreamAccepts =
    (lib.optionals (registeredUpstreams4 != [ ]) (
      lib.concatMap (source: [
        "ip saddr ${source} ip daddr @s88_dns_upstream4 udp dport 53 accept comment \"allow-dns-service-egress-registered\""
        "ip saddr ${source} ip daddr @s88_dns_upstream4 tcp dport 53 accept comment \"allow-dns-service-egress-registered\""
      ]) dnsEgressSources4
    ))
    ++ (lib.optionals (registeredUpstreams6 != [ ]) (
      lib.concatMap (source: [
        "ip6 saddr ${source} ip6 daddr @s88_dns_upstream6 udp dport 53 accept comment \"allow-dns-service-egress-registered\""
        "ip6 saddr ${source} ip6 daddr @s88_dns_upstream6 tcp dport 53 accept comment \"allow-dns-service-egress-registered\""
      ]) dnsEgressSources6
    ));

  strictEgressDefaultDrops =
    if strictEgress then
      (lib.concatMap (source: [
        "ip saddr ${source} udp dport 53 drop comment \"deny-dns-service-egress-default\""
        "ip saddr ${source} tcp dport 53 drop comment \"deny-dns-service-egress-default\""
      ]) dnsEgressSources4)
      ++ (lib.concatMap (source: [
        "ip6 saddr ${source} udp dport 53 drop comment \"deny-dns-service-egress-default\""
        "ip6 saddr ${source} tcp dport 53 drop comment \"deny-dns-service-egress-default\""
      ]) dnsEgressSources6)
    else
      [ ];

  registeredUpstreamSetDeclarations =
    (lib.optional (registeredUpstreams4 != [ ]) "set s88_dns_upstream4 { type ipv4_addr; }")
    ++ (lib.optional (registeredUpstreams6 != [ ]) "set s88_dns_upstream6 { type ipv6_addr; }");

  chainBody =
    rules:
    if rules == [ ] then "policy accept;" else "policy accept;\n" + lib.concatStringsSep "\n" rules;
in
{

  inputRules = listenerAccepts;

  forwardRules = denyDirectEgress ++ dnsServiceForwardEgressRulesDeclarative;

  outputRules = forwarderAccepts ++ registeredUpstreamAccepts ++ strictEgressDefaultDrops;

  setsFragment =
    if registeredUpstreamSetDeclarations == [ ] then
      ""
    else
      "table inet router {\n" + lib.concatStringsSep "\n" registeredUpstreamSetDeclarations + "\n}\n";

  dynamicScript =
    let
      mark = if dnsEgressPolicy == null then null else toString dnsEgressPolicy.firewallMark;
    in
    lib.optionalString (mark != null) ''
      if ${pkgs.nftables}/bin/nft list table inet s88_dns_egress >/dev/null 2>&1; then
        ${pkgs.nftables}/bin/nft delete table inet s88_dns_egress
      fi
      ${pkgs.nftables}/bin/nft add table inet s88_dns_egress
      ${pkgs.nftables}/bin/nft 'add chain inet s88_dns_egress output { type route hook output priority mangle; policy accept; }'
      ${pkgs.nftables}/bin/nft add rule inet s88_dns_egress output meta skuid "unbound" udp dport 53 meta mark set ${mark} comment "select-modeled-dns-egress"
      ${pkgs.nftables}/bin/nft add rule inet s88_dns_egress output meta skuid "unbound" tcp dport 53 meta mark set ${mark} comment "select-modeled-dns-egress"
    '';
}
