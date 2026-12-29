{
  lib,
  repoPath,
  hostName,
  cpm,

  canonicalCollections ? { },
  source ? { },
  hostContext ? null,
  ...
}:

let
  trace = import "${repoPath}/lib/trace.nix" { };

  isa = import ../../ControlModule/alarm/isa18.nix { inherit lib; };

  renderSites =
    let

      data =
        if cpm ? model && builtins.isAttrs cpm.model then
          cpm.model.data or { }
        else if cpm ? data && builtins.isAttrs cpm.data then
          cpm.data
        else
          { };
    in
    if !builtins.isAttrs data then
      { }
    else
      builtins.mapAttrs (
        _enterprise: sites:
        if !builtins.isAttrs sites then
          { }
        else
          builtins.mapAttrs (
            _siteName: siteObj:
            if !builtins.isAttrs siteObj then
              { }
            else
              {
                ipv6 = siteObj.ipv6 or { };
                routing = siteObj.routing or { };
                transit = siteObj.transit or { };
              }
          ) sites
      ) data;

  hostPlan = trace.emit "host-network:${hostName}:host-plan" (
    import ./host-plan.nix {
      inherit repoPath;
      inherit
        lib
        hostName
        cpm
        source
        hostContext
        ;
    }
  );

  hostSystemd = trace.emit "host-network:${hostName}:systemd-host-network" (
    import ../../ControlModule/render/systemd-host-network.nix {
      inherit lib hostPlan;
      inherit repoPath;
    }
  );

  hostBridgeCarriers = import ../../ControlModule/render/host-bridge-carriers.nix { inherit lib; } {
    netdevs = hostSystemd.netdevs;
    networks = hostSystemd.networks;
  };

  containerRenderings = trace.emit "host-network:${hostName}:containers" (
    import ../../ControlModule/render/containers.nix {
      inherit repoPath;
      inherit
        lib
        hostPlan
        cpm
        canonicalCollections
        source
        ;
    }
  );

  pppoeServerContainers = trace.emit "host-network:${hostName}:pppoe-server-containers" (
    import ../../ControlModule/render/pppoe-server-containers.nix {
      inherit
        lib
        cpm
        hostName
        hostPlan
        ;
    }
  );

  pipelineAlarmModel = trace.emit "host-network:${hostName}:alarms" (isa.normalizeModel cpm);
in
{
  inherit (hostPlan)
    hostName
    deploymentHostName
    deploymentHost
    renderHostConfig
    bridgeNameMap
    bridges
    attachTargets
    localAttachTargets
    selectedUnits
    selectedRoleNames
    selectedRoles
    resolvedHostContext
    runtimeRole
    uplinks
    transitBridges
    ;

  alarms = pipelineAlarmModel.alarms;
  warnings = pipelineAlarmModel.warningMessages;

  netdevs = hostBridgeCarriers.netdevs;
  networks = hostBridgeCarriers.networks;
  containers = containerRenderings // pppoeServerContainers;
  sites = renderSites;

  debug = {
    inherit (hostPlan)
      hostName
      deploymentHostName
      runtimeRole
      selectedUnits
      uplinks
      transitBridges
      ;
    localBridgeNameMap = hostPlan.bridgeNameMap;
    localAttachTargets = hostPlan.localAttachTargets;
  };
}
