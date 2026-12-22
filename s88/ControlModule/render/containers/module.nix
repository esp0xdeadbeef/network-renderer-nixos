{
  lib,
  containerName,
  renderedModel,
  canonicalRoutes ? [ ],
  canonicalForwarding ? { },
  # FS-310: the produced policy plan, sliced per target
  # in container-networks.nix and mapped, never rebuilt.
  canonicalPolicyRules ? [ ],
  canonicalFirewallRules ? [ ],
  firewallArg,
  alarmModel,
  uplinks,
  wanUplinkName,
}:

{
  lib,
  pkgs,
  ...
}:

let
  base = import ./module/base.nix {
    inherit
      lib
      pkgs
      containerName
      renderedModel
      alarmModel
      ;
  };

  containerNetworkRender = import ../container-networks.nix {
    inherit
      lib
      uplinks
      wanUplinkName
      canonicalRoutes
      canonicalForwarding
      canonicalPolicyRules
      ;
    containerModel = renderedModel;
    forwardingIntent =
      (firewallArg.lookup or { }).forwardingIntent or firewallArg.forwardingIntent or null;
    firewallRuleset = firewallArg.ruleset or null;
  };

  # FS-110/FS-315: a container can attach more than one veth to the same host
  # bridge (the clients-vpn onyx/opal policy uplinks share one modeled transit
  # bridge). With Linux's default ARP flux, an ARP request for one interface's
  # address can be answered on another interface of the same L2 segment, so
  # traffic then arrives on the wrong ingress lane and the selector pins every
  # flow to one exit. Per-interface ARP isolation keeps replies/announcements
  # on the interface that owns the address; the rendered ingress rules can
  # then select the intended onyx/opal lane while both members stay in use.
  renderedVeths =
    if builtins.isAttrs (renderedModel.veths or null) then builtins.attrValues renderedModel.veths else [ ];
  arpIsolationInterfaces = lib.unique (
    builtins.filter (
      name:
      builtins.isString name
      && name != ""
      && builtins.match "^[A-Za-z0-9_-]+$" name != null
    ) (
      map (
        veth:
        let
          logical =
            if builtins.isAttrs veth && builtins.isString (veth.interface or null) then
              veth.interface
            else
              null;
        in
        if logical == null then null else containerNetworkRender.renderedInterfaceNames.${logical} or logical
      ) renderedVeths
    )
  );

  interfaceRenames = import ./module/interface-renames.nix {
    inherit lib pkgs renderedModel;
  };

  networkManager = import ./module/network-manager.nix {
    inherit lib pkgs renderedModel;
  };

  delegatedRoutes = import ./module/delegated-routes.nix {
    inherit lib pkgs;
    dynamicDelegatedRoutes = containerNetworkRender.dynamicDelegatedRoutes or [ ];
  };

  staticProviderRoutes = import ./module/static-provider-routes.nix {
    inherit lib pkgs;
    staticProviderRoutes = containerNetworkRender.staticProviderRoutes or [ ];
    staticProviderPolicyRules = containerNetworkRender.staticProviderPolicyRules or [ ];
  };

  dynamicForwarding = import ./module/dynamic-forwarding.nix {
    inherit lib pkgs;
    dynamicSourceForwardRules = containerNetworkRender.dynamicSourceForwardRules or [ ];
    tableName = containerNetworkRender.firewallTableName or "router";
  };

  dynamicDestinationForwarding = import ./module/dynamic-destination-forwarding.nix {
    inherit lib pkgs;
    dynamicDestinationForwardRules = containerNetworkRender.dynamicDestinationForwardRules or [ ];
    tableName = containerNetworkRender.firewallTableName or "router";
  };

  dynamicPolicyRules = import ./module/dynamic-policy-rules.nix {
    inherit lib pkgs;
    dynamicPolicySourceRules = containerNetworkRender.dynamicPolicySourceRules or [ ];
  };

  edgeServices =
    if renderedModel.enableEdgeServices or false then
      import ../../access/render/default.nix {
        inherit lib pkgs;
        containerModel = renderedModel;
      }
    else
      { };

  dnsServices = import ./dns-services.nix {
    inherit lib pkgs renderedModel;
    forwardingIntent =
      (firewallArg.lookup or { }).forwardingIntent or firewallArg.forwardingIntent or { };
  };
  mdnsServices = import ./mdns-services.nix { inherit lib pkgs renderedModel; };
  bgpServices = import ./bgp-services.nix { inherit lib renderedModel; };
  pppoeServices = import ./module/pppoe.nix {
    inherit
      lib
      pkgs
      renderedModel
      uplinks
      wanUplinkName
      ;
  };
  noClientIdDhcp = import ./module/no-clientid-dhcp.nix {
    inherit
      lib
      pkgs
      renderedModel
      uplinks
      wanUplinkName
      ;

    policyDefaultTables = containerNetworkRender.leaseDefaultTables or { };
  };
  linkInit = import ./module/link-init.nix {
    inherit lib pkgs renderedModel;
  };
  upstreamLaneHealth = import ./module/upstream-lane-health.nix {
    inherit lib pkgs;
    coreLaneInterfaces = containerNetworkRender.coreLaneInterfaces or [ ];
    renderedInterfaceNames = containerNetworkRender.renderedInterfaceNames or { };
  };
  frrEcmp = import ./module/frr-ecmp.nix {
    inherit
      lib
      pkgs
      containerName
      containerNetworkRender
      ;
  };
