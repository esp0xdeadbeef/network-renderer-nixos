{
  outPath,
  lib,
  config,
  selector ? null,
  hostContext ? { },
  globalInventory ? { },
  fabricInputs ? { },
}:

let
  hostQuery = import ../../../ControlModule/lookup/host-query.nix { inherit lib; };

  hostSelector = if selector != null then selector else config.networking.hostName;

  queried = hostQuery.query {
    selector = hostSelector;
    intent = fabricInputs;
    source = globalInventory;
    file = "s88/Unit/router/lookup/default.nix";
  };

  resolvedHostContext = if hostContext != { } then hostContext else queried.hostContext;
  resolvedInventory = if globalInventory != { } then globalInventory else queried.globalInventory;
in
{
  inherit
    queried
    hostSelector
    resolvedHostContext
    resolvedInventory
    ;

  fabricInputs = queried.fabricInputs;
}
