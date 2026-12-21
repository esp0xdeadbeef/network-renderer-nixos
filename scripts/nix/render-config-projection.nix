{ config }:

let
  containers = builtins.mapAttrs (
    _name: container:
    let
      containerConfig = container.config or { };
    in
    {
      interfaces = container.interfaces or [ ];
      hostBridge = container.hostBridge or null;
      extraVeths = container.extraVeths or { };
      nft = containerConfig.networking.nftables.ruleset or null;
      networkNames = builtins.attrNames (containerConfig.systemd.network.networks or { });
      netdevNames = builtins.attrNames (containerConfig.systemd.network.netdevs or { });
      serviceNames = builtins.attrNames (containerConfig.systemd.services or { });
      systemdNetworkNames = builtins.attrNames (containerConfig.systemd.network.units or { });
    }
  ) (config.containers or { });
in
{
  nft = config.networking.nftables.ruleset or null;
  networkNames = builtins.attrNames (config.systemd.network.networks or { });
  netdevNames = builtins.attrNames (config.systemd.network.netdevs or { });
  serviceNames = builtins.attrNames (config.systemd.services or { });
  containerNames = builtins.attrNames (config.containers or { });
  containers = containers;
  warnings = config.warnings or [ ];
}
