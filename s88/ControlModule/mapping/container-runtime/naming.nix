{
  lib,
  lookup,
}:

let
  splitQualifiedUnitId =
    unitName:
    let
      runtimeTarget = lookup.runtimeTargetForUnit unitName;
      # THE QUALIFIED NAME IS COMPOSED FROM THE FIELDS THE MODEL PUBLISHES.
      #
      # This split the unit key on "::" and rejoined the parts with "-". The parts
      # ARE the enterprise, the site and the unit -- all published on the runtime
      # target -- so the name is built from those records instead of being recovered
      # by slicing the key (FS-310-HDS-010-SDS-010-SMS-120: an identity arrives
      # whole, and its parts are not a fact a renderer derives by splitting it).
      # A target that does not publish them fails closed here with its own name
      # rather than producing a differently-spelled deployment name.
      enterprise = runtimeTarget.enterprise or null;
      site = runtimeTarget.site or null;
      target = runtimeTarget.target or null;
      qualified =
        if builtins.all builtins.isString [
          enterprise
          site
          target
        ]
        then "${enterprise}-${site}-${target}"
        else
          throw "FS-320-HDS-020-SDS-010-SMS-020: runtime target for unit '${unitName}' does not publish enterprise/site/target; the qualified deployment name cannot be derived from the unit key";
    in
    {
      local = lookup.runtimeTargetIdForUnit unitName;
      inherit qualified;
    };

  namingUnits = lib.filter lookup.containerEnabledForUnit lookup.deploymentHostContainerNamingUnits;

  parsedNamingUnits = lib.genAttrs namingUnits splitQualifiedUnitId;

  localNameCounts = builtins.foldl' (
    acc: unitName:
    let
      local = parsedNamingUnits.${unitName}.local;
    in
    acc
    // {
      ${local} = (acc.${local} or 0) + 1;
    }
  ) { } namingUnits;

  emittedUnitNameForUnit =
    unitName:
    let
      parsed =
        if builtins.hasAttr unitName parsedNamingUnits then
          parsedNamingUnits.${unitName}
        else
          splitQualifiedUnitId unitName;
    in
    if (localNameCounts.${parsed.local} or 0) > 1 then parsed.qualified else parsed.local;

  desiredContainerBaseNameForUnit =
    unitName:
    let
      containerConfig = lookup.containerConfigForUnit unitName;
    in
    if containerConfig ? name && builtins.isString containerConfig.name then
      containerConfig.name
    else
      emittedUnitNameForUnit unitName;

  desiredContainerBaseNames = builtins.listToAttrs (
    map (unitName: {
      name = unitName;
      value = desiredContainerBaseNameForUnit unitName;
    }) namingUnits
  );

  desiredContainerBaseCounts = builtins.foldl' (
    acc: unitName:
    let
      baseName = desiredContainerBaseNames.${unitName};
    in
    acc
    // {
      ${baseName} = (acc.${baseName} or 0) + 1;
    }
  ) { } namingUnits;

  candidateContainerNames = builtins.listToAttrs (
    map (
      unitName:
      let
        baseName = desiredContainerBaseNames.${unitName};
      in
      {
        name = unitName;
        value =
          if desiredContainerBaseCounts.${baseName} == 1 then
            baseName
          else
            "${baseName}-${builtins.substring 0 6 (builtins.hashString "sha256" unitName)}";
      }
    ) namingUnits
  );

  candidateContainerNameValues = map (unitName: candidateContainerNames.${unitName}) namingUnits;

  validateUniqueContainerNames =
    if
      builtins.length (lib.unique candidateContainerNameValues)
      == builtins.length candidateContainerNameValues
    then
      true
    else
      throw ''
        s88/CM/network/mapping/container-runtime.nix: candidate container names are not unique

        candidateContainerNames:
        ${builtins.toJSON candidateContainerNames}
      '';

  containerNameForUnit =
    unitName:
    if builtins.hasAttr unitName candidateContainerNames then
      builtins.seq validateUniqueContainerNames candidateContainerNames.${unitName}
    else
      throw ''
        s88/CM/network/mapping/container-runtime.nix: missing candidate container name for unit '${unitName}'

        namingUnits:
        ${builtins.toJSON namingUnits}
      '';

  emittedRuntimeUnitNames = map emittedUnitNameForUnit namingUnits;

  validateUniqueEmittedRuntimeUnitNames =
    if
      builtins.length emittedRuntimeUnitNames == builtins.length (lib.unique emittedRuntimeUnitNames)
    then
      true
    else
      throw ''
        s88/CM/network/mapping/container-runtime.nix: emitted runtime unit names are not unique

        namingUnits:
        ${builtins.toJSON namingUnits}

        emittedRuntimeUnitNames:
        ${builtins.toJSON emittedRuntimeUnitNames}
      '';
in
{
  inherit
    namingUnits
    parsedNamingUnits
    emittedUnitNameForUnit
    containerNameForUnit
    validateUniqueContainerNames
    validateUniqueEmittedRuntimeUnitNames
    ;
}
