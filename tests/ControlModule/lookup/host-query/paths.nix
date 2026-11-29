{ lib }:

let
  callIfFunction = value: if builtins.isFunction value then value { inherit lib; } else value;

  importMaybeFunction =
    path:
    if builtins.pathExists path then
      callIfFunction (import path)
    else
      throw "s88/ControlModule/lookup/host-query.nix: missing required input path '${builtins.toString path}'";

  loadStructuredPath =
    path:
    let
      pathString = builtins.toString path;
    in
    if !builtins.pathExists path then
      throw "s88/ControlModule/lookup/host-query.nix: missing required input path '${pathString}'"
    else if lib.hasSuffix ".json" pathString then
      builtins.fromJSON (builtins.readFile path)
    else
      callIfFunction (import path);

in
{
  inherit
    importMaybeFunction
    loadStructuredPath
    ;
}
