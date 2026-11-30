{ lib }:
controlPlane:
let
  recognizedConnectionStates = [ "established,related" ];

  rulesOf =
    target:
    let
      intent = target.forwardingIntent or null;
    in
    if builtins.isAttrs intent then intent.rules or [ ] else [ ];

  ruleNameOf =
    rule:
    let
      comment = rule.comment or null;
    in
    if builtins.isString comment && comment != "" then comment else builtins.toJSON rule;

  connectionStateOf =
    rule:
    let
      value = rule.connectionState or null;
    in
    if builtins.isString value && value != "" then value else null;

  isReturnRuleOf =
    rule: (rule.returnRule or null) == true || (rule.direction or null) == "relation-reverse";

  checkRule =
    targetName: rule:
    if !builtins.isAttrs rule then
      true
    else if !(isReturnRuleOf rule) then
      true
    else if connectionStateOf rule == null then
      throw "FS-230-HDS-010-SDS-010-SMS-030: reverse return rule '${ruleNameOf rule}' on '${targetName}' carries no connection-state restriction (reverse-new-flow authority invention); encode stateful return via connectionState or model a distinct, independently authorized reverse relation"
    else if !(builtins.elem (connectionStateOf rule) recognizedConnectionStates) then
      throw "FS-230-HDS-010-SDS-010-SMS-030: rule '${ruleNameOf rule}' on '${targetName}' carries an unrecognized connectionState '${connectionStateOf rule}'; recognized values: ${builtins.concatStringsSep ", " recognizedConnectionStates}"
    else
      true;

  checkTarget =
    targetName: target:
    builtins.foldl' (acc: rule: builtins.seq acc (checkRule targetName rule)) true (rulesOf target);

  modelRoot =
    if builtins.isAttrs (controlPlane.control_plane_model or null) then
      controlPlane.control_plane_model
    else
      controlPlane;

  sites = if builtins.isAttrs (modelRoot.data or null) then modelRoot.data else { };

  checkSite =
    site:
    let
      targets = if builtins.isAttrs (site.runtimeTargets or null) then site.runtimeTargets else { };
    in
    builtins.foldl' (acc: name: builtins.seq acc (checkTarget name targets.${name})) true (
      builtins.attrNames targets
    );
in
builtins.foldl' (
  acc: enterprise:
  builtins.foldl'
    (sitesAcc: siteName: builtins.seq sitesAcc (checkSite sites.${enterprise}.${siteName}))
    acc
    (
      builtins.attrNames (
        if builtins.isAttrs (sites.${enterprise} or null) then sites.${enterprise} else { }
      )
    )
) true (builtins.attrNames sites)
