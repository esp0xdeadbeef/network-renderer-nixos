{
  lib,
  pkgs,
  renderedModel,
}:

let
  attrsOrEmpty = value: if builtins.isAttrs value then value else { };

  isPppoeSessionInterface =
    iface:
    let
      connectivity = attrsOrEmpty (iface.connectivity or null);
      backingRef = attrsOrEmpty (iface.backingRef or null);
      connectivityBackingRef = attrsOrEmpty (connectivity.backingRef or null);
    in
    (iface.sourceKind or null) == "pppoe-session"
    || (connectivity.sourceKind or null) == "pppoe-session"
    || (backingRef.kind or null) == "pppoe-session"
    || (connectivityBackingRef.kind or null) == "pppoe-session";

  providerDeviceRenames = map (
    iface:
    let
      device = iface.providerDevice or null;
      modelled = iface.runtimeIfName or null;
    in
    if
      (iface.sourceKind or null) == "overlay"
      && (iface.virtualAdapter or false) == true
      && builtins.isString modelled
      && modelled != ""
    then
      if !(builtins.isString device) || device == "" then
        throw ''
          FS-267-HDS-010-SDS-010-SMS-010: overlay adapter '${modelled}' has no provider device.
            interface: ${modelled}
            The bundle must carry `providerDevice` (the device the provider daemon
            creates). Without it this renderer can only wait for a name nobody
            creates -- which is how the overlay routes silently never installed.
        ''
      else if device == modelled then
        null
      else
        {
          initialInterfaceName = device;
          finalInterfaceName = modelled;
        }
    else
      null
  ) (builtins.attrValues (renderedModel.interfaces or { }));

  containerInterfaceRenames =
    lib.filter (entry: entry != null) (
      map (
        iface:
        let
          initialInterfaceName =
            if builtins.isString (iface.hostVethName or null) then iface.hostVethName else null;
          finalInterfaceName =
            if
              builtins.isString (iface.containerInterfaceName or null) && iface.containerInterfaceName != ""
            then
              iface.containerInterfaceName
            else
              null;
        in
        if
          !isPppoeSessionInterface iface
          && initialInterfaceName != null
          && finalInterfaceName != null
          && initialInterfaceName != finalInterfaceName
        then
          { inherit initialInterfaceName finalInterfaceName; }
        else
          null
      ) (builtins.attrValues (renderedModel.interfaces or { }))
    )

    ++ lib.filter (entry: entry != null) providerDeviceRenames;

  services =
    if containerInterfaceRenames == [ ] then
      { }
    else
      {
        s88-rename-interfaces = {
          description = "Rename rendered container interfaces to semantic names";
          wantedBy = [ "multi-user.target" ];
          requiredBy = [ "systemd-networkd.service" ];
          before = [
            "systemd-networkd.service"
            "multi-user.target"
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script =
            let
              renameCommands = map (rename: ''
                for _ in $(seq 1 30); do
                  if ${pkgs.iproute2}/bin/ip link show dev ${rename.finalInterfaceName} >/dev/null 2>&1; then
                    break
                  fi
                  if ${pkgs.iproute2}/bin/ip link show dev ${rename.initialInterfaceName} >/dev/null 2>&1; then
                    ${pkgs.iproute2}/bin/ip link set dev ${rename.initialInterfaceName} down || true
                    ${pkgs.iproute2}/bin/ip link set dev ${rename.initialInterfaceName} name ${rename.finalInterfaceName}
                    ${pkgs.iproute2}/bin/ip link set dev ${rename.finalInterfaceName} up || true
                    break
                  fi
                  sleep 1
                done
              '') containerInterfaceRenames;
            in
            lib.concatStringsSep "\n" renameCommands;
        };
      };
in
{
  config = lib.optionalAttrs (services != { }) {
    systemd.services = services;
  };
}
