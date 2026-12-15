{
  lib,
  pkgs,
  dynamicPolicySourceRules,
}:

let
  rules = dynamicPolicySourceRules;

  sourceSpec =
    rule:
    {
      sourceFile = rule.sourceFile;
      family = rule.family;
      derive = rule.deriveTenantPrefix or false;
      delegatedPrefixLength = rule.delegatedPrefixLength or null;
      perTenantPrefixLength = rule.perTenantPrefixLength or null;
      slot = rule.slot or null;
    };

  sourceKey = rule: builtins.toJSON (sourceSpec rule);
  specsByKey = builtins.listToAttrs (
    map (rule: { name = sourceKey rule; value = sourceSpec rule; }) rules
  );
  sourceKeys = lib.sort builtins.lessThan (builtins.attrNames specsByKey);
  sourceIndex = builtins.listToAttrs (
    lib.imap0 (index: key: { name = key; value = index; }) sourceKeys
  );

  sourceBlock =
    index: key:
    let
      spec = specsByKey.${key};
      pvar = "prefix_${toString index}";
    in
    ''
      ${pvar}=
      if [ -s ${lib.escapeShellArg spec.sourceFile} ]; then
        ${
          if spec.derive then
            ''
              ${pvar}="$(${pkgs.python3Minimal}/bin/python3 ${./runtime-delegated-prefix.py} \
                --source ${lib.escapeShellArg spec.sourceFile} \
                --family ${lib.escapeShellArg (toString spec.family)} \
                --delegated-prefix-length ${lib.escapeShellArg (toString spec.delegatedPrefixLength)} \
                --tenant-prefix-length ${lib.escapeShellArg (toString spec.perTenantPrefixLength)} \
                --slot ${lib.escapeShellArg (toString spec.slot)}")" || exit 1
            ''
          else
            ''
              ${pvar}="$(${pkgs.coreutils}/bin/tr -d '[:space:]' < ${lib.escapeShellArg spec.sourceFile})"
            ''
        }
      fi
    '';

  sourceBlocks = lib.concatStrings (lib.imap0 sourceBlock sourceKeys);

  ruleBlock =
    index: rule:
    let
      spec = specsByKey.${sourceKey rule};
      prefixVar = "$" + "prefix_${toString (sourceIndex.${sourceKey rule})}";
      match = rule.match or "from";
      family = toString rule.family;
      suppressLine =
        if builtins.isInt (rule.suppressPrefixLength or null) then
          " table main suppress_prefixlength ${toString rule.suppressPrefixLength}"
        else
          " table ${toString rule.table}";
      addLine =
        "rule add ${match} ${prefixVar} iif ${rule.interfaceName}${suppressLine} priority ${toString rule.priority}";
      delLine =
        "rule del ${match} ${prefixVar} iif ${rule.interfaceName} priority ${toString rule.priority}";
      batchVar = if family == "6" then "batch_6" else "batch_4";
      delVar = if family == "6" then "del_6" else "del_4";
      batchRedirect = ">> \"$" + batchVar + "\"";
      delRedirect = ">> \"$" + delVar + "\"";
    in
    ''
      # runtime policy rule ${toString index}
      if [ -n "${prefixVar}" ]; then
        printf '%s\n' "${addLine}" ${batchRedirect}
        printf '%s\n' "${delLine}" ${delRedirect}
      fi
    '';

  ruleBlocks = lib.concatStrings (lib.imap0 ruleBlock rules);

  script = pkgs.writeShellScript "s88-dynamic-policy-rules" ''
    set -eu
    batch_4=$(mktemp)
    batch_6=$(mktemp)
    del_4=$(mktemp)
    del_6=$(mktemp)
    trap 'rm -f "$batch_4" "$batch_6" "$del_4" "$del_6"' EXIT
    ${sourceBlocks}
    ${ruleBlocks}
    if [ -s "$del_6" ]; then
      ${pkgs.iproute2}/bin/ip -6 -force -batch "$del_6" >/dev/null 2>&1 || true
    fi
    if [ -s "$batch_6" ]; then
      ${pkgs.iproute2}/bin/ip -6 -force -batch "$batch_6"
    fi
    if [ -s "$del_4" ]; then
      ${pkgs.iproute2}/bin/ip -force -batch "$del_4" >/dev/null 2>&1 || true
    fi
    if [ -s "$batch_4" ]; then
      ${pkgs.iproute2}/bin/ip -force -batch "$batch_4"
    fi
  '';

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
      lib.imap0 pathForSourceFile (lib.unique (map (rule: rule.sourceFile) rules))
    );
  };
}
