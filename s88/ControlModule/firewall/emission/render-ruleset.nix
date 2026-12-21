{ lib }:

{
  tableName ? "router",
  inputPolicy ? "drop",
  outputPolicy ? "drop",
  forwardPolicy ? "drop",
  forwardPairs ? [ ],
  inputPairs ? [ ],
  outputPairs ? [ ],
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
  # FS-310: a rule whose address is learned at runtime
  # names a set here instead of carrying an address. Accepted so a producer can
  # state the deferral without the renderer inventing an address.
  runtimeAddressSets ? { },
  # The realized WAN interfaces of the target (the caller's `wanInterfaceNames`).
  # A DHCP/static WAN is not hardcoded as `wan`: the target realizes the name,
  # and this emitter only spells the interface the caller named. PPPoE is a
  # platform session (`ppp0`) that is not always in that list, so both are
  # accepted as host-originated egress.
  outputEgressInterfaces ? [ ],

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
      throw "FS-230: runtime IPv6 destination must be one protected /128 source with no static destination"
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
      hasIn = inIfs != null && inIfs != [ ] && inIfs != "";
      hasOut = outIfs != null && outIfs != [ ] && outIfs != "";
      interfacePart =
        if !hasIn && !hasOut then
          abort "s88/ControlModule/firewall/emission/render-ruleset.nix: pair has neither iifname nor oifname"
        else
          lib.concatStringsSep " " (
            builtins.filter (part: part != "") [
              (lib.optionalString hasIn "iifname ${renderIfExpr inIfs}")
              (lib.optionalString hasOut "oifname ${renderIfExpr outIfs}")
            ]
          );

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
    # FS-300 baseline, output side: the same link-local IPv6 control traffic the
    # input preamble answers. A router that serves a tenant also ORIGINATES
    # router advertisements and neighbour advertisements on that tenant
    # interface; radvd uses a raw ICMPv6 socket, and the output policy is `drop`.
    #
    # Measured 2026-12-13 on the cobalt HAT, access-clients:
    #   radvd-clie[...]: sendmsg: Operation not permitted
    #   (raw ICMPv6 sendmsg is reported as EPERM when netfilter drops the
    #    local-origin packet in the output hook)
    # Every tenant had a link-local address only: no SLAAC prefix, no IPv6
    # default route and no site routes -- HAT ipv6-address, ipv6-site-routes and
    # ipv6-default all failed while IPv4 egress worked.
    #
    # This is the same platform baseline as `lo` and `ct established`: it names
    # no interface, source or destination, so it cannot widen forwarding
    # policy. It is placed before the canonical output rules so an explicit
    # model deny for a payload protocol is unaffected (ND/RA is control traffic).
    {
      id = "allow-ipv6-nd-ra-output";
      text = ''icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit, nd-router-advert } accept'';
      label = "allow-ipv6-nd-ra-output";
    }
  ];

  # HOST-ORIGINATED TRAFFIC LEAVING THROUGH THE WAN IS A PLATFORM BASELINE.
  #
  # The output policy is `drop`, so a core with a working default route still
  # cannot ping its provider unless its own egress is accepted. `lo` and
  # conntrack are the local baseline above; the target's realized WAN and the
  # PPPoE session are the egress baseline. This names no source or destination
  # and cannot widen forwarding policy -- it is the same class as `lo`.
  #
  # These entries are placed AFTER the canonical output rules, unlike `lo` and
  # conntrack: an explicit model `deny` (the DNS egress denies) must still win
  # over the baseline accept. Putting the WAN accept in `outputPreamble` would
  # let locally generated DNS bypass those denies.
  outputEgressEntries = map (
    ifName:
    let
      text = ''oifname "${ifName}" accept'';
    in
    {
      id = "base-wan-egress-${ifName}";
      inherit text;
    }
  ) (sortedStrings ([ "ppp0" ] ++ outputEgressInterfaces));

  # A forwarding router originates ICMP errors itself (TTL expiry and path-MTU
  # discovery). Those packets leave through the output hook, whose policy is
  # drop, and they are not payload permission: the kernel generates them only
  # for packets it already received or forwarded. Scope the baseline to the
  # error types needed for traceroute and PMTU, never to all ICMP. Placed after
  # the canonical output rules so an explicit model drop still wins.
  outputRouterErrorEntries = [
    {
      id = "allow-router-originated-icmp-errors";
      text = ''ip protocol icmp icmp type { destination-unreachable, time-exceeded, parameter-problem } accept'';
      label = "allow-router-originated-icmp-errors";
    }
    {
      id = "allow-router-originated-icmpv6-errors";
      text = ''icmpv6 type { destination-unreachable, packet-too-big, time-exceeded, parameter-problem } accept'';
      label = "allow-router-originated-icmpv6-errors";
    }
  ];

  forwardPreamble = [
    (preambleEntry 0 "base-ct-invalid" "ct state invalid drop")
    (preambleEntry 1 "base-ct-established" "ct state established,related accept")
    # NO WAN BASELINE IN THE FORWARD CHAIN.
    #
    # FS-310 / FS-170: forwarding is model permission,
    # not a platform convenience. A blanket `oifname "ppp0" accept` here made
    # every forwarded packet that left the PPPoE session pass, including
    # traffic for which the canonical collection had no allow pair. The core's
    # own egress belongs in the output chain (where the realized WAN and ppp0
    # are accepted); the tenant path is the canonical `ens3 -> ppp0` pair.
    #
    # Measured 2026-12-14 on the neon HAT: with this baseline present, removing
    # the canonical tenant pair still left the tenant reachable -- a HAT that
    # cannot distinguish permission from reachability. Removing it restores the
    # fail-closed forward policy.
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

  mangleEntries = lib.optionals (clampIfs != [ ]) (
    [
      {
        id = "mangle-clamp-egress";
        text = "oifname ${renderIfExpr clampIfs} tcp flags syn tcp option maxseg size set rt mtu";
      }
    ]
    ++ lib.concatMap clampEntriesFor clampIfs
  );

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
    outputPreamble
    ++ (lib.concatMap renderPairRules outputPairs)
    ++ rawRuleEntries "out-raw" outputRules
    ++ outputRouterErrorEntries
    ++ outputEgressEntries
  );

  runtimeSetEntries =
    map (
      name:
      let
        spec = runtimeAddressSets.${name} or { };
        setType =
          if builtins.isString (spec.type or null) && spec.type != "" then
            spec.type
          else
            throw "FS-310: runtime address set '${name}' must state a type";
        flags =
          if builtins.isList (spec.flags or null) then
            lib.filter builtins.isString spec.flags
          else
            [ ];
      in
      "set ${name} { type ${setType};${
        lib.optionalString (flags != [ ]) " flags ${builtins.concatStringsSep ", " flags};"
      } }"
    ) (sortedStrings (builtins.attrNames runtimeAddressSets));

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
    ${lib.optionalString (runtimeSetEntries != [ ]) (
      lib.concatStringsSep "\n" (map (entry: "    ${entry}") runtimeSetEntries) + "\n"
    )}    chain input {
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
