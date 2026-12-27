{ lib, pkgs, peerName, scriptSuffix, usePeerDns, dnsFile ? null }:

let
  runtimeResolvConf = "/run/pppd/${peerName}.resolv.conf";
in
{
  options = lib.optionalString usePeerDns ''
    usepeerdns
    noresolvconf
  '';

  ipUpBlock = lib.optionalString usePeerDns ''
    ${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg runtimeResolvConf}
    if [ -n "''${DNS1:-}" ] || [ -n "''${DNS2:-}" ]; then
      {
        if [ -n "''${DNS1:-}" ]; then
          printf 'nameserver %s\n' "$DNS1"
        fi
        if [ -n "''${DNS2:-}" ]; then
          printf 'nameserver %s\n' "$DNS2"
        fi
      } > ${lib.escapeShellArg runtimeResolvConf}
    fi
    ${lib.optionalString (dnsFile != null) ''
      if [ -n "''${DNS1:-}" ] || [ -n "''${DNS2:-}" ]; then
        target=${lib.escapeShellArg dnsFile}
        tmp="$target.tmp"
        ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$target")"
        {
          sep=""
          seen=" "
          for d in "''${DNS1:-}" "''${DNS2:-}"; do
            [ -n "$d" ] || continue
            case "$seen" in *" $d "*) continue ;; esac
            seen="$seen$d "
            printf '%s%s' "$sep" "$d"
            sep=","
          done
          printf '\n'
        } > "$tmp"
        ${pkgs.coreutils}/bin/mv "$tmp" "$target"
        ${pkgs.systemd}/bin/systemctl --no-block restart dns-provider-forwarders.service || true
      fi
    ''}
  '';

  ipDownOption = lib.optionalString usePeerDns "ip-down-script ${
    pkgs.writeShellScript "s88-pppoe-ip-down-${scriptSuffix}" ''
      ${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg runtimeResolvConf}
    ''
  }";
}
