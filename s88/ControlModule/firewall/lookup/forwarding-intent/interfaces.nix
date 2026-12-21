{ lib, interfaces }:

let
  asStringList =
    value:
    if value == null then
      [ ]
    else if builtins.isList value then
      lib.filter builtins.isString value
    else if builtins.isString value then
      [ value ]
    else
      [ ];

  sortedStrings =
    values:
    lib.sort builtins.lessThan (
      lib.unique (lib.filter (value: builtins.isString value && value != "") values)
    );

  actualNameForInterface =
    ifName: iface:
    if builtins.isString (iface.containerInterfaceName or null) && iface.containerInterfaceName != "" then
      iface.containerInterfaceName
    else if builtins.isString (iface.interfaceName or null) && iface.interfaceName != "" then
      iface.interfaceName
    else if builtins.isString (iface.hostInterfaceName or null) && iface.hostInterfaceName != "" then
      iface.hostInterfaceName
    else if builtins.isString (iface.renderedIfName or null) && iface.renderedIfName != "" then
      iface.renderedIfName
    else if builtins.isString (iface.ifName or null) && iface.ifName != "" then
      iface.ifName
    else
      ifName;

  entryFor =
    ifName:
    let
      iface = interfaces.${ifName};
      actualName = actualNameForInterface ifName iface;
      backingRef =
        if builtins.isAttrs (iface.backingRef or null) then iface.backingRef else { };
      backingRefIdTail =
        if builtins.isString (backingRef.id or null) then
          let
            parts = lib.splitString "::" backingRef.id;
          in
          if builtins.length parts == 0 then null else builtins.elemAt parts (builtins.length parts - 1)
        else
          null;
      connectivity = if builtins.isAttrs (iface.connectivity or null) then iface.connectivity else { };
    in
    {
      key = ifName;
      name = actualName;
      inherit iface;
      refs = sortedStrings (
        [
          ifName
          actualName
          (iface.renderedIfName or null)
          (iface.interfaceName or null)
          (iface.containerInterfaceName or null)
          (iface.hostInterfaceName or null)
          (iface.ifName or null)
          (iface.realizationPortName or null)
          (iface.sourceInterface or null)
          (connectivity.upstream or null)
          (backingRef.name or null)
          backingRefIdTail
          (backingRef.kind or null)
        ]
        ++ asStringList (iface.interfaceAliases or [ ])
      );
      identityNames = sortedStrings [
        ifName
        actualName
        (iface.renderedIfName or null)
        (iface.runtimeIfName or null)
        (iface.interfaceName or null)
        (iface.containerInterfaceName or null)
        (iface.hostInterfaceName or null)
        (iface.realizationPortName or null)
      ];
    };

  interfaceEntries = map entryFor (sortedStrings (builtins.attrNames interfaces));

  namesForInterfaceToken =
    token:
    sortedStrings (
      map (entry: entry.name) (lib.filter (entry: builtins.elem token entry.refs) interfaceEntries)
    );

  runtimeAdapterNameForEntry =
    entry:
    let
      adapter = entry.iface.runtimeAdapter or null;
    in
    if
      builtins.isString adapter
      && adapter != ""
      && adapter != entry.name
      && builtins.any (candidate: candidate.name == adapter) interfaceEntries
    then
      adapter
    else
      entry.name;

  resolveInterfaceTokens =
    tokens:
    let
      names = asStringList tokens;
      unresolved = sortedStrings (
        lib.filter (token: token != "" && namesForInterfaceToken token == [ ]) names
      );
    in
    if unresolved != [ ] then
      throw "FS-310: forwarding-intent interface token(s) ${
        builtins.concatStringsSep ", " (map (token: "'${token}'") unresolved)
      } name no modeled interface (${
        builtins.concatStringsSep ", " (map (entry: entry.name) interfaceEntries)
      }); the canonical bundle must name the interfaces it means"
    else
      sortedStrings (lib.concatMap (token: namesForInterfaceToken token) names);

  resolveInterfaceName =
    token:
    let
      matches = lib.unique (
        map runtimeAdapterNameForEntry (
          lib.filter (entry: builtins.elem token entry.identityNames) interfaceEntries
        )
      );
    in
    if builtins.length matches == 1 then
      builtins.head matches
    else
      throw "FS-310: canonical interface name '${token}' resolves to ${toString (builtins.length matches)} interface(s) of this target (${
        builtins.concatStringsSep ", " matches
      }); a canonical field that states one interface must name exactly one, and the renderer will not choose";
in
{
  inherit interfaceEntries resolveInterfaceTokens resolveInterfaceName;
  interfaceNames = sortedStrings (map (entry: entry.name) interfaceEntries);
}
