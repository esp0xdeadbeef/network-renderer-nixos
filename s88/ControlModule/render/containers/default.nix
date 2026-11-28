{
  lib,
  canonicalRoutes,
  canonicalForwarding ? { },

  canonicalSites ? { },

  canonicalRuntimeTargets ? { },
  pkgs ? null,
  repoPath,
  hostPlan ? null,
  cpm ? null,
  source ? { },
  debugEnabled ? false,
  containerModelsByHost ? null,
  containerModels ? null,
  deploymentContainers ? null,
  models ? null,
  ...
}:

let
  trace = import "${repoPath}/lib/trace.nix" { };

  inputs = import ./inputs.nix {
    inherit
      lib
      hostPlan
      containerModelsByHost
      containerModels
      deploymentContainers
      models
      ;
  };

  sortedNames = attrs: lib.sort builtins.lessThan (builtins.attrNames attrs);

  renderModel = model: import ./mapping.nix { inherit lib model; };

  firewallArgForModel =
    renderedModel:
    import ./firewall.nix {
      inherit
        lib
        pkgs
        cpm
        source
        renderedModel
        canonicalSites
        ;
      uplinks = inputs.uplinks;
    };

  alarmModelForRenderedModel =
    renderedModel: firewallArg:
    import ./alarms.nix {
      inherit
        lib
        cpm
        renderedModel
        ;
      uplinks = inputs.uplinks;
      interfaceView = (firewallArg.lookup or { }).interfaceView or null;
      forwardingIntent = (firewallArg.lookup or { }).forwardingIntent or null;
      communication = (firewallArg.lookup or { }).communication or null;
      endpointMap = (firewallArg.lookup or { }).endpointMap or null;
    };

  runtimeTargetByContainer =
    let
      targets = canonicalRuntimeTargets.targets or [ ];
    in
    builtins.listToAttrs (
      builtins.concatMap (
        target:
        let
          name = (target.logicalNode or { }).name or null;
        in
        if builtins.isString name && name != "" then
          [
            {
              inherit name;
              value = target;
            }
          ]
        else
          [ ]
      ) targets
    );

  emitContainer =
    deploymentHostName: containerName: model:
    let
      renderedModel = trace.emit "containers:${deploymentHostName}:${containerName}:model" (
        renderModel (
          if runtimeTargetByContainer ? ${containerName} then

            let
              canonicalTarget = runtimeTargetByContainer.${containerName};
              existingTarget =
                if builtins.isAttrs (model.runtimeTarget or null) then model.runtimeTarget else { };

              canonicalFacts =
                if builtins.isAttrs (canonicalTarget.facts or null) then canonicalTarget.facts else { };

              canonicalSiteData = if builtins.isAttrs canonicalSites then canonicalSites else { };
              enterpriseSites =
                (canonicalSiteData.byEnterprise or { }).${canonicalTarget.enterprise or ""} or { };
              siteData = enterpriseSites.${canonicalTarget.site or ""} or { };
              siteTargets = siteData.runtimeTargets or { };
              siteTarget = siteTargets.${canonicalTarget.target or ""} or (siteTargets.${containerName} or { });
              siteFacts = if builtins.isAttrs siteTarget then siteTarget // (siteTarget.facts or { }) else { };
            in
            model
            // {
              runtimeTarget =
                existingTarget
                // canonicalFacts
                // siteFacts
                // {
                  enterprise = canonicalTarget.enterprise or null;
                  site = canonicalTarget.site or null;
                  target = canonicalTarget.target or null;
                };
            }
          else
            model
        )
      );
      firewallArg = trace.emit "containers:${deploymentHostName}:${containerName}:firewall" (
        firewallArgForModel renderedModel
      );
      alarmModel = trace.emit "containers:${deploymentHostName}:${containerName}:alarms" (
        alarmModelForRenderedModel renderedModel firewallArg
      );
    in
    trace.emit "containers:${deploymentHostName}:${containerName}:emission" (
      import ./emission.nix {
        inherit
          lib
          debugEnabled
          deploymentHostName
          containerName
          renderedModel
          firewallArg
          alarmModel
          ;
        uplinks = inputs.uplinks;
        wanUplinkName = inputs.wanUplinkName;
        inherit canonicalRoutes canonicalForwarding;
      }
    );

  renderFlatContainers =
    containerModelsFlat:
    builtins.mapAttrs (
      containerName: model:
      emitContainer (
        if model ? deploymentHostName && builtins.isString model.deploymentHostName then
          model.deploymentHostName
        else
          inputs.defaultDeploymentHostName
      ) containerName model
    ) containerModelsFlat;

  renderNestedContainers =
    nestedModels:
    lib.mapAttrs (
      deploymentHostName: deploymentHostContainers:
      builtins.mapAttrs (
        containerName: model: emitContainer deploymentHostName containerName model
      ) deploymentHostContainers
    ) nestedModels;
in

if inputs.flatModels != null then
  builtins.seq (
    if inputs.flatModels == { } && (hostPlan.selectedUnits or [ ]) != [ ] then
      builtins.trace "network-renderer-nixos: containers.nix — WARNING: renderer has ${
        toString (builtins.length (hostPlan.selectedUnits or [ ]))
      } selected units (selectedRoleNames: ${
        builtins.toJSON (hostPlan.selectedRoleNames or [ ])
      }) but container-runtime produced empty models (flatModels={}). This is expected if no deployment host roles have container.enable=true. Debug: deploymentHostRoleNames=${
        builtins.toJSON (hostPlan.deploymentHostRoleNames or [ ])
      }, hostPlan has deploymentHostRoles=${
        toString (hostPlan ? deploymentHostRoles)
      }. Returning empty containers."
    else
      null
  ) (renderFlatContainers inputs.flatModels)
else if inputs.modelsByHost != null then
  renderNestedContainers inputs.modelsByHost
else
  { }
