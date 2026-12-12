let
  repoRoot = builtins.getEnv "REPO_ROOT";
  mode = builtins.getEnv "MODE";
  flake = builtins.getFlake ("path:" + repoRoot);
  lib = flake.inputs.nixpkgs.lib;
  system = "x86_64-linux";
  hostName = "s-router-sms075";

  authority =
    if mode == "none" then
      { translationMode = "none"; returnBehavior = "stateful-return"; sourcePreservation = "rewritten"; }
    else if mode == "missing-mode" then
      { returnBehavior = "stateful-return"; sourcePreservation = "rewritten"; }
    else if mode == "no-authority" then
      null
    else
      { translationMode = "napt"; returnBehavior = "stateful-return"; sourcePreservation = "rewritten"; };

  relation =
    {
      action = "allow";
      id = "allow-wan-to-core-nebula";
      from = { kind = "external"; name = "wan"; };
      to = { kind = "service"; name = "core-nebula"; };
      match = [
        { proto = "udp"; dports = [ 4242 ]; }
        { proto = "tcp"; dports = [ 4242 ]; }
      ];
    }
    // (if authority == null then { } else { publicIngressTupleAuthority = authority; });

  site = {
    runtimeTargets = { };
    endpointAssignment = { };
    policy.endpointBindings.services.core-nebula.providers = [ "isp-a" ];
    communicationContract.relations = [ relation ];
    services = [
      {
        name = "core-nebula";
        providerEndpoints = [ { name = "core-nebula"; ipv4 = [ "192.168.3.10" ]; } ];
      }
    ];
  };

  cpm = rec {
    control_plane_model = {
      meta.traceId = "FS-310-HDS-020-SDS-010-SMS-075-integrated";
      deployment.hosts.${hostName} = { uplinks = { }; };
      render.hosts.${hostName}.deploymentHost = hostName;
      realization.nodes = { };
      data.esp.site-a = site;
    };
    deploymentHosts = control_plane_model.deployment.hosts;
    realization = control_plane_model.realization;
    render = control_plane_model.render;
  };

  runtimeFacts = {
    publicIngress =
      {
        bridgeInterface = "ppp0";
        snatSourceCidr4 = "192.168.3.0/24";
      }
      // (
        if mode == "runtime" || mode == "no-authority" then
          {
            runtimeForwards = [
              {
                publicIPv4 = "203.0.113.10";
                targetIPv4 = "192.168.3.10";
                protocols = [ "udp" "tcp" ];
                inputDports = [ 4242 ];
                protectServiceDports = false;
                comment = "fs310-sms075-runtime";
              }
            ];
          }
        else if mode == "dynamic" then
          {
            services.esp.site-a.core-nebula = {
              publicIPv4SecretPath = "/run/secrets/public-ingress";
              gateway4 = "192.168.3.1";
              routeDestination4 = "192.168.3.10/32";
            };
          }
        else
          {
            services.esp.site-a.core-nebula = {
              publicIPv4 = "203.0.113.10";
              gateway4 = "192.168.3.1";
              routeDestination4 = "192.168.3.10/32";
            };
          }
      );
  };

  canonicalCollections = {
    canonicalSites.byEnterprise.esp.site-a = site;
    canonicalRoutes = [ ];
    canonicalForwarding = { };
    canonicalRuntimeTargets = { };
  };

  module = flake.lib.renderer.hostModule {
    inherit lib system cpm runtimeFacts canonicalCollections hostName;
    selectorFile = "tests/FS-310-HDS-020-SDS-010-SMS-075.sh";
  };

  evaluated = lib.nixosSystem {
    inherit system;
    modules = [ module ];
  };

  ruleset = evaluated.config.networking.nftables.ruleset;

  targetRoute =
    let
      rows = ((evaluated.config.systemd.network.networks."30-ppp0" or { }).routes or [ ]);
    in
    builtins.any
      (route: (route.Destination or null) == "192.168.3.10/32" && (route.Gateway or null) == "192.168.3.1")
      rows;

  naptChecks = {
    udpDnat = lib.hasInfix "ip daddr 203.0.113.10 meta l4proto udp udp dport 4242 dnat to 192.168.3.10" ruleset;
    tcpDnat = lib.hasInfix "ip daddr 203.0.113.10 meta l4proto tcp tcp dport 4242 dnat to 192.168.3.10" ruleset;
    targetAcceptUdp = lib.hasInfix "ip daddr 192.168.3.10 meta l4proto udp udp dport 4242 accept" ruleset;
    targetAcceptTcp = lib.hasInfix "ip daddr 192.168.3.10 meta l4proto tcp tcp dport 4242 accept" ruleset;
    statefulReturn = lib.hasInfix "ct status dnat masquerade" ruleset;
    exactTargetRoute = targetRoute;
    noBroadInterfacePairAccept = !(lib.hasInfix "iifname \"ppp0\" oifname \"ppp0\" accept" ruleset);
  };

  runtimeChecks = {
    udpDnat = lib.hasInfix "ip daddr 203.0.113.10 meta l4proto udp udp dport 4242 dnat to 192.168.3.10" ruleset;
    tcpDnat = lib.hasInfix "ip daddr 203.0.113.10 meta l4proto tcp tcp dport 4242 dnat to 192.168.3.10" ruleset;
    targetAcceptUdp = lib.hasInfix "ip daddr 192.168.3.10 meta l4proto udp udp dport 4242 accept" ruleset;
    targetAcceptTcp = lib.hasInfix "ip daddr 192.168.3.10 meta l4proto tcp tcp dport 4242 accept" ruleset;
    noBroadInterfacePairAccept = !(lib.hasInfix "iifname \"ppp0\" oifname \"ppp0\" accept" ruleset);
  };

  checks =
    if mode == "service" then naptChecks
    else if mode == "runtime" then runtimeChecks
    else if mode == "none" then {
      noDnat = !(lib.hasInfix "dnat to" ruleset);
      noTupleSnat = !(lib.hasInfix "ct status dnat masquerade" ruleset);
      targetStillReachable = lib.hasInfix "ip daddr 192.168.3.10 meta l4proto udp udp dport 4242 accept" ruleset;
    }
    else if mode == "dynamic" then {
      dynamicSet = lib.hasInfix "set s88_public_service_esp_site_a_core_nebula" ruleset;
      noPublicLiteral = !(lib.hasInfix "203.0.113.10" ruleset);
      udpDnat = lib.hasInfix "ip daddr @s88_public_service_esp_site_a_core_nebula meta l4proto udp udp dport 4242 dnat to 192.168.3.10" ruleset;
    }
    else { };

  all = builtins.all (value: value) (builtins.attrValues checks);
in
{
  ok = if all then true else builtins.trace ("failed checks: " + builtins.toJSON checks) false;
  inherit ruleset;
}
