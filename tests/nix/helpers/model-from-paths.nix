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

  normalizeAddress =
    value:
    if !(builtins.isString value) || !(lib.hasInfix ":" value) then
      value
    else
      let
        parts = lib.splitString "/" value;
        host = builtins.head parts;
        suffix = if builtins.length parts > 1 then "/" + builtins.elemAt parts 1 else "";
        groupsOf = text: lib.filter (group: group != "") (lib.splitString ":" text);
        pad =
          group:
          let
            width = builtins.stringLength group;
          in
          if width >= 4 then
            group
          else
            builtins.concatStringsSep "" (builtins.genList (_: "0") (4 - width)) + group;
        hasDouble = lib.hasInfix "::" host;
        halves = if hasDouble then lib.splitString "::" host else [ host ];
        left = groupsOf (builtins.head halves);
        right = if hasDouble then groupsOf (builtins.elemAt halves 1) else [ ];
        zeros =
          if hasDouble then
            builtins.genList (_: "0000") (8 - builtins.length left - builtins.length right)
          else
            [ ];
        groups = if hasDouble then left ++ zeros ++ right else left;
      in
      builtins.concatStringsSep ":" (map pad groups) + suffix;

  routesForDst =
    containerName: dst: family:
    let
      wanted = normalizeAddress dst;
    in
    builtins.filter (
      route:
      normalizeAddress (route.dst or null) == wanted
      && (if family == 6 then routeDstIsV6 route else !(routeDstIsV6 route))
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
        normalizeAddress renderedRoute.dst == normalizeAddress (route.dst or null)
        && renderedRoute.table == (route.tableId or null)
        && (
          (route.gateway or route.via or null) == null
          || normalizeAddress renderedRoute.gateway == normalizeAddress (route.gateway or route.via or null)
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
    normalizeAddress
    targetFor
    routesFor
    routesForDst
    canonicalRoutesMaterialize
    ;
  inherit (flake.lib.containers) buildForBox;
  inherit (flake.lib.renderer) buildHostFromControlPlane;
}
