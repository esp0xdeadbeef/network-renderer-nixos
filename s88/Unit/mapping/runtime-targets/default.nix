{ lib }:

let
  runtimeContext = import ../../lookup/runtime-context.nix { inherit lib; };
  interfaces = import ./interfaces.nix { inherit lib; };

  sortedAttrNames = attrs: lib.sort builtins.lessThan (builtins.attrNames attrs);

  normalizedRuntimeTargetForUnit =
    {
      cpm,
      unitName,
      file ? "s88/Unit/mapping/runtime-targets.nix",
    }:
    let
      runtimeTarget = runtimeContext.runtimeTargetForUnit {
        inherit cpm unitName file;
      };
      normalizedInterfaces = interfaces.normalizedInterfacesForUnit {
        inherit cpm unitName file;
      };

      modelPolicyRoutingSources = interfaces.policyRoutingSources {
        inherit runtimeTarget unitName;
      };
      modelNetworkBehavior = interfaces.networkBehavior {
        inherit runtimeTarget unitName;
      };
      # THE PREFIXES AN INGRESS SELECTS ARE A NAMED CANONICAL FACT.
      #
      # The control plane publishes `policyRoutingSourcePrefixes` beside
      # `policyRoutingSources` (network-control-plane-model 3d7b742): family +
      # prefix (or a provider source file) per rendered interface. This mapping
      # carries it through unchanged; it does not compute it. When the bundle does
      # not carry it the mapping fails closed, because the alternative is the
      # renderer deciding an interface's source scope -- which is what the old
      # `scopeForAccess`/`allTenantsScope` chain in source-prefixes.nix did.
      # THE RENDERER EMITS NOTHING FOR A FACT THE MODEL DOES NOT PUBLISH.
      #
      # This carried the field through and threw when it was absent. Absence is a
      # legitimate state (an older producer, or a target with no source-scoped
      # ingress): the mapping passes an empty set and the consumer emits no
      # source-scoped rule. It never substitutes another interface's scope.
      modelPolicyRoutingSourcePrefixes =
        if builtins.isAttrs (runtimeTarget.policyRoutingSourcePrefixes or null) then
          runtimeTarget.policyRoutingSourcePrefixes
        else
          { };
      _modelPublishesFacts = [
        modelPolicyRoutingSources
        modelNetworkBehavior
        modelPolicyRoutingSourcePrefixes
      ];
    in
    builtins.deepSeq _modelPublishesFacts (
      runtimeTarget
      // {
        interfaces = normalizedInterfaces;
        inherit modelPolicyRoutingSources modelNetworkBehavior;
        policyRoutingSources = modelPolicyRoutingSources;
        policyRoutingSourcePrefixes = modelPolicyRoutingSourcePrefixes;
        networkBehavior = modelNetworkBehavior;
        loopback = interfaces.emittedLoopbackForUnit {
          inherit cpm unitName file;
        };
      }
    );

  normalizedRuntimeTargets =
    {
      cpm,
      file ? "s88/Unit/mapping/runtime-targets.nix",
    }:
    let
      targets = runtimeContext.runtimeTargets cpm;
    in
    builtins.listToAttrs (
      map (unitName: {
        name = unitName;
        value = normalizedRuntimeTargetForUnit {
          inherit cpm unitName file;
        };
      }) (sortedAttrNames targets)
    );
in
interfaces
// {
  inherit
    normalizedRuntimeTargetForUnit
    normalizedRuntimeTargets
    ;
}
