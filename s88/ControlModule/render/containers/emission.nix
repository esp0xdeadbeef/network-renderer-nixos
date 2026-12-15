{
  lib,
  debugEnabled ? false,
  canonicalRoutes ? [ ],
  canonicalForwarding ? { },
  canonicalPolicyRules ? [ ],
  canonicalFirewallRules ? [ ],
  deploymentHostName,
  containerName,
  renderedModel,
  firewallArg,
  alarmModel,
  uplinks,
  wanUplinkName,
}:

let
  uniqueStrings =
    values: lib.unique (lib.filter (value: builtins.isString value && value != "") values);

  allowedDeviceFor =
    device:
    if builtins.isAttrs device && builtins.isString (device.node or null) && device.node != "" then
      {
        node = device.node;
        modifier =
          if builtins.isString (device.modifier or null) && device.modifier != "" then
            device.modifier
          else
            "rw";
      }
    else if builtins.isString device && device != "" then
      {
        node = device;
        modifier = "rw";
      }
    else
      null;

  uniqueAllowedDevices =
    values:
    builtins.attrValues (
      builtins.listToAttrs (
        map (device: {
          name = device.node;
          value = device;
        }) (lib.filter (device: device != null) (map allowedDeviceFor values))
      )
    );

  routeSourceFile =
    route:
    if builtins.isString (route.sourceFile or null) && route.sourceFile != "" then
      route.sourceFile
    else if
      builtins.isAttrs (route.delegatedPrefix or null)
      && builtins.isString (route.delegatedPrefix.sourceFile or null)
      && route.delegatedPrefix.sourceFile != ""
    then
      route.delegatedPrefix.sourceFile
    else
      "";

  runtimeRouteSourceFiles = uniqueStrings (
    lib.filter (path: lib.hasPrefix "/run/secrets/" path) (
      lib.concatLists (
        lib.mapAttrsToList (
          _ifName: iface:
          map routeSourceFile (
            if builtins.isAttrs iface && builtins.isList (iface.routes or null) then iface.routes else [ ]
          )
        ) (renderedModel.interfaces or { })
      )
    )
  );

  tenantPrefixSourceFiles =
    let
      owners =
        if builtins.isAttrs (renderedModel.site.tenantPrefixOwners or null) then
          renderedModel.site.tenantPrefixOwners
        else
          { };

      sourceFileFor =
        _key: value:
        if builtins.isString (value.sourceFile or null) && value.sourceFile != "" then
          value.sourceFile
        else if builtins.isString (value.dst or null) && lib.hasPrefix "source:" value.dst then
          lib.removePrefix "source:" value.dst
        else
          "";
    in
    uniqueStrings (lib.mapAttrsToList sourceFileFor owners);

  reservationRuntimeSourceFiles =
    let
      advertisements =
        if
          builtins.isAttrs (renderedModel.runtimeTarget or null)
          && builtins.isAttrs (renderedModel.runtimeTarget.advertisements or null)
        then
          renderedModel.runtimeTarget.advertisements
        else
          { };
      advertisementsFor =
        name: if builtins.isList (advertisements.${name} or null) then advertisements.${name} else [ ];
      sourceFileFor =
        advertisement:
        if
          builtins.isAttrs advertisement
          && builtins.isAttrs (advertisement.reservationSource or null)
          && builtins.isString (advertisement.reservationSource.sourceFile or null)
        then
          advertisement.reservationSource.sourceFile
        else
          "";
    in
    uniqueStrings (
      lib.filter (path: lib.hasPrefix "/run/secrets/" path) (
        map sourceFileFor (advertisementsFor "dhcp4" ++ advertisementsFor "dhcpv6")
      )
    );

  runtimeRouteSourceFileMounts = lib.genAttrs runtimeRouteSourceFiles (sourceFile: {
    hostPath = sourceFile;
    isReadOnly = true;
  });

  tenantPrefixSourceFileMounts = lib.genAttrs tenantPrefixSourceFiles (sourceFile: {
    hostPath = sourceFile;
    isReadOnly = true;
  });

  reservationRuntimeSourceFileMounts = lib.genAttrs reservationRuntimeSourceFiles (sourceFile: {
    hostPath = sourceFile;
    isReadOnly = true;
  });

  nonEmptyBindMounts =
    mounts:
    lib.filterAttrs (
      destination: mount:
      destination != ""
      && builtins.isAttrs mount
      && builtins.isString (mount.hostPath or null)
      && mount.hostPath != ""
    ) mounts;

  warningMessages =
    if alarmModel ? warningMessages && builtins.isList alarmModel.warningMessages then
      uniqueStrings alarmModel.warningMessages
    else
      [ ];

  alarms =
    if alarmModel ? alarms && builtins.isList alarmModel.alarms then alarmModel.alarms else [ ];

  containerConfigModule = import ./module.nix {
    inherit
      lib
      containerName
      renderedModel
      firewallArg
      alarmModel
      uplinks
      wanUplinkName
      canonicalRoutes
      canonicalForwarding
      canonicalPolicyRules
      canonicalFirewallRules
      ;
  };

  firewallSpecialArg = {
    enable = firewallArg.enable or false;
    ruleset = firewallArg.ruleset or null;
  };

  renderedVeths =
    if builtins.isAttrs (renderedModel.veths or null) then renderedModel.veths else { };
  vethInterfaces =
    builtins.mapAttrs
      (_hostVeth: veth:
        if builtins.isAttrs veth && builtins.isString (veth.interface or null) then veth.interface else null)
      renderedVeths;
