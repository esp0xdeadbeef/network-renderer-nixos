{
  lib,
  canonicalRoutes,
  canonicalForwarding ? { },

  canonicalSites ? { },

  # FS-310-HDS-040-SDS-010-SMS-101: the ordered policy rule plan the producer
  # publishes. Projected per target below and handed to the policy-routing
  # module, which maps it one-to-one into `[RoutingPolicyRule]` instead of
  # building rules -- policy is the model's, not the renderer's.
  canonicalPolicyRules ? [ ],

  # FS-310-HDS-010-SDS-010-SMS-110: the published firewall rule set, sliced per
  # target below exactly as the policy plan is.
  canonicalFirewallRules ? [ ],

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
      # THE TARGET OWN SLICE: a filter over a published collection, the same
      # operation `canonicalRoutes` gets. An absent slice stays `null`, and the
      # firewall module fails closed on it when the target needs one.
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
              [ ]
            else
              builtins.filter (
                entry: builtins.isAttrs entry && (entry.target or null) == runtimeTargetName
              ) canonicalFirewallRules;
        in
        if mine == [ ] then null else builtins.head mine;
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
      byName =
        nameOf:
        builtins.listToAttrs (
          builtins.concatMap (
            target:
            let
              name = nameOf target;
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
      # A runtime target publishes the deployment container name as `target`
      # and the model's node name as `logicalNode.name`. Key both: production
      # hosts often prefix the container name, and a lookup that only knows the
      # logical name leaves the container without its canonical target (and
      # therefore without its firewall slice). The deployment name wins on a
      # collision because it is the identity the host actually used.
    in
    byName (target: (target.logicalNode or { }).name or null)
    // byName (target: target.target or null);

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
        inherit canonicalRoutes canonicalForwarding canonicalPolicyRules canonicalFirewallRules;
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
