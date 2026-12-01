{
  selector ? builtins.getEnv "SELECTOR",
  intentPath ? builtins.getEnv "INTENT_PATH",
  inventoryPath ? builtins.getEnv "INVENTORY_PATH",
  system ? "x86_64-linux",
  artifactIdentity ? "renderer-test-artifact",
  requestScopeIdentity ? "renderer-test-build-containers",
  rootLockIdentity ? "renderer-test-flake-lock",
}:

let
  repoRoot = builtins.getEnv "REPO_ROOT";
  flake = builtins.getFlake ("path:" + repoRoot);
  lib = flake.inputs.nixpkgs.lib;

  cpmFlake = flake.inputs.network-control-plane-model;
  realizationModel = flake.inputs.network-realization-model;

  compileFromPaths = args: cpmFlake.lib.${system}.compileAndBuildFromPaths args;

  cpm = compileFromPaths {
    inputPath = intentPath;
    inherit inventoryPath;
    validateForwardingModel = false;
    validateRuntimeModel = false;
  };

  realizeCanonical =
    {
      cpmOut ? cpm,
      identity ? requestScopeIdentity,
    }:
    import ./realize.nix {
      inherit realizationModel artifactIdentity rootLockIdentity;
      cpm = cpmOut;
      inherit identity;
    };

  bundle = realizeCanonical { };
  canonical = bundle.canonical or { };
  canonicalRoutes = canonical.canonicalRoutes or [ ];
  runtimeTargets = (canonical.canonicalRuntimeTargets or { }).targets or [ ];

  targetFor =
    containerName:
    let
      hits = builtins.filter (
        target: ((target.logicalNode or { }).name or null) == containerName
      ) runtimeTargets;
    in
    if builtins.length hits == 1 then
      (builtins.head hits).target
    else
      throw "tests/nix/helpers/model-from-paths.nix: expected exactly one runtime target for container '${containerName}', found ${toString (builtins.length hits)}";

  routesFor =
    containerName:
    builtins.filter (route: (route.target or null) == targetFor containerName) canonicalRoutes;

  routeDstIsV6 = route: lib.hasInfix ":" (route.dst or "");

  routesForDst =
    containerName: dst: family:
    builtins.filter (
      route:
      (route.dst or null) == dst && (if family == 6 then routeDstIsV6 route else !(routeDstIsV6 route))
    ) (routesFor containerName);

  canonicalRoutesMaterialize =
    containerName: networks:
    let
      rendered = builtins.concatMap (
        networkName:
        map (route: {
          dst = route.destination or route.Destination or null;
          gateway = route.gateway or route.Gateway or null;
          table = route.table or route.Table or null;
        }) (networks.${networkName}.routes or [ ])
      ) (builtins.attrNames networks);
      modeled = routesFor containerName;
    in
    builtins.all (
      route:
      builtins.any (
        renderedRoute:
        renderedRoute.dst == (route.dst or null)
        && renderedRoute.table == (route.tableId or null)
        && (
          (route.gateway or route.via or null) == null
          || renderedRoute.gateway == (route.gateway or route.via or null)
        )
      ) rendered
    ) modeled;
in
{
  inherit
    flake
    lib
    cpm
    bundle
    canonical
    canonicalRoutes
    runtimeTargets
    cpmFlake
    realizationModel
    ;
  inherit
    compileFromPaths
    realizeCanonical
    targetFor
    routesFor
    routesForDst
    canonicalRoutesMaterialize
    ;
  inherit (flake.lib.containers) buildForBox;
  inherit (flake.lib.renderer) buildHostFromControlPlane;
}
