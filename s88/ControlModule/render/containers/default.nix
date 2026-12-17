{
  lib,
  canonicalRoutes,
  canonicalForwarding ? { },

  canonicalSites ? { },

  canonicalPolicyRules ? [ ],

  canonicalFirewallRules ? [ ],

  canonicalRuntimeTargets ? { },
  canonicalOverlays ? { },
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
    containerName: renderedModel:
    import ./firewall.nix {
      inherit
        lib
        pkgs
        cpm
        source
        renderedModel
        canonicalSites
        canonicalOverlays
        ;
      runtimeTargetName = containerName;
      uplinks = inputs.uplinks;

      canonicalFirewallRules =
        let
          runtimeTargetName =
            if
              builtins.isAttrs (renderedModel.runtimeTarget or null)
              && builtins.isString (renderedModel.runtimeTarget.target or null)
            then
              renderedModel.runtimeTarget.target
            else
              null;
          mine =
            if runtimeTargetName == null then
              null
            else if builtins.isAttrs canonicalFirewallRules then
              canonicalFirewallRules.${runtimeTargetName} or null
            else
              let
                matches = builtins.filter (
                  entry: builtins.isAttrs entry && (entry.target or null) == runtimeTargetName
                ) canonicalFirewallRules;
              in
              if matches == [ ] then
                null
              else if builtins.length matches == 1 then
                builtins.head matches
              else
                throw ''
                  FS-310-HDS-010-SDS-010-SMS-120: canonical firewall rules publish ${toString (builtins.length matches)} entries for runtime target '${runtimeTargetName}'.
                    The renderer must not choose one by list order; the producer must publish one unambiguous record per target.
                '';
        in
        mine;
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

              requireNamed =
                name:
                if builtins.hasAttr name canonicalTarget then
                  canonicalTarget.${name}
                else
                  throw ''
                    FS-267-HDS-010-SDS-010-SMS-010: canonical runtime target '${containerName}' publishes no '${name}'.
                      The producer must publish this as a named field; a renderer may not
                      infer it, and the whole-node `facts` blob that used to hide the gap
                      is no longer published.
                  '';
              canonicalSiteData = if builtins.isAttrs canonicalSites then canonicalSites else { };
              enterpriseSites =
                (canonicalSiteData.byEnterprise or { }).${canonicalTarget.enterprise or ""} or { };
              siteData = enterpriseSites.${canonicalTarget.site or ""} or { };
              siteTargets = siteData.runtimeTargets or { };
              siteTarget = siteTargets.${canonicalTarget.target or ""} or (siteTargets.${containerName} or { });
            in
            model
            // {
              runtimeTarget =
                existingTarget
                // siteTarget
                // {
                  inherit (canonicalTarget) enterprise site target;
                  roles = requireNamed "roles";
                  interfaces = requireNamed "interfaces";
                  advertisedRoutes = canonicalTarget.advertisedRoutes or [ ];
                  natIntent = canonicalTarget.natIntent or { };
                  forwardingIntent = canonicalTarget.forwardingIntent or { };
                };
            }
          else
            model
        )
      );
      firewallArg = trace.emit "containers:${deploymentHostName}:${containerName}:firewall" (
        firewallArgForModel containerName renderedModel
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
        inherit
          canonicalRoutes
          canonicalForwarding
          canonicalPolicyRules
          canonicalFirewallRules
          ;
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
