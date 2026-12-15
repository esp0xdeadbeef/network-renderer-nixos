{
  lib,
  pkgs,
  dynamicPolicySourceRules,
}:

let
  rules = dynamicPolicySourceRules;
  sourceFiles = lib.unique (
    map (rule: rule.sourceFile) (builtins.filter (rule: builtins.isString (rule.sourceFile or null)) rules)
  );

  ruleBlock =
    index: rule:
    let
      derive = rule.deriveTenantPrefix or false;
      shellValue = value: lib.escapeShellArg (toString value);
    in
    ''
      # runtime policy rule ${toString index}
      source_file=${lib.escapeShellArg rule.sourceFile}
      interface=${lib.escapeShellArg rule.interfaceName}
      match=${lib.escapeShellArg (rule.match or "from")}
      table=${lib.escapeShellArg (toString rule.table)}
      priority=${lib.escapeShellArg (toString rule.priority)}
      suppress=${
        if (rule.suppressPrefixLength or null) == null then
          "''"
        else
          lib.escapeShellArg (toString rule.suppressPrefixLength)
      }
      family=${lib.escapeShellArg (toString rule.family)}
      derive_tenant_prefix=${if derive then "1" else "0"}
      delegated_prefix_length=${if derive then shellValue rule.delegatedPrefixLength else "''"}
      tenant_prefix_length=${if derive then shellValue rule.perTenantPrefixLength else "''"}
      prefix_slot=${if derive then shellValue rule.slot else "''"}

      if [ -s "$source_file" ]; then
        if [ "$derive_tenant_prefix" = 1 ]; then
          prefix="$(${pkgs.python3Minimal}/bin/python3 ${./runtime-delegated-prefix.py} \
            --source "$source_file" \
            --family "$family" \
            --delegated-prefix-length "$delegated_prefix_length" \
            --tenant-prefix-length "$tenant_prefix_length" \
            --slot "$prefix_slot")" || exit 1
        else
          prefix="$(${pkgs.coreutils}/bin/tr -d '[:space:]' < "$source_file")"
        fi

        if [ -n "$prefix" ]; then
          if ! printf '%s' "$prefix" | ${pkgs.gnugrep}/bin/grep -q '/'; then
            if [ "$family" = "6" ]; then
              prefix="$prefix/128"
            else
              prefix="$prefix/32"
            fi
          fi

          if [ "$family" = "6" ]; then
            ip_cmd="${pkgs.iproute2}/bin/ip -6"
          else
            ip_cmd="${pkgs.iproute2}/bin/ip"
          fi

          while $ip_cmd rule del "$match" "$prefix" iif "$interface" priority "$priority" 2>/dev/null; do
            true
          done

          # `ip rule add` is not idempotent and returns EEXIST when an equal
          # rule is already present. Multiple runtime sources can map to the
          # same prefix (e.g. several tenants sharing one delegated /48), so
          # treat EEXIST as success instead of failing the unit and tripping
          # systemd's start rate limit.
          add_rule() {
            err="$($ip_cmd rule "$@" 2>&1)" && return 0
            case "$err" in
              *"File exists"*) return 0 ;;
              *) printf '%s\n' "$err" >&2; return 1 ;;
            esac
          }

          if [ -n "$suppress" ]; then
            add_rule add "$match" "$prefix" iif "$interface" table main suppress_prefixlength "$suppress" priority "$priority"
          else
            add_rule add "$match" "$prefix" iif "$interface" table "$table" priority "$priority"
          fi
        fi
      fi
    '';

  script = pkgs.writeShellScript "s88-dynamic-policy-rules" (
    ''
      set -eu
    ''
    + lib.concatStrings (lib.imap0 ruleBlock rules)
  );

  serviceName = "s88-dynamic-policy-rules";

  pathForSourceFile =
    index: sourceFile:
    {
      name = "${serviceName}-${builtins.toString index}";
      value = {
        wantedBy = [ "multi-user.target" ];
        pathConfig = {
          PathExists = sourceFile;
          PathChanged = sourceFile;
          Unit = "${serviceName}.service";
        };
      };
    };
in
{
  config = lib.optionalAttrs (rules != [ ]) {
    systemd.services.${serviceName} = {
      description = "Install runtime source/destination policy rules";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-networkd.service" ];
      wants = [ "systemd-networkd.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = script;
      };
    };
    systemd.paths = builtins.listToAttrs (
      lib.imap0 pathForSourceFile sourceFiles
    );
  };
}
