let
  repoRoot = builtins.getEnv "REPO_ROOT";
  flake = builtins.getFlake ("path:" + repoRoot);
  lib = flake.inputs.nixpkgs.lib;
  system = "x86_64-linux";

  model = import (repoRoot + "/tests/nix/helpers/model-from-paths.nix") { };

  containers =
    import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/build-containers-from-paths.nix")
      {
        boxName = "s-router-hetzner-anywhere";
        inherit system;
      };

  cfg =
    (lib.nixosSystem {
      inherit system;
      modules = [ containers."c-router-policy".config ];
    }).config;

  networks = cfg.systemd.network.networks or { };
  ruleset = cfg.networking.nftables.ruleset or "";

  tableForIngress =
    networkName:
    let
      rules = (networks.${networkName} or { }).routingPolicyRules or [ ];
      matches = builtins.filter (
        rule:
        (rule.Table or null) != null
        && (rule.Table or null) != 254
        && (rule.SuppressPrefixLength or null) == null
      ) rules;
    in
    if matches == [ ] then null else (builtins.head matches).Table;

  hasRoute =
    destination: gateway: table:
    table != null
    && builtins.any (
      networkName:
      builtins.any (
        route:
        (route.Table or null) == table
        && (route.Destination or null) == destination
        && (route.Gateway or null) == gateway
      ) ((networks.${networkName} or { }).routes or [ ])
    ) (builtins.attrNames networks);

  upClientEwTable = tableForIngress "10-up-client-ew";

  modeledPath =
    dst: family:
    let
      modeled = model.routesForDst "c-router-policy" dst family;
    in
    builtins.all (
      route: hasRoute (route.dst or "") (route.gateway or route.via) (route.tableId or null)
    ) modeled;

  checks = {
    nft_allows_sitec_dns_from_east_west = lib.hasInfix "iifname \"up-client-ew\" oifname \"downstream-dmz\" meta l4proto udp udp dport { 53 } accept comment \"allow-east-west-to-sitec-dmz-dns\"" ruleset;

    route_v4_sitec_dns_from_east_west =
      (model.routesForDst "c-router-policy" "10.90.10.0/24" 4) != [ ] && modeledPath "10.90.10.0/24" 4;
    route_v6_sitec_dns_from_east_west = modeledPath "fd42:dead:cafe:10::/64" 6;
  };
in
{
  ok = builtins.all (name: checks.${name}) (builtins.attrNames checks);
  failed = builtins.filter (name: !(checks.${name})) (builtins.attrNames checks);
  inherit checks upClientEwTable;
}
