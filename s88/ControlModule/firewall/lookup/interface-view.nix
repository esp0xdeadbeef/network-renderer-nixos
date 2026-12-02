{
  lib,
  interfaces ? { },
  wanIfs ? [ ],
  lanIfs ? [ ],
}:

let
  sortedAttrNames = attrs: lib.sort builtins.lessThan (builtins.attrNames attrs);

  asStringList =
    value:
    if value == null then
      [ ]
    else if builtins.isString value then
      [ value ]
    else if builtins.isList value then
      lib.filter builtins.isString value
    else
      [ ];

  interfaceEntries = lib.filter (entry: entry != null) (
    map (
      ifName:
      let
        iface = interfaces.${ifName};

        actualName =
          if
            iface ? containerInterfaceName
            && builtins.isString iface.containerInterfaceName
            && iface.containerInterfaceName != ""
          then
            iface.containerInterfaceName
          else if
            iface ? interfaceName && builtins.isString iface.interfaceName && iface.interfaceName != ""
          then
            iface.interfaceName
          else if
            iface ? hostInterfaceName
            && builtins.isString iface.hostInterfaceName
            && iface.hostInterfaceName != ""
          then
            iface.hostInterfaceName
          else if
            iface ? renderedIfName && builtins.isString iface.renderedIfName && iface.renderedIfName != ""
          then
            iface.renderedIfName
          else if iface ? ifName && builtins.isString iface.ifName && iface.ifName != "" then
            iface.ifName
          else
            null;
      in
      if actualName == null then
        null
      else
        {
          key = ifName;
          name = actualName;
          sourceKind = iface.sourceKind or null;
          assignedUplinkName = iface.assignedUplinkName or null;
          iface = iface;

          explicit =
            let
              publisherExplicit = if builtins.isAttrs (iface.explicit or null) then iface.explicit else { };
              publisherRoles = if builtins.isAttrs (iface.roles or null) then iface.roles else { };
              pick =
                explicitName: roleName: default:
                if builtins.isBool (publisherExplicit.${explicitName} or null) then
                  publisherExplicit.${explicitName}
                else if builtins.isBool (publisherRoles.${roleName} or null) then
                  publisherRoles.${roleName}
                else
                  default;
            in
            {
              explicitLocalAdapter = pick "explicitLocalAdapter" "localAdapter" null;
              explicitUplink = pick "explicitUplink" "uplink" null;
              explicitTransit = pick "explicitTransit" "transit" null;
              explicitWan = pick "explicitWan" "wan" null;
              explicitNatEnabled = pick "explicitNatEnabled" "natEnabled" null;
              explicitClampMss = pick "explicitClampMss" "clampMss" null;
              explicitExitEligible =
                if builtins.isBool (publisherExplicit.explicitExitEligible or null) then
                  publisherExplicit.explicitExitEligible
                else
                  null;
            };
        }
    ) (sortedAttrNames interfaces)
  );

  interfaceMap = builtins.listToAttrs (
    map (entry: {
      name = entry.name;
      value = entry;
    }) interfaceEntries
  );

  explicitWanNames = lib.filter (name: builtins.hasAttr name interfaceMap) (asStringList wanIfs);

  interfaceRole =
    entry: field:
    let
      iface = if builtins.isAttrs (entry.iface or null) then entry.iface else { };
      roles = if builtins.isAttrs (iface.roles or null) then iface.roles else { };
      value = roles.${field} or null;
    in
    if builtins.isBool value then value else null;

  discoveredWanNames = map (entry: entry.name) (
    lib.filter (entry: interfaceRole entry "wan" == true) interfaceEntries
  );

  resolvedWanNames = lib.unique (explicitWanNames ++ discoveredWanNames);

  explicitLanNames = lib.filter (
    name: builtins.hasAttr name interfaceMap && !(builtins.elem name resolvedWanNames)
  ) (asStringList lanIfs);

  discoveredLanNames = map (entry: entry.name) (
    lib.filter (entry: interfaceRole entry "localAdapter" == true) interfaceEntries
  );

  resolvedLanNames = lib.unique (explicitLanNames ++ discoveredLanNames);

  unclassifiedNames = map (entry: entry.name) (
    lib.filter (
      entry:
      !(builtins.elem entry.name resolvedWanNames)
      && !(builtins.elem entry.name resolvedLanNames)
      && interfaceRole entry "wan" == null
      && interfaceRole entry "localAdapter" == null
      && interfaceRole entry "transit" == null
      && interfaceRole entry "uplink" == null
    ) interfaceEntries
  );

  _failOnUnclassified =
    if unclassifiedNames == [ ] then
      null
    else
      throw "FS-310-HDS-010-SDS-010-SMS-120: interface(s) ${builtins.concatStringsSep ", " unclassifiedNames} are neither selected by the caller (wanIfs/lanIfs) nor published with a roles.<role> fact; the canonical bundle must publish the interface role and the renderer must not classify it from sourceKind or from its name";
in
{
  inherit
    interfaceEntries
    interfaceMap
    ;

  wanNames = builtins.seq _failOnUnclassified resolvedWanNames;
  lanNames = resolvedLanNames;

  wanEntries = map (name: interfaceMap.${name}) resolvedWanNames;
  lanEntries = map (name: interfaceMap.${name}) resolvedLanNames;
}
