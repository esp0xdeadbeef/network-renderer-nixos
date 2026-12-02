{
  lib,
  interfaceView ? null,
  forwardingIntent ? null,
  communicationContract ? { },
  endpointMap ? { },
  ...
}:

let
  sortedStrings =
    values:
    lib.sort builtins.lessThan (
      lib.unique (lib.filter (value: builtins.isString value && value != "") values)
    );

  # A LOCAL ADAPTER IS A PUBLISHED ROLE, NOT "NEITHER WAN NOR P2P".
  #
  # Both lists below were built from `sourceKind` negations, so every transit,
  # overlay and egress interface was a local adapter -- the exclusion rule that
  # FS-310-HDS-010-SDS-010-SMS-120 names as a defect. The model publishes
  # `roles.localAdapter` on every interface (FS-310-HDS-020-SDS-010-SMS-060); it
  # is read here, and an interface with no published roles record fails closed
  # instead of being classified by what it is not.
  roleOfEntry =
    entry: role:
    let
      iface = if builtins.isAttrs (entry.iface or null) then entry.iface else { };
      roles = iface.roles or null;
    in
    if builtins.isAttrs roles then
      (roles.${role} or false)
    else
      throw "FS-310-HDS-020-SDS-010-SMS-060: interface '${entry.name or "?"}' carries no published roles record; the renderer must not classify it from sourceKind or from its name";

  interfaceEntries =
    if interfaceView != null && builtins.isAttrs interfaceView && interfaceView ? interfaceEntries then
      interfaceView.interfaceEntries
    else
      [ ];

  wanNames =
    if interfaceView != null && builtins.isAttrs interfaceView && interfaceView ? wanNames then
      sortedStrings interfaceView.wanNames
    else
      [ ];

  sourceKindOf =
    entry:
    if entry ? sourceKind && builtins.isString entry.sourceKind then
      entry.sourceKind
    else if
      entry ? iface
      && builtins.isAttrs entry.iface
      && entry.iface ? sourceKind
      && builtins.isString entry.iface.sourceKind
    then
      entry.iface.sourceKind
    else
      null;

  p2pNames = sortedStrings (
    map (entry: entry.name) (lib.filter (entry: sourceKindOf entry == "p2p") interfaceEntries)
  );

  localAdapterNames = sortedStrings (
    map (entry: entry.name) (lib.filter (entry: roleOfEntry entry "localAdapter") interfaceEntries)
  );

  uplinkNames = if p2pNames != [ ] then p2pNames else wanNames;

  localSet = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = true;
    }) localAdapterNames
  );

  keepLocalOnly = ifNames: lib.filter (ifName: builtins.hasAttr ifName localSet) ifNames;

  relationRules = import ./access/relation-rules.nix {
    inherit
      lib
      communicationContract
      endpointMap
      keepLocalOnly
      ;
  };

  useExplicitForwarding =
    forwardingIntent != null
    && builtins.isAttrs forwardingIntent
    && (forwardingIntent.authoritativeAccessForwarding or false);

  forwardPairs =
    if useExplicitForwarding then
      forwardingIntent.accessForwardPairs or [ ]
    else
      lib.optionals (localAdapterNames != [ ] && uplinkNames != [ ]) [
        {
          "in" = localAdapterNames;
          "out" = uplinkNames;
          action = "accept";
          comment = "access-local-to-uplink";
        }
        {
          "in" = uplinkNames;
          "out" = localAdapterNames;
          action = "accept";
          comment = "access-uplink-to-local";
        }
      ];

  clampMssInterfaces =
    if useExplicitForwarding then
      forwardingIntent.accessClampMssInterfaces or [ ]
    else if p2pNames == [ ] then
      wanNames
    else
      [ ];

  mtuByName = builtins.listToAttrs (
    map
      (entry: {
        name = entry.name;
        value = entry.iface.mtu;
      })
      (
        lib.filter (
          entry: builtins.isAttrs (entry.iface or null) && builtins.isInt (entry.iface.mtu or null)
        ) interfaceEntries
      )
  );

  inputRules = [
    ''
      icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit, nd-router-advert } accept comment "allow-ipv6-nd-ra"
    ''
  ];
in
if interfaceEntries == [ ] then
  null
else
  {
    tableName = "router";
    inputPolicy = "drop";
    outputPolicy = "accept";
    forwardPolicy = "drop";
    inherit inputRules forwardPairs clampMssInterfaces;
    clampMssMtuByName = mtuByName;
    forwardRules = relationRules;
  }