in
{
  imports = base.imports;

  config = lib.mkMerge [
    base.commonRouterConfig
    {
      networking.hostName = base.resolvedHostName;
      systemd.network.netdevs = containerNetworkRender.netdevs or { };
      systemd.network.networks = containerNetworkRender.networks;
      warnings = base.warningMessages;
    }
    networkManager.config
    delegatedRoutes.config
    staticProviderRoutes.config
    dynamicForwarding.config
    dynamicDestinationForwarding.config
    dynamicPolicyRules.config
    (lib.optionalAttrs ((containerNetworkRender.ipv6AcceptRAInterfaces or [ ]) != [ ]) {
      boot.kernel.sysctl = import ./module/ipv6-ra-sysctls.nix {
        inherit lib;
        interfaces = containerNetworkRender.ipv6AcceptRAInterfaces or [ ];
      };
    })
    (lib.optionalAttrs (arpIsolationInterfaces != [ ]) {
      boot.kernel.sysctl = lib.listToAttrs (
        lib.concatMap (
          iface:
          [
            { name = "net.ipv4.conf.${iface}.arp_ignore"; value = 1; }
            { name = "net.ipv4.conf.${iface}.arp_announce"; value = 2; }
          ]
        ) arpIsolationInterfaces
      );
    })
    (lib.optionalAttrs (containerNetworkRender.hasMultipathRoute or false) {
      boot.kernel.sysctl = {

        "net.ipv4.fib_multipath_use_neigh" = 1;
        "net.ipv4.fib_multipath_hash_policy" = 1;
        "net.ipv6.fib_multipath_hash_policy" = 1;

        "net.ipv4.neigh.default.base_reachable_time_ms" = 3000;
        "net.ipv4.neigh.default.delay_first_probe_time" = 1;
        "net.ipv4.neigh.default.gc_stale_time" = 15;
        "net.ipv6.neigh.default.base_reachable_time_ms" = 3000;
        "net.ipv6.neigh.default.delay_first_probe_time" = 1;
        "net.ipv6.neigh.default.gc_stale_time" = 15;
      };
    })
    interfaceRenames.config
    edgeServices
    (builtins.removeAttrs dnsServices [ "nftablesRuleset" ])
    mdnsServices
    bgpServices
    pppoeServices.config
    noClientIdDhcp.config
    linkInit.config
    upstreamLaneHealth.config
    frrEcmp.config
    (lib.optionalAttrs firewallArg.enable {
      networking.nftables.enable = true;

      networking.nftables.ruleset = firewallArg.ruleset;
    })
  ];
}
