{
  boxName ? builtins.getEnv "BOX_NAME",
  selector ? builtins.getEnv "SELECTOR",
  intentPath ? builtins.getEnv "INTENT_PATH",
  inventoryPath ? builtins.getEnv "INVENTORY_PATH",
  system ? "x86_64-linux",
  defaults ? { },
  disabled ? { },
  ...
}:

let
  model = import ./model-from-paths.nix {
    inherit
      selector
      intentPath
      inventoryPath
      system
      ;
  };
in
model.buildForBox {
  inherit
    boxName
    selector
    system
    defaults
    disabled
    ;
  cpm = model.cpm;
  canonicalCollections = model.canonical;
}
