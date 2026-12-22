{
  lib,
  pkgs,
  renderedModel,
}:

let
  networkManagerWanInterfaces =
    if
      renderedModel ? networkManagerWanInterfaces
      && builtins.isList renderedModel.networkManagerWanInterfaces
    then
      lib.filter builtins.isString renderedModel.networkManagerWanInterfaces
    else
      [ ];

  interfaceNameFor =
    iface:
    if builtins.isString (iface.containerInterfaceName or null) then
      iface.containerInterfaceName
    else if builtins.isString (iface.renderedIfName or null) then
      iface.renderedIfName
    else if builtins.isString (iface.hostInterfaceName or null) then
      iface.hostInterfaceName
    else if builtins.isString (iface.interfaceName or null) then
      iface.interfaceName
    else if builtins.isString (iface.ifName or null) then
      iface.ifName
    else
      null;

  networkdManagedInterfaces =
    lib.filter
      (
        interfaceName:
        builtins.isString interfaceName
        && interfaceName != ""
        && !(builtins.elem interfaceName networkManagerWanInterfaces)
      )
      (
        lib.unique (
          lib.concatLists (
            map (iface: [
              (iface.containerInterfaceName or null)
              (iface.renderedIfName or null)
              (iface.runtimeIfName or null)
              (iface.hostInterfaceName or null)
              (iface.interfaceName or null)
              (iface.ifName or null)
            ]) (builtins.attrValues (renderedModel.renderedInterfaces or renderedModel.interfaces or { }))
          )
        )
      );

  renderedInterfaces = renderedModel.renderedInterfaces or renderedModel.interfaces or { };

  # FS-483: NetworkManager is enabled in provider-runtime containers by the
  # WireGuard renderer (and by container profiles).  A painted p2p fabric
  # interface is owned by systemd-networkd/FRR; NetworkManager must never
  # adopt it, because its failed DHCP activation flushes the addresses the
  # liveness/ECMP control plane depends on.  The provider contract's LAN name
  # can be a logical/model name, so mark every realized p2p interface here by
  # its rendered container name rather than trusting only one contract field.
  p2pNetworkdInterfaces = lib.unique (
    lib.filter (name: builtins.isString name && name != "")
      (map
        (iface: if (iface.sourceKind or null) == "p2p" then interfaceNameFor iface else null)
        (builtins.attrValues renderedInterfaces))
  );

  unmanagedInterfaces = lib.unique (
    p2pNetworkdInterfaces
    ++ (if networkManagerWanInterfaces != [ ] then networkdManagedInterfaces else [ ])
  );

  connections = builtins.listToAttrs (
    map (interfaceName: {
      name = "NetworkManager/system-connections/s88-${interfaceName}.nmconnection";
      value = {
        mode = "0600";
        text = ''
          [connection]
          id=s88-${interfaceName}
          type=ethernet
          interface-name=${interfaceName}
          autoconnect=true

          [ethernet]

          [ipv4]
          method=auto

          [ipv6]
          method=auto
        '';
      };
    }) networkManagerWanInterfaces
  );

  activationServices = builtins.listToAttrs (
    map (interfaceName: {
      name = "s88-networkmanager-${interfaceName}";
      value = {
        description = "Activate NetworkManager WAN profile on ${interfaceName}";
        wantedBy = [ "multi-user.target" ];
        after = [ "NetworkManager.service" ];
        wants = [ "NetworkManager.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [ pkgs.networkmanager ];
        script = ''
          nmcli connection reload
          nmcli connection up s88-${interfaceName} ifname ${interfaceName}
        '';
      };
    }) networkManagerWanInterfaces
  );
in
{
  config =
    lib.optionalAttrs (networkManagerWanInterfaces != [ ]) {
      networking.networkmanager.enable = lib.mkForce true;
      environment.etc = connections;
      systemd.services = activationServices;
    }
    // lib.optionalAttrs (unmanagedInterfaces != [ ]) {
      networking.networkmanager.unmanaged = map (
        interfaceName: "interface-name:${interfaceName}"
      ) unmanagedInterfaces;
    };
}
