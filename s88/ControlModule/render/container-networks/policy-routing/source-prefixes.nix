{
  lib,
  containerModel,
  policyTableForRenderedName,
  sourceKindForRenderedName,
}:

let
  tenantPrefixOwners =
    if builtins.isAttrs (containerModel.site.tenantPrefixOwners or null) then
      containerModel.site.tenantPrefixOwners
    else
      { };

  entryFor =
    key: value:
    let
      family = value.family or null;
      dst = value.dst or null;
      owner = value.owner or null;
      sourceFile = value.sourceFile or null;
      sourceKeyed = builtins.isString dst && lib.hasPrefix "source:" dst;
    in
    if !(builtins.isString owner) || owner == "" then
      null
    else if !(builtins.isInt family) || !(family == 4 || family == 6) then
      throw "FS-310-HDS-010-SDS-010-SMS-120: tenantPrefixOwners record '${key}' publishes no address family (got ${builtins.toJSON family}); the renderer must not infer it from the map key or default it to IPv4"
    else if !(builtins.isString dst) || dst == "" then
      throw "FS-310-HDS-010-SDS-010-SMS-120: tenantPrefixOwners record '${key}' publishes no dst; the renderer must not slice it out of the map key"
    else if builtins.isString sourceFile && sourceFile != "" then
      {
        inherit family owner sourceFile;
        kind = "sourceFile";
      }
    else if sourceKeyed then
      {
        inherit family owner;
        sourceFile = lib.removePrefix "source:" dst;
        kind = "sourceFile";
      }
    else
      {
        inherit family owner;
        prefix = dst;
        kind = "static";
      };

  entries = lib.filter (entry: entry != null) (lib.mapAttrsToList entryFor tenantPrefixOwners);

  scopeForAccess =
    access:
    let
      owned = lib.filter (entry: entry.owner == access) entries;
    in
    {
      staticPrefixes = map (entry: { inherit (entry) family prefix; }) (
        lib.filter (entry: entry.kind == "static") owned
      );
      sourceFiles = map (entry: { inherit (entry) family sourceFile; }) (
        lib.filter (entry: entry.kind == "sourceFile") owned
      );
    };

  allTenantsScope = {
    staticPrefixes = map (entry: { inherit (entry) family prefix; }) (
      lib.filter (entry: entry.kind == "static") entries
    );
    sourceFiles = map (entry: { inherit (entry) family sourceFile; }) (
      lib.filter (entry: entry.kind == "sourceFile") entries
    );
  };
in
{
  forInterface =
    interfaceName:
    let
      tableId = policyTableForRenderedName interfaceName;
      sourceKind = sourceKindForRenderedName interfaceName;
    in

    if tableId != null then
      allTenantsScope
    else if sourceKind == "p2p" then
      allTenantsScope
    else
      {
        staticPrefixes = [ ];
        sourceFiles = [ ];
      };
}