in
{
  autoStart =
    if renderedModel ? autoStart && builtins.isBool renderedModel.autoStart then
      renderedModel.autoStart
    else
      true;

  timeoutStartSec = "10min";

  privateNetwork = true;

  hostBridge =
    if renderedModel ? hostBridge && builtins.isString renderedModel.hostBridge then
      renderedModel.hostBridge
    else
      null;

  bindMounts =
    nonEmptyBindMounts (
      if renderedModel ? bindMounts && builtins.isAttrs renderedModel.bindMounts then
        renderedModel.bindMounts
      else
        { }
    )
    // runtimeRouteSourceFileMounts
    // tenantPrefixSourceFileMounts
    // reservationRuntimeSourceFileMounts;

  # THE CONTAINER OPTION TAKES hostBridge, NOT THE RENDERER'S BOOKKEEPING.
  #
  # `vethsForInterfaces` emits `{ <hostVethName> = { hostBridge; interface = <modeled
  # ifName>; }; }`: the `interface` field lets the platform binding map a host veth
  # back to the modeled interface. Handing the same attrset to
  # `containers.<name>.extraVeths` fails, because that submodule defines only
  # `hostBridge`, `hostAddress` and `hostAddress6`:
  #
  #   error: The option `containers.access-clients.extraVeths.accc-cba2ds-d2a.interface`
  #   does not exist ... Did you mean ...hostBridge, ...hostAddress, ...hostAddress6?
  #
  # measured 2026-12-03 evaluating nixosConfigurations.s-sigma. Strip the renderer's
  # own field here; carry the same published mapping as renderer bookkeeping in
  # specialArgs so container-bridges can still map the actual host-side veth key
  # (for example cor-wan-eca) to its modeled interface (wan) without splitting a
  # generated name.
  extraVeths =
    builtins.mapAttrs
      (_hostVeth: veth: removeAttrs veth [ "interface" ])
      renderedVeths;

  allowedDevices = uniqueAllowedDevices (
    if renderedModel ? allowedDevices && builtins.isList renderedModel.allowedDevices then
      renderedModel.allowedDevices
    else
      [ ]
  );

  additionalCapabilities = uniqueStrings (
    [
      "CAP_NET_ADMIN"
      "CAP_NET_RAW"
    ]
    ++ (
      if
        renderedModel ? additionalCapabilities && builtins.isList renderedModel.additionalCapabilities
      then
        renderedModel.additionalCapabilities
      else
        [ ]
    )
  );

  config = containerConfigModule;

  specialArgs = {
    inherit deploymentHostName;
    s88RoleName = renderedModel.roleName or null;
    s88Firewall = firewallSpecialArg;
    s88Warnings = warningMessages;
    s88Alarms = alarms;
    unitName =
      if renderedModel ? unitName && builtins.isString renderedModel.unitName then
        renderedModel.unitName
      else
        containerName;
  }
  // lib.optionalAttrs (vethInterfaces != { }) {
    s88VethInterfaces = vethInterfaces;
  }
  // lib.optionalAttrs debugEnabled {
    s88Debug = renderedModel;
  };
}
