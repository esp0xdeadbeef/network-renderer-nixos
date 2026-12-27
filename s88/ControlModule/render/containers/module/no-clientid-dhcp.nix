{
  lib,
  pkgs,
  renderedModel,
  uplinks ? { },
  wanUplinkName ? null,

  policyDefaultTables ? { },
}:

let
  interfaces =
    if builtins.isAttrs (renderedModel.interfaces or null) then renderedModel.interfaces else { };
  attrsOrEmpty = value: if builtins.isAttrs value then value else { };

  ifaceNameFor =
    logicalName:
    let
      iface = interfaces.${logicalName} or { };
    in
    if
      builtins.isString (iface.containerInterfaceName or null) && iface.containerInterfaceName != ""
    then
      iface.containerInterfaceName
    else if builtins.isString (iface.hostInterfaceName or null) && iface.hostInterfaceName != "" then
      iface.hostInterfaceName
    else
      logicalName;

  assignedUplinkFor =
    logicalName:
    let
      iface = attrsOrEmpty (interfaces.${logicalName} or null);
    in
    if
      builtins.isString (iface.assignedUplinkName or null)
      && builtins.hasAttr iface.assignedUplinkName uplinks
    then
      uplinks.${iface.assignedUplinkName}
    else if
      (iface.sourceKind or null) == "wan"
      && builtins.isString wanUplinkName
      && builtins.hasAttr wanUplinkName uplinks
    then
      uplinks.${wanUplinkName}
    else
      { };

  dhcpClientFor =
    logicalName:
    let
      uplink = assignedUplinkFor logicalName;
      ipv4 = attrsOrEmpty (uplink.ipv4 or null);
    in
    ipv4.dhcpClient or "systemd";

  services =
    if builtins.isAttrs (renderedModel.services or null) then renderedModel.services else { };
  dnsService = if builtins.isAttrs (services.dns or null) then services.dns else { };
  dnsFile =
    let value = dnsService.dnsFile or null;
    in if builtins.isString value && value != "" then value else null;

  dhcpOptionsFor =
    logicalName:
    let
      uplink = assignedUplinkFor logicalName;
      ipv4 = attrsOrEmpty (uplink.ipv4 or null);
      options = if builtins.isList (ipv4.dhcpOptions or null) then ipv4.dhcpOptions else [ ];
    in
    if (ipv4.usePeerDns or false) == true && !(builtins.elem "dns" options) then
      options ++ [ "dns" ]
    else
      options;

  policyTablesFor =
    logicalName:
    let
      rendered = ifaceNameFor logicalName;
      tables = policyDefaultTables.${rendered} or policyDefaultTables.${logicalName} or [ ];
    in
    if builtins.isList tables then
      builtins.filter (t: builtins.isInt t && t > 0 && t != 254) tables
    else
      [ ];

  nonSystemdWan = builtins.filter (
    logicalName:
    (interfaces.${logicalName}.sourceKind or null) == "wan" && (dhcpClientFor logicalName) != "systemd"
  ) (builtins.attrNames interfaces);

  sanitizeName = value: builtins.replaceStrings [ "/" ":" "." "@" ] [ "-" "-" "-" "-" ] value;

  serviceFor =
    logicalName:
    let
      ifaceName = ifaceNameFor logicalName;
      client = dhcpClientFor logicalName;
      ipv4 = attrsOrEmpty ((assignedUplinkFor logicalName).ipv4 or null);
      usePeerDns = (ipv4.usePeerDns or false) == true;
      peerDnsFile = if usePeerDns then dnsFile else null;
      _peerDnsValidation =
        if usePeerDns && !(builtins.isString dnsFile) then
          throw "network-renderer-nixos DHCP DNS: peer-advertised DNS requires services.dns.dnsFile to name the runtime source path"
        else if usePeerDns && client != "udhcpc" then
          throw "network-renderer-nixos DHCP DNS: peer-advertised DNS is only realized for udhcpc, not '${client}'"
        else
          true;
      unit = "s88-udhcpc-${sanitizeName logicalName}";
      policyTables = policyTablesFor logicalName;
      udhcpcScript = pkgs.writeShellScript "s88-udhcpc-script" ''
        set -euo pipefail
        case "$1" in
          bound|renew)
            if [ -n "''${ip:-}" ]; then
              ip addr add "''${ip}/''${subnet:-24}" dev "$interface" 2>/dev/null || true
            fi
            if [ -n "''${router:-}" ]; then
              ip route add default via "''${router%% *}" dev "$interface" 2>/dev/null || true
              ${lib.concatMapStringsSep "\n" (table: ''






                ip route replace table ${toString table} default \
                  via "''${router%% *}" dev "$interface" 2>/dev/null || true
              '') policyTables}
            fi
            if [ -n "''${dns:-}" ]; then
              : > /run/wan-dns.conf
              for d in $dns; do
                echo "nameserver $d" >> /run/wan-dns.conf
              done
              ${lib.optionalString (peerDnsFile != null) ''
                target=${lib.escapeShellArg peerDnsFile}
                tmp="$target.tmp"
                ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$target")"
                {
                  sep=""
                  seen=" "
                  for d in $dns; do
                    case "$seen" in *" $d "*) continue ;; esac
                    seen="$seen$d "
                    printf '%s%s' "$sep" "$d"
                    sep=","
                  done
                  printf '\n'
                } > "$tmp"
                ${pkgs.coreutils}/bin/mv "$tmp" "$target"
                ${pkgs.systemd}/bin/systemctl --no-block restart dns-provider-forwarders.service || true
              ''}
            fi
            ;;
          deconfig)
            : > /run/wan-dns.conf
            ;;
        esac
        exit 0
      '';
      exec =
        if client == "udhcpc" then
          "${pkgs.busybox}/bin/udhcpc -C -R ${
            lib.concatMapStringsSep " " (opt: "-O ${opt}") (dhcpOptionsFor logicalName)
          } -s ${udhcpcScript} -i ${lib.escapeShellArg ifaceName} -f"
        else if client == "dhcpcd" then
          "${pkgs.dhcpcd}/bin/dhcpcd -4 --noclientid ${lib.escapeShellArg ifaceName}"
        else
          throw "invalid ipv4.dhcpClient '${client}' for ${logicalName}; expected udhcpc or dhcpcd";
    in
    {
      name = unit;
      value = builtins.seq _peerDnsValidation {
        description = "DHCPv4 (${client}, no client-id) on ${ifaceName}";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-pre.target" ];
        path = [
          pkgs.iproute2
          pkgs.coreutils
        ];
        serviceConfig = {
          Type = "simple";
          Restart = "always";
          RestartSec = 3;
          ExecStart = exec;
        };
      };
    };
in
{
  config = lib.mkIf (nonSystemdWan != [ ]) {
    systemd.services = builtins.listToAttrs (map serviceFor nonSystemdWan);
  };
}
