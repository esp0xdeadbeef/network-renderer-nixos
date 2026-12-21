{ lib }:

args@{
  canonicalCollections ? { },
  canonicalFirewallRules ? null,
  runtimeTarget ? { },
  interfaces ? { },
  wanIfs ? [ ],
  extraOutputEgressInterfaces ? [ ],
  extraInputRules ? [ ],
  extraForwardRules ? [ ],
  extraOutputRules ? [ ],
  extraRuntimeAddressSets ? { },
  policyModulePath ? null,
  ...
}:

let
  canonicalRules =
    if canonicalFirewallRules != null then
      canonicalFirewallRules
    else if builtins.isAttrs (canonicalCollections.canonicalFirewallRules or null) then
      canonicalCollections.canonicalFirewallRules
    else
      null;

  hasFirewallIntent =
    policyModulePath != null
    || builtins.length (lib.filter builtins.isString wanIfs) > 0
    || builtins.length (lib.filter builtins.isString (args.lanIfs or [ ])) > 0;

  interfaceResolver = import ./lookup/forwarding-intent/interfaces.nix {
    inherit lib interfaces;
  };

  resolveNames =
    fields: record:
    if !(builtins.isAttrs record) then
      record
    else
      builtins.foldl'
        (
          acc: field:
          let
            value = acc.${field} or null;
          in
          if builtins.isString value && value != "" then
            acc // { ${field} = interfaceResolver.resolveInterfaceName value; }
          else
            acc
        )
        record
        fields;

  resolvedRules =
    if canonicalRules == null then
      null
    else
      canonicalRules
      // {
        forwardPairs = map (resolveNames [ "iifname" "oifname" ]) (canonicalRules.forwardPairs or [ ]);
        inputPairs = map (resolveNames [ "iifname" "oifname" ]) (canonicalRules.inputPairs or [ ]);
        outputPairs = map (resolveNames [ "iifname" "oifname" ]) (canonicalRules.outputPairs or [ ]);
      }
      // lib.optionalAttrs (canonicalRules ? natInterfaces4) {
        natInterfaces4 = map interfaceResolver.resolveInterfaceName (canonicalRules.natInterfaces4 or [ ]);
      }
      // lib.optionalAttrs (canonicalRules ? natInterfaces6) {
        natInterfaces6 = map interfaceResolver.resolveInterfaceName (canonicalRules.natInterfaces6 or [ ]);
      }
      // lib.optionalAttrs (canonicalRules ? nat6Interfaces) {
        nat6Interfaces = map interfaceResolver.resolveInterfaceName (canonicalRules.nat6Interfaces or [ ]);
      };

  ruleModel =
    if resolvedRules != null then
      {
        forwardPairs = resolvedRules.forwardPairs or [ ];
        inputPairs = resolvedRules.inputPairs or [ ];
        outputPairs = resolvedRules.outputPairs or [ ];
        runtimeAddressSets = (resolvedRules.runtimeAddressSets or { }) // extraRuntimeAddressSets;
        outputEgressInterfaces = lib.unique (
          lib.filter builtins.isString (wanIfs ++ extraOutputEgressInterfaces)
        );
        natInterfaces = resolvedRules.natInterfaces4 or resolvedRules.natInterfaces or [ ];
        nat4SourcePrefixes = resolvedRules.nat4SourcePrefixes or [ ];
        nat6Interfaces = resolvedRules.nat6Interfaces or [ ];
        nat6SourcePrefixes = resolvedRules.nat6SourcePrefixes or [ ];
        inputRules = (resolvedRules.inputRules or [ ]) ++ extraInputRules;
        forwardRules = (resolvedRules.forwardRules or [ ]) ++ extraForwardRules;
        outputRules = (resolvedRules.outputRules or [ ]) ++ extraOutputRules;
      }
    else if hasFirewallIntent then
      throw "FS-310: the bundle publishes no canonicalFirewallRules for this target; the renderer will not invent firewall policy"
    else
      null;
in
if ruleModel == null then
  null
else
  import ./emission/render-ruleset.nix { inherit lib; } ruleModel
