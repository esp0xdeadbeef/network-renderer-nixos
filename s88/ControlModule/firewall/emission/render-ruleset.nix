{ lib }:

{
  tableName ? "router",
  inputPolicy ? "drop",
  outputPolicy ? "drop",
  forwardPolicy ? "drop",
  forwardPairs ? [ ],
  inputPairs ? [ ],
  forwardRules ? [ ],
  inputRules ? [ ],
  outputRules ? [ ],
  natInterfaces ? [ ],
  nat4SourcePrefixes ? [ ],
  nat6Interfaces ? [ ],
  nat6SourcePrefixes ? [ ],
  natPreroutingRules4 ? [ ],
  natPreroutingRules6 ? [ ],
  natPostroutingRules4 ? [ ],
  natPostroutingRules6 ? [ ],
  clampMssInterfaces ? [ ],
  clampMssMtuByName ? { },
  # FS-310-HDS-010-SDS-010-SMS-110: a rule whose address is learned at runtime
  # names a set here instead of carrying an address. Accepted so a producer can
  # state the deferral without the renderer inventing an address.
  runtimeAddressSets ? { },

  emit ? "ruleset",
}:

let
  asList =
    value:
    if value == null then
      [ ]
    else if builtins.isList value then
      value
    else
      [ value ];

  sortedStrings =
    values:
    lib.sort builtins.lessThan (
      lib.unique (lib.filter (value: builtins.isString value && value != "") (asList values))
    );

  nftCommentLimit = 128;

  ruleTag = import ./rule-tag.nix { inherit lib; };

  inherit (ruleTag) escapeComment;

  preambleEntry = _index: id: text: {
    inherit id text;
  };

  splitComment =
    rule:
    let
      parts = builtins.split " comment \"" rule;
    in
    if builtins.length parts <= 1 then
      {
        text = rule;
        label = null;
      }
    else
      {
        text = builtins.head parts;
        label = builtins.substring 0 (builtins.stringLength (builtins.elemAt parts 2) - 1) (
          builtins.elemAt parts 2
        );
      };

  stripComment = rule: (splitComment rule).text;

  pairRuleId =
    pair: fallbackText:
    if builtins.isAttrs pair && pair ? id && builtins.isString pair.id && pair.id != "" then
      pair.id
    else if builtins.isAttrs pair && pair ? name && builtins.isString pair.name && pair.name != "" then
      pair.name
    else if
      builtins.isAttrs pair && pair ? comment && builtins.isString pair.comment && pair.comment != ""
    then
      pair.comment
    else
      "anon-${ruleTag.shortHash fallbackText}";

  renderIfExpr =
    ifaces:
    let
      names = sortedStrings ifaces;
    in
    if names == [ ] then
      abort "s88/ControlModule/firewall/emission/render-ruleset.nix: empty interface expression"
    else if builtins.length names == 1 then
      "\"${builtins.head names}\""
    else
      "{ ${builtins.concatStringsSep ", " (map (name: "\"${name}\"") names)} }";

  renderValueExpr =
    values:
    let
      names = sortedStrings values;
    in
    if names == [ ] then
      abort "s88/ControlModule/firewall/emission/render-ruleset.nix: empty value expression"
    else if builtins.length names == 1 then
      builtins.head names
    else
      "{ ${builtins.concatStringsSep ", " names} }";

  attrOr =
    name: fallback: attrs:
    if builtins.isAttrs attrs && builtins.hasAttr name attrs then attrs.${name} else fallback;

  prefixFamilyOf =
    value:
    let
      prefix = if builtins.isString value then value else value.prefix or "";
    in
    if builtins.isAttrs value && (value.family or null) == 6 then
      6
    else if builtins.isString prefix && lib.hasInfix ":" prefix then
      6
    else
      4;

  sourcePrefixMatch =
    value:
    let
      prefix = if builtins.isString value then value else value.prefix or "";
      family = prefixFamilyOf value;
    in
    if !(builtins.isString prefix) || prefix == "" then
      null
    else
      {
        inherit family;
        text =
          if family == 6 then
            "ip6 saddr ${prefix}"
          else
            "ip saddr ${prefix}";
      };

  sourcePrefixMatches =
    pair:
    lib.filter (value: value != null) (map sourcePrefixMatch (asList (pair.sourcePrefixes or [ ])));

  destinationPrefixMatch =
    value:
    let
      prefix = if builtins.isString value then value else value.prefix or "";
      family = prefixFamilyOf value;
    in
    if !(builtins.isString prefix) || prefix == "" then
      null
    else
      {
        inherit family;
        text =
          if family == 6 then
            "ip6 daddr ${prefix}"
          else
            "ip daddr ${prefix}";
      };

  destinationPrefixMatches =
    pair:
    let
      static = lib.filter (value: value != null) (
        map destinationPrefixMatch (asList (pair.destinationPrefixes or [ ]))
      );
      runtime = asList (pair.destinationRuntimeAddresses or [ ]);
      validRuntime =
        builtins.length runtime == 1
        && builtins.isAttrs (builtins.head runtime)
        && ((builtins.head runtime).sourceClass or null) == "protected"
        && builtins.isString ((builtins.head runtime).sourceFile or null)
        && lib.hasPrefix "/run/secrets/" (builtins.head runtime).sourceFile
        && ((builtins.head runtime).targetPrefixLength or null) == 128;
    in
    if runtime == [ ] then
      static
    else if static != [ ] || !validRuntime then
      throw "FS-230-HDS-010-SDS-010-SMS-040: runtime IPv6 destination must be one protected /128 source with no static destination"
    else

      [ { family = 6; text = "ip6 daddr ::/128"; } ];

  familiesOfPair =
    pair:
    let
      staticFamilies = map prefixFamilyOf (
        builtins.filter
          (
            value:
            let
              prefix = if builtins.isString value then value else value.prefix or "";
            in
            builtins.isString prefix && prefix != ""
          )
          (asList (pair.sourcePrefixes or [ ]) ++ asList (pair.destinationPrefixes or [ ]))
      );
      runtimeFamilies = if asList (pair.destinationRuntimeAddresses or [ ]) == [ ] then [ ] else [ 6 ];
    in
    lib.unique (staticFamilies ++ runtimeFamilies);

  familyOfMatch =
    match:
    let
      family = if builtins.isString (match.family or null) then match.family else "any";
    in
    if family == "ipv4" then
      4
    else if family == "ipv6" then
      6
    else
      null;

  renderRawMatch =
    familyContext: match:
    let
      declaredFamily = if builtins.isString (match.family or null) then match.family else "any";
      family =
        if declaredFamily == "ipv4" then
          4
        else if declaredFamily == "ipv6" then
          6
        else
          familyContext;
      proto = if builtins.isString (match.proto or null) then match.proto else null;
      dports = lib.filter builtins.isInt (asList (match.dports or [ ]));
      familyPrefix =
        if declaredFamily == "ipv4" then
          "meta nfproto ipv4 "
        else if declaredFamily == "ipv6" then
          "meta nfproto ipv6 "
        else
          "";
      portExpr =
        if
          dports == [ ]
          || !(builtins.elem proto [
            "tcp"
            "udp"
          ])
        then
          ""
        else
          " ${proto} dport { ${builtins.concatStringsSep ", " (map builtins.toString dports)} }";
    in
    if proto == null || proto == "any" then
      [ familyPrefix ]
    else if proto == "icmp" then
      if family == 6 then
        [ "meta nfproto ipv6 ip6 nexthdr ipv6-icmp" ]
      else
        [ "${familyPrefix}ip protocol icmp" ]
    else if proto == "icmpv6" || proto == "icmp6" then
      [ "meta nfproto ipv6 ip6 nexthdr ipv6-icmp" ]
    else
      [ "${familyPrefix}meta l4proto ${proto}${portExpr}" ];

  combineMatches =
    left: right:
    if left == [ ] then
      right
    else if right == [ ] then
      left
    else
      lib.concatMap (
        leftMatch:
        map (
          rightMatch:
          if leftMatch == "" then
            rightMatch
          else if rightMatch == "" then
            leftMatch
          else
            "${leftMatch} ${rightMatch}"
        ) right
      ) left;

  renderPairRules =
    pair:
    let
      inIfs =
        let
          fromIn = attrOr "in" null pair;
        in
        if fromIn != null then fromIn else attrOr "iifname" null pair;

      outIfs =
        let
          fromOut = attrOr "out" null pair;
        in
        if fromOut != null then fromOut else attrOr "oifname" null pair;

      rawAction = if pair ? action && builtins.isString pair.action then pair.action else "drop";
      action = if rawAction == "allow" || rawAction == "accept" then "accept" else "drop";

      customMatches =
        if pair ? match && builtins.isString pair.match && pair.match != "" then [ pair.match ] else [ "" ];

      connectionStateExpr =
        if
          pair ? connectionState && builtins.isString pair.connectionState && pair.connectionState != ""
        then
          " ct state ${pair.connectionState}"
        else
          "";

      sourceMatches = sourcePrefixMatches pair;
      destinationMatches = destinationPrefixMatches pair;

      # ICMP CANNOT STAY FAMILY-NEUTRAL. A model match may say
      # `{ family = "any"; proto = "icmp"; }`, but nft has two spellings,
      # `ip protocol icmp` and `ip6 nexthdr ipv6-icmp`. Choosing one
      # independently of the pair's stated prefix produced an unparseable
      # `ip6 saddr ... ip protocol icmp` (s-router-nixos nftables-rules).
      # Resolve family-neutral matches against the pair's prefix families,
      # and combine source/destination/raw matches only within one family.
      rawMatchesFor =
        family:
        if pair ? matches && builtins.isList pair.matches && pair.matches != [ ] then
          let
            matches = lib.filter builtins.isAttrs pair.matches;
            compatible = builtins.filter (
              match:
              let
                declared = familyOfMatch match;
              in
              declared == null || family == null || declared == family
            ) matches;
          in
          if compatible == [ ] then [ ] else lib.concatMap (renderRawMatch family) compatible
        else
          [ "" ];

      matchesForFamily =
        family:
        let
          select =
            matches:
            if family == null then
              matches
            else
              builtins.filter (match: match.family == family) matches;
          sourceTexts = map (match: match.text) (select sourceMatches);
          destinationTexts = map (match: match.text) (select destinationMatches);
          rawMatches = rawMatchesFor family;
        in
        if rawMatches == [ ] then
          [ ]
        else
          combineMatches (combineMatches (combineMatches customMatches sourceTexts) destinationTexts) rawMatches;

      familyScopes =
        let
          stated = familiesOfPair pair;
        in
        if stated == [ ] then [ null ] else stated;

      matchExprs = lib.concatMap matchesForFamily familyScopes;

      label = if pair ? comment && builtins.isString pair.comment then pair.comment else null;

      # AN INPUT PAIR HAS NO EGRESS INTERFACE.
      #
      # The model states exactly the interfaces the traffic crosses. A pair that
      # terminates on the box (a client reaching its resolver) names only its
      # ingress, and spelling an `oifname` for it would both fail to render (an
      # empty interface expression) and, if it did render, check a chain the
      # traffic is not in.
      interfacePart =
        "iifname ${renderIfExpr inIfs}"
        + lib.optionalString (outIfs != null && outIfs != [ ] && outIfs != "") " oifname ${renderIfExpr outIfs}";

      ruleText =
        matchPart:
        "${interfacePart}${lib.optionalString (matchPart != "") " ${matchPart}"}${connectionStateExpr} ${action}";
    in
    map (
      matchPart:
      let
        text = ruleText matchPart;
      in
      {

        id = pairRuleId pair text;
        inherit label;
        inherit text;
      }
    ) matchExprs;

  labelOfRaw = rule: (splitComment rule).label;

  rawRuleEntries =
    scopePrefix: rules:
    map (
      rule:
      let
        text = stripComment rule;
        label = labelOfRaw rule;
      in
      {
        id = "${scopePrefix}-${ruleTag.shortHash text}";
        inherit text;
        label = if builtins.isString label && label != "" then label else null;
      }
    ) (lib.filter (rule: builtins.isString rule && rule != "") rules);

  forwardEntries =
    (lib.concatMap renderPairRules forwardPairs) ++ (rawRuleEntries "fwd-raw" forwardRules);

  inputPreamble = [
    (preambleEntry 0 "base-lo-accept" ''iifname "lo" accept'')
    (preambleEntry 1 "base-ct-established" "ct state established,related accept")
    # FS-300 baseline: IPv6 neighbour discovery and router advertisement are
    # link-local control traffic the host must answer before any modelled payload
    # rule. This is the same platform baseline as `lo` and `ct established`, not
    # a modelled allow: it names no interface pair and cannot widen forwarding
    # policy. The old policy module carried it; the canonical-rule migration
    # dropped it, leaving every IPv6 host unable to resolve its neighbours.
    {
      id = "allow-ipv6-nd-ra";
      text = ''icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit, nd-router-advert } accept'';
      label = "allow-ipv6-nd-ra";
    }
  ];

  outputPreamble = [
    (preambleEntry 0 "base-lo-accept" ''oifname "lo" accept'')
    (preambleEntry 1 "base-ct-established" "ct state established,related accept")
    (preambleEntry 2 "base-wan-egress" ''oifname "ppp0" accept'')
  ];

  forwardPreamble = [
    (preambleEntry 0 "base-ct-invalid" "ct state invalid drop")
    (preambleEntry 1 "base-ct-established" "ct state established,related accept")
    (preambleEntry 2 "base-wan-egress" ''oifname "ppp0" accept'')
  ];

  renderChainRules =
    rules:
    if rules == [ ] then
      ""
    else
      "${builtins.concatStringsSep "\n" (map (rule: "    ${rule}") rules)}\n";

  natIfs4 = sortedStrings natInterfaces;
  nat4Sources = sortedStrings nat4SourcePrefixes;
  natIfs6 = sortedStrings nat6Interfaces;
  nat6Sources = sortedStrings nat6SourcePrefixes;

  masqueradeEntry =
    ifs: sources: familyExpr:
    if ifs == [ ] then
      [ ]
    else
      [
        {
          id = "nat-masquerade-${familyExpr}";
          text = "oifname ${renderIfExpr ifs}${
            lib.optionalString (sources != [ ]) " ${familyExpr} saddr ${renderValueExpr sources}"
          } masquerade";
        }
      ];

  taggedInputRules = taggedInput;
  taggedOutputRules = taggedOutput;
  renderedInputRules = map (rule: rule.line) taggedInputRules;
  renderedForwardRules = map (rule: rule.line) taggedForward;
  renderedOutputRules = map (rule: rule.line) taggedOutputRules;
  taggedPrerouting4 = ruleTag.assignChain "nat-pre4" (rawRuleEntries "natpre4" natPreroutingRules4);
  taggedPrerouting6 = ruleTag.assignChain "nat-pre6" (rawRuleEntries "natpre6" natPreroutingRules6);
  taggedPostrouting4 = ruleTag.assignChain "nat-post4" (
    masqueradeEntry natIfs4 nat4Sources "ip" ++ rawRuleEntries "natpost4" natPostroutingRules4
  );
  taggedPostrouting6 = ruleTag.assignChain "nat-post6" (
    masqueradeEntry natIfs6 nat6Sources "ip6" ++ rawRuleEntries "natpost6" natPostroutingRules6
  );
  prerouting4 = map (rule: rule.line) taggedPrerouting4;
  prerouting6 = map (rule: rule.line) taggedPrerouting6;
  postrouting4 = map (rule: rule.line) taggedPostrouting4;
  postrouting6 = map (rule: rule.line) taggedPostrouting6;
  clampIfs = sortedStrings clampMssInterfaces;

  clampMtuFor =
    ifName:
    let
      mtu = clampMssMtuByName.${ifName} or null;
    in
    if builtins.isInt mtu && mtu > 0 then mtu else null;

  clampEntriesFor =
    ifName:
    let
      mtu = clampMtuFor ifName;
    in
    if mtu == null then
      [
        {
          id = "mangle-clamp-ingress-${ifName}";
          text = ''iifname "${ifName}" tcp flags syn tcp option maxseg size set rt mtu'';
        }
      ]
    else
      [
        {
          id = "mangle-clamp-ingress-${ifName}-ipv4";
          text = ''iifname "${ifName}" meta nfproto ipv4 tcp flags syn tcp option maxseg size set ${
            toString (lib.max 0 (mtu - 40))
          }'';
        }
        {
          id = "mangle-clamp-ingress-${ifName}-ipv6";
          text = ''iifname "${ifName}" meta nfproto ipv6 tcp flags syn tcp option maxseg size set ${
            toString (lib.max 0 (mtu - 60))
          }'';
        }
      ];

  mangleEntries = [
    {
      id = "mangle-clamp-egress";
      text = "oifname ${renderIfExpr clampIfs} tcp flags syn tcp option maxseg size set rt mtu";
    }
  ]
  ++ lib.concatMap clampEntriesFor clampIfs;

  taggedMangle = ruleTag.assignChain "mangle" mangleEntries;

  taggedForward = ruleTag.assignChain "fw-fwd" (forwardPreamble ++ forwardEntries);
  # A PAIR IS SPELLED ONCE, WHEREVER IT LANDS.
  #
  # `forwardPairs` and `inputPairs` are the same record: the model states the
  # ingress, the action, the matches and the source scope, and this file decides
  # only which chain the traffic is checked in -- told by the pair carrying (or not
  # carrying) an egress interface.
  taggedInput = ruleTag.assignChain "fw-in" (
    inputPreamble
    ++ (lib.concatMap renderPairRules inputPairs)
    ++ rawRuleEntries "in-raw" inputRules
  );
  taggedOutput = ruleTag.assignChain "fw-out" (
    outputPreamble ++ rawRuleEntries "out-raw" outputRules
  );

  manifest =
    ruleTag.manifestOf "fw-fwd" taggedForward
    ++ ruleTag.manifestOf "fw-in" taggedInput
    ++ ruleTag.manifestOf "fw-out" taggedOutput
    ++ ruleTag.manifestOf "nat-pre4" taggedPrerouting4
    ++ ruleTag.manifestOf "nat-pre6" taggedPrerouting6
    ++ ruleTag.manifestOf "nat-post4" taggedPostrouting4
    ++ ruleTag.manifestOf "nat-post6" taggedPostrouting6
    ++ ruleTag.manifestOf "mangle" taggedMangle;
  ruleset = ''
      table inet ${tableName} {
        chain input {
          type filter hook input priority filter; policy ${inputPolicy};
    ${renderChainRules renderedInputRules}  }

        chain forward {
          type filter hook forward priority filter; policy ${forwardPolicy};
    ${renderChainRules renderedForwardRules}  }

        chain output {
          type filter hook output priority filter; policy ${outputPolicy};
    ${renderChainRules renderedOutputRules}  }
      }
  ''
  + lib.optionalString (natIfs4 != [ ] || prerouting4 != [ ] || postrouting4 != [ ]) ''

      table ip nat {
        chain prerouting {
          type nat hook prerouting priority -100; policy accept;
      ${renderChainRules prerouting4}  }

    ${lib.optionalString (natIfs4 != [ ] || postrouting4 != [ ]) ''
          chain postrouting {
            type nat hook postrouting priority 100; policy accept;
      ${renderChainRules postrouting4}  }
    ''}
      }
  ''
  + lib.optionalString (natIfs6 != [ ] || prerouting6 != [ ] || postrouting6 != [ ]) ''

      table ip6 nat {
        chain prerouting {
          type nat hook prerouting priority -100; policy accept;
      ${renderChainRules prerouting6}  }

    ${lib.optionalString (natIfs6 != [ ] || postrouting6 != [ ]) ''
          chain postrouting {
            type nat hook postrouting priority 100; policy accept;
      ${renderChainRules postrouting6}  }
    ''}
      }
  ''
  + lib.optionalString (clampIfs != [ ]) ''

        table inet mangle {
          chain forward {
            type filter hook forward priority mangle; policy accept;
    ${renderChainRules (map (rule: rule.line) taggedMangle)}      }
        }
  '';
in
if emit == "ruleset" then
  ruleset
else if emit == "manifest" then
  manifest
else if emit == "both" then
  { inherit ruleset manifest; }
else
  throw "s88/ControlModule/firewall/emission/render-ruleset.nix: unknown emit mode '${emit}'"
