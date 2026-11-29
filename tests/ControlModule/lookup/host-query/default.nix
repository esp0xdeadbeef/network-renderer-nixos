{ lib }:

let
  pathLookup = import ./paths.nix { inherit lib; };
  sourceLookup = import ./source.nix { inherit lib; };

  query =
    {
      selector ? null,
      hostname ? null,
      intent ? null,
      source ? null,
      file ? "s88/ControlModule/lookup/host-query.nix",
    }:
    let
      effectiveSelector =
        if selector != null then
          selector
        else if hostname != null then
          hostname
        else
          throw "${file}: query requires either selector or hostname";

      fabricInputs = if intent != null then intent else { };

      resolvedSource = if source != null then source else { };
    in
    {
      inherit fabricInputs;
      globalInventory = resolvedSource;
      hostContext = sourceLookup.hostContextForSelector {
        selector = effectiveSelector;
        intent = fabricInputs;
        source = resolvedSource;
        inherit file;
      };
    };

in
pathLookup
// sourceLookup
// {
  inherit
    query
    ;
}
