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
    # A RUNTIME-SOURCED PREFIX HAS NO dst, AND CANNOT.
    #
    # A record whose prefix is read from a provider file at runtime publishes
    # `sourceFile` and no `dst` -- the prefix does not exist until the file does.
    # Requiring `dst` first made every such record a hard failure:
    #
    #   error: FS-310-HDS-010-SDS-010-SMS-120: tenantPrefixOwners record
    #   '6|source:/run/secrets/subnet-ipv6-vlan2' publishes no dst; the renderer
    #   must not slice it out of the map key
    #
    # measured 2026-12-03 evaluating nixosConfigurations.s-sigma. The model states
    # the identity (`sourceFile`); the renderer must read it, not demand a dst it
    # cannot have. The `source:`-prefixed dst form stays supported for producers
    # that publish it that way.
    else if builtins.isString sourceFile && sourceFile != "" then
      {
        inherit family owner sourceFile;
        kind = "sourceFile";
      }
    else if !(builtins.isString dst) || dst == "" then
      throw "FS-310-HDS-010-SDS-010-SMS-120: tenantPrefixOwners record '${key}' publishes no dst and no sourceFile; the renderer must not slice either out of the map key"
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
  laneAccessFor =
    name:
    let
      ifaces = builtins.attrNames (
        if
          builtins.isAttrs containerModel
          && builtins.isAttrs (containerModel.effectiveRuntimeRealization or null)
          && builtins.isAttrs (containerModel.effectiveRuntimeRealization.interfaces or null)
        then
          containerModel.effectiveRuntimeRealization.interfaces
        else
          { }
      );
      all = containerModel.effectiveRuntimeRealization.interfaces or { };
      hits = builtins.filter
        (ifName:
          let i = all.${ifName};
          in (i.runtimeIfName or i.renderedIfName or null) == name)
        ifaces;
      lane =
        if hits == [ ] then
          { }
        else
          let
            ref = all.${builtins.head hits}.backingRef or null;
          in
          if builtins.isAttrs ref && builtins.isAttrs (ref.lane or null) then ref.lane else { };
    in
    lane.access or null;

in
{
  # A TENANT PREFIX IS SCOPED TO THE INTERFACE OF ITS OWN ACCESS LANE.
  #
  # `allTenantsScope` hands every owned prefix to every interface with a policy table, so
  # a tenant's rules were attached to whichever interfaces could route it:
  #
  #   measured 2026-12-04 on the cobalt HAT, policy:
  #     `ip -4 rule | grep 10.2.30.0/24` -> `iif down-unlo` and `iif ups-cli-vpn-opa`
  #     (both `lookup 1001`); there was no `iif down-clie` rule, so the tenant's egress
  #     never reached the exit default installed in the access-clients lane's table
  #     (1004), and `ip route get 1.1.1.1 from 10.2.30.100` stayed unreachable.
  #
  # The interface's lane names the access it carries, so the prefix belongs there. An
  # interface whose lane names no access keeps the previous behaviour.
  forInterface =
    interfaceName:
    let
      tableId = policyTableForRenderedName interfaceName;
      sourceKind = sourceKindForRenderedName interfaceName;
      ownAccess = laneAccessFor interfaceName;
    in

    if ownAccess != null then
      scopeForAccess ownAccess
    else if tableId != null then
      allTenantsScope
    else if sourceKind == "p2p" then
      allTenantsScope
    else
      {
        staticPrefixes = [ ];
        sourceFiles = [ ];
      };
}
