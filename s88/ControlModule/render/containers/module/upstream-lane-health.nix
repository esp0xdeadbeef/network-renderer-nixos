{
  lib,
  pkgs,
  coreLaneInterfaces,
  renderedInterfaceNames,
}:

let
  lanes = map (name: renderedInterfaceNames.${name}) coreLaneInterfaces;

  sanitize = value: lib.replaceStrings [ "/" ":" "." "@" ] [ "-" "-" "-" "-" ] value;

  maxConsecutiveFailures = 8;

  serviceFor = lane: {
    name = "s88-lane-health-${sanitize lane}";
    value = {
      description = "Gate core lane ${lane} when its egress fails";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-pre.target" ];
      path = [
        pkgs.coreutils
        pkgs.iproute2
      ];
      serviceConfig = {
        Type = "oneshot";
      };
      script = ''
        set -euo pipefail
        lane=${lib.escapeShellArg lane}
        marker=/run/s88-lane-health-${sanitize lane}.was-up
        fails=/run/s88-lane-health-${sanitize lane}.fails
        if ! ip link show "$lane" >/dev/null 2>&1; then
          exit 0
        fi

        # The lane is a modeled p2p fabric link.  Probe its carrier/LOWER_UP
        # state, not ICMP echo to the peer address: the peer core's modeled
        # input firewall drops echo requests (it admits only the relation-authorized
        # traffic), so a peer ping fails even while the lane is healthy and the
        # timer would gate every working VPN lane down after maxConsecutiveFailures
        # (~2 minutes).  A peer whose provider health check withdraws its lane
        # administratively down turns off carrier on this veth pair, which this
        # observes without inventing a firewall allowance.
        ip link set "$lane" up 2>/dev/null || true
        if ip -o link show "$lane" 2>/dev/null | grep -q 'LOWER_UP'; then
          touch "$marker"
          rm -f "$fails"
          exit 0
        fi

        if [ -e "$marker" ]; then
          ip link set "$lane" down 2>/dev/null || true
          rm -f "$marker"
          echo 0 > "$fails"
          echo "[lane-health] $lane lost carrier after it was up; gated the lane" >&2
        else
          n=$(cat "$fails" 2>/dev/null || echo 0)
          n=$((n + 1))
          echo "$n" > "$fails"
          if [ "$n" -ge ${toString maxConsecutiveFailures} ]; then
            ip link set "$lane" down 2>/dev/null || true
            echo 0 > "$fails"
            echo "[lane-health] $lane never gained carrier in $n probes; gated the lane" >&2
          else
            echo "[lane-health] $lane carrier not up yet ($n/${toString maxConsecutiveFailures}); lane still up" >&2
          fi
        fi
      '';
    };
  };
in
{
  config = lib.mkIf (lanes != [ ]) {
    systemd.services = builtins.listToAttrs (map serviceFor lanes);
    systemd.timers = lib.listToAttrs (
      map (lane: {
        name = "s88-lane-health-${sanitize lane}";
        value = {
          description = "Periodic egress probe for core lane ${lane}";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "20s";
            OnUnitActiveSec = "15s";
            AccuracySec = "2s";
            Unit = "s88-lane-health-${sanitize lane}.service";
          };
        };
      }) lanes
    );
  };
}
