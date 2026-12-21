{
  lib,
  pkgs,
  containerName,
  containerNetworkRender,
}:

let
  ecmpMembers = containerNetworkRender.ecmpMembers or [ ];
  fabricBfdPeers = containerNetworkRender.fabricBfdPeers or [ ];

  hostname = containerName;

  bfdFastProfile = ''
    profile fast
     detect-multiplier 3
     receive-interval 100
     transmit-interval 100
    !
  '';

  selectorConfig =
    let
      livenessMembers = builtins.filter (member: member.livenessRequired or false) ecmpMembers;
      peers = lib.unique (map (member: member.gateway) livenessMembers);
      bfdPeers = lib.concatMapStrings (
        peer:
        let
          member = builtins.head (lib.filter (m: m.gateway == peer) livenessMembers);
        in
        ''
          peer ${peer} interface ${member.interface} local-address ${member.localAddress}
           profile fast
           no shutdown
          !
        ''
      ) peers;
      staticRoutes = lib.concatMapStrings (
        member:
        let
          family = if lib.hasInfix ":" member.destination then "ipv6" else "ip";
          bfdSuffix = if member.livenessRequired or false then " bfd" else "";
        in
        ''
          ${family} route ${member.destination} ${member.gateway} table ${builtins.toString member.table}${bfdSuffix}
        ''
      ) ecmpMembers;
    in
    ''
      frr defaults traditional
      hostname ${hostname}
      service integrated-vtysh-config
      !
      bfd
      ${bfdFastProfile}
      ${bfdPeers}
      !
      ${staticRoutes}
    '';

  coreConfig =
    let
      bfdPeers = lib.concatMapStrings (entry: ''
        peer ${entry.peer} interface ${entry.interface} local-address ${entry.localAddress}
         profile fast
         no shutdown
        !
      '') fabricBfdPeers;
    in
    ''
      frr defaults traditional
      hostname ${hostname}
      service integrated-vtysh-config
      !
      bfd
      ${bfdFastProfile}
      ${bfdPeers}
      !
    '';

  frrConfig =
    if ecmpMembers != [ ] then
      selectorConfig
    else if fabricBfdPeers != [ ] then
      coreConfig
    else
      null;

  bfdInterfaces =
    if ecmpMembers != [ ] then
      lib.unique (map (member: member.interface) ecmpMembers)
    else
      lib.unique (map (entry: entry.interface) fabricBfdPeers);

  waitForAddresses = ''
    for _iface in ${lib.concatStringsSep " " bfdInterfaces}; do
      while ! ip -6 -o addr show dev "$_iface" 2>/dev/null | grep 'scope global' | grep -qv tentative; do
        sleep 0.5
      done
    done
  '';
in
{
  config = lib.mkIf (frrConfig != null) {
    services.frr = {
      bfdd.enable = true;
      config = frrConfig;
    };
    systemd.services.frr = {
      path = [ pkgs.iproute2 ];
      preStart = waitForAddresses;
      # The renderer drives frr from the s88-frr timer (OnBootSec below) so
      # networkd has a head start and the BFD interfaces carry addresses. This
      # is a fallback, not a lock: the weakest priority (mkOptionDefault,
      # weaker than mkDefault) lets a host or operator re-add frr to
      # multi-user.target normally.
      wantedBy = lib.mkOptionDefault [ ];

      startLimitIntervalSec = lib.mkDefault 0;
    };
    systemd.timers.s88-frr = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "5s";
        Unit = "frr.service";
      };
    };
  };
}
