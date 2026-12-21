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
      description = "Monitor core lane ${lane} carrier for liveness diagnostics";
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

        # FS-483: carrier loss on a modeled p2p fabric link is withdrawn by the
        # liveness control plane (BFD/FRR member route withdrawal), never by
        # admin-toggling the lane.  Toggling the local lane down and up caused a
        # route flap and tore active flows; this unit only probes LOWER_UP and
        # reports state.  It leaves the interface's admin state untouched so
        # provider/carrier-down and deliberate admin-down are observed, not
        # undone, and recovery is immediate when carrier returns.
        if ip -o link show "$lane" 2>/dev/null | grep -q 'LOWER_UP'; then
          touch "$marker"
          rm -f "$fails"
          exit 0
        fi

        if [ -e "$marker" ]; then
          echo "[lane-health] $lane lost carrier after it was up; liveness/FRR withdraws member routes (lane left up)" >&2
          exit 0
        fi

        n=$(cat "$fails" 2>/dev/null || echo 0)
        n=$((n + 1))
        echo "$n" > "$fails"
        if [ "$n" -ge ${toString maxConsecutiveFailures} ]; then
          echo 0 > "$fails"
          echo "[lane-health] $lane never gained carrier in $n probes; liveness/FRR owns withdrawal (lane left up)" >&2
        else
          echo "[lane-health] $lane carrier not up yet ($n/${toString maxConsecutiveFailures}); lane still up" >&2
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
          description = "Periodic carrier probe for core lane ${lane}";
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
