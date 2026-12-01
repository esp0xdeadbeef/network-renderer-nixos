{
  selector ? builtins.getEnv "SELECTOR",
  intentPath ? builtins.getEnv "INTENT_PATH",
  inventoryPath ? builtins.getEnv "INVENTORY_PATH",
  system ? "x86_64-linux",
  ...
}@args:

let
  model = import ./model-from-paths.nix {
    inherit
      selector
      intentPath
      inventoryPath
      system
      ;
    artifactIdentity = "renderer-test-build-host-artifact";
    requestScopeIdentity = "renderer-test-build-host";
  };

  hostBuild = model.buildHostFromControlPlane {
    controlPlaneOut = model.cpm;

    canonicalCollectionsInput = model.canonical;
    inherit selector system;
    containerDefaults = args.containerDefaults or { };
    disabled = args.disabled or { };
  };
in
hostBuild
// {
  inherit (model) bundle;
  canonicalCollections = model.canonical;
}
