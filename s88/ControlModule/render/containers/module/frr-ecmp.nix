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

  expectedBfdPeers =
    if ecmpMembers != [ ] then
      lib.unique (
        map (member: member.gateway) (
          builtins.filter (member: member.livenessRequired or false) ecmpMembers
        )
      )
    else
      lib.unique (map (entry: entry.peer) fabricBfdPeers);

  waitForAddresses = ''
    for _iface in ${lib.concatStringsSep " " bfdInterfaces}; do
      while ! ip -6 -o addr show dev "$_iface" 2>/dev/null | grep 'scope global' | grep -qv tentative; do
        sleep 0.5
      done
    done
  '';

  # NixOS starts FRR through watchfrr, which launches each enabled daemon and
  # pushes that daemon's slice of frr.conf as soon as the daemon starts. Under
  # boot/scheduling load a daemon's VTY socket can lag that one-shot push, so
  # bfdd can come up without its rendered peers and every BFD-gated ECMP/route
  # stays withdrawn. Wait for the daemon sockets, re-apply the integrated
  # config, and verify every rendered BFD peer is present before the unit
  # reports started.
  reconcileFrrConfig = ''
    set -eu
    for _ in $(seq 1 120); do
      ready=1
      for daemon in mgmtd zebra staticd bfdd; do
        if [ ! -S "/run/frr/$daemon.vty" ]; then
          ready=0
        fi
      done
      if [ "$ready" = 1 ]; then
        break
      fi
      sleep 0.25
    done
    for daemon in mgmtd zebra staticd bfdd; do
      if [ ! -S "/run/frr/$daemon.vty" ]; then
        echo "s88-frr: daemon socket /run/frr/$daemon.vty did not appear" >&2
        exit 1
      fi
    done
    expected_peer_count=${toString (builtins.length expectedBfdPeers)}
    for attempt in $(seq 1 40); do
      ${pkgs.frr}/bin/vtysh -b >/dev/null 2>&1 || true
      peer_count=$(${pkgs.frr}/bin/vtysh -d bfdd -c 'show bfd peers brief' 2>/dev/null \
        | awk '$1 ~ /^[0-9]+$/ && NF >= 4 { n++ } END { print n + 0 }' || echo 0)
      if [ "$peer_count" -ge "$expected_peer_count" ]; then
        break
      fi
      if [ "$attempt" = 40 ]; then
        echo "s88-frr: expected $expected_peer_count BFD peers, bfdd reports $peer_count after config reapply" >&2
        exit 1
      fi
      sleep 0.5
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
      path = [ pkgs.iproute2 pkgs.frr pkgs.coreutils pkgs.gnugrep pkgs.gawk ];
      preStart = waitForAddresses;
      postStart = reconcileFrrConfig;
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
