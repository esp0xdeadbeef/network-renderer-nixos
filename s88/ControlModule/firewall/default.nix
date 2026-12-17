{ lib }:

args@{
  cpm,
  source ? { },
  flakeInputs ? null,
  runtimeTarget ? { },

  canonicalCollections ? { },
  unitKey ? null,
  unitName ? null,
  roleName ? null,
  policyModulePath ? null,

  extraInputRules ? [ ],
  extraForwardRules ? [ ],
  extraOutputRules ? [ ],
  extraRuntimeAddressSets ? { },
  assumptionFamily ? null,
  preferSiteNode ? false,
  strictEndpointBindings ? false,
  interfaces ? { },
  wanIfs ? [ ],
  extraOutputEgressInterfaces ? [ ],
  lanIfs ? [ ],
  interfaceView ? null,
  forwardingIntent ? null,
  communication ? null,
  endpointMap ? null,
  ...
}:

let
  uplinks = if args ? uplinks && builtins.isAttrs args.uplinks then args.uplinks else { };

  interfaceViewResolved =
    if interfaceView != null then
      interfaceView
    else
      import ./lookup/interface-view.nix {
        inherit
          lib
          interfaces
          wanIfs
          lanIfs
          ;
      };

  forwardingIntentResolved =
    if forwardingIntent != null then
      forwardingIntent
    else
      import ./lookup/forwarding-intent.nix {
        inherit
          lib
          runtimeTarget
          interfaces
          wanIfs
          lanIfs
          uplinks
          ;
      };

  communicationResolved =
    if communication != null then
      communication
    else
      import ./lookup/communication-contract.nix {
        inherit
          lib
          cpm
          flakeInputs
          runtimeTarget
          canonicalCollections
          ;
      };

  endpointMapResolved =
    if endpointMap != null then
      endpointMap
    else
      import ./mapping/policy-endpoints.nix {
        inherit
          lib
          runtimeTarget
          roleName
          unitName
          preferSiteNode
          strictEndpointBindings
          ;
        interfaceView = interfaceViewResolved;
        currentSite = communicationResolved.currentSite;
        communicationContract = communicationResolved.communicationContract;
        ownership = communicationResolved.ownership;
      };

  # THE RULES ARE A CANONICAL COLLECTION; THIS FILE ONLY SHAPES THEM.
  #
  # Every `policy/**` module below used to decide *which* rules exist (access,
  # core, selectors, NAT, service NAT, relation pairs). That is model meaning, and
  # the collection is named now:
  #
  #   canonicalFirewallRules   (network-realization-schema b041584)
  #     = { inputRules = [...]; forwardRules = [...]; outputRules = [...];
  #         natRules = [...]; runtimeAddressSets = {...}; }
  #
  # A rule whose address is learned at runtime may say so instead of carrying an
  # address: `{ runtimeAddressSet = "wan-v4"; }` names an nft set the host fills on
  # boot (the dynamic public IPv4/IPv6 case). That is the supported way to keep a
  # rule out of static config without the renderer inventing one.
  #
  # `policy/**` is replaced by `throw` stubs that name this collection. A target
  # that needs a firewall but whose bundle publishes no collection fails closed
  # here, with the pointer; a target with no firewall intent returns null.
  canonicalFirewallRules =
    if builtins.isAttrs (canonicalCollections.canonicalFirewallRules or null) then
      canonicalCollections.canonicalFirewallRules
    else
      null;

  hasFirewallIntent =
    policyModulePath != null
    && (
      (forwardingIntentResolved != null)
      || builtins.length (builtins.filter builtins.isString wanIfs) > 0
      || builtins.length (builtins.filter builtins.isString lanIfs) > 0
    );

  # THE COLLECTION NAMES INTERFACES IN THE MODEL'S NAME SPACE; THE EMITTER SPELLS
  # THE NAME THE TARGET REALIZED.
  #
  # A pair record's `iifname`/`oifname` (and a NAT record's masquerade surface)
  # is the model's runtime name for the interface -- `runtimeIfName` /
  # `renderedIfName`, e.g. `clients`. The name the container or host carries may
  # differ: FS-320 lets the renderer emit a deterministic valid runtime name when
  # the platform cannot carry the desired one, and the container realizes the
  # neon tenant surface `clients` as `clie` because radvd cannot address a
  # grammar keyword. Emitting the model's name wrote
  #
  #   iifname "clients" oifname "access-clients" ...
  #
  # into nft for an interface that is actually named `clie`: a rule that matches
  # nothing, silently dropping the tenant's fabric path. The forwarding pair
  # lookup has always translated names through this resolver; the canonical
  # collection bypassed it because it reaches the emitter as data.
  #
  # The resolution is target mechanics, not a decision: the pair still says which
  # interface, and an interface the target does not have still fails closed.
  interfaceTokenResolver = import ./lookup/forwarding-intent/interfaces.nix {
    inherit lib interfaces;
    common = import ./lookup/forwarding-intent/common.nix { inherit lib; };
  };

  pairNameFields = [
    "iifname"
    "oifname"
  ];

  resolvePairNames =
    pair:
    if !(builtins.isAttrs pair) then
      pair
    else
      builtins.foldl' (
        acc: field:
        let
          value = acc.${field} or null;
        in
        if builtins.isString value && value != "" then
          acc // { ${field} = interfaceTokenResolver.resolveInterfaceName value; }
        else
          acc
      ) pair pairNameFields;

  resolveNatInterfaceNames =
    names:
    map (
      name:
      if builtins.isString name && name != "" then interfaceTokenResolver.resolveInterfaceName name else name
    ) (lib.filter builtins.isString names);

  resolvedCanonicalFirewallRules =
    if canonicalFirewallRules == null then
      null
    else
      canonicalFirewallRules
      // {
        forwardPairs = map resolvePairNames (canonicalFirewallRules.forwardPairs or [ ]);
        inputPairs = map resolvePairNames (canonicalFirewallRules.inputPairs or [ ]);
      }
      // lib.optionalAttrs (canonicalFirewallRules ? natInterfaces4) {
        natInterfaces4 = resolveNatInterfaceNames canonicalFirewallRules.natInterfaces4;
      }
      // lib.optionalAttrs (canonicalFirewallRules ? nat6Interfaces) {
        nat6Interfaces = resolveNatInterfaceNames canonicalFirewallRules.nat6Interfaces;
      };

  # THE COLLECTION IS PER TARGET, so it arrives already sliced. A slice states the
  # model's own pair records; this file hands them to the emitter, which spells
  # them as nft text. `inputRules`/`forwardRules`/`outputRules` stay accepted for a
  # producer that states ready-made text, and are additive to the pairs.
  ruleModelOrRuleset =
    if canonicalFirewallRules != null then
      {
        inherit (resolvedCanonicalFirewallRules)
          forwardPairs
          inputPairs
          runtimeAddressSets
          ;
        # A WAN the target realizes under a name other than the PPPoE session
        # (`wan` for cobalt's DHCP handoff) still has to be able to send from
        # the host itself. The name comes from the rendered target, not from
        # this emitter.
        outputEgressInterfaces = lib.unique (
          lib.filter builtins.isString (wanIfs ++ extraOutputEgressInterfaces)
        );
        # The emitter names the masquerade surfaces `natInterfaces` for IPv4 and
        # `nat6Interfaces` for IPv6, so the model's per-family fields are mapped
        # here rather than renamed in the producer.
        natInterfaces = resolvedCanonicalFirewallRules.natInterfaces4 or [ ];
        nat4SourcePrefixes = resolvedCanonicalFirewallRules.nat4SourcePrefixes or [ ];
        nat6Interfaces = resolvedCanonicalFirewallRules.nat6Interfaces or [ ];
        nat6SourcePrefixes = resolvedCanonicalFirewallRules.nat6SourcePrefixes or [ ];
        inputRules = resolvedCanonicalFirewallRules.inputRules or [ ];
        forwardRules = resolvedCanonicalFirewallRules.forwardRules or [ ];
        outputRules = resolvedCanonicalFirewallRules.outputRules or [ ];
      }
    else if hasFirewallIntent then
      throw "FS-310-HDS-010-SDS-010-SMS-110: the bundle publishes no 'canonicalFirewallRules' for this target; the renderer will not build firewall policy (use the canonical collection from network-control-plane-model; network-realization-schema b041584)"
    else
      null;
in
if ruleModelOrRuleset == null then
  null
else if builtins.isString ruleModelOrRuleset then
  ruleModelOrRuleset
else
  import ./emission/default.nix { inherit lib; } (
    ruleModelOrRuleset
    // {
      runtimeAddressSets =
        (ruleModelOrRuleset.runtimeAddressSets or { }) // extraRuntimeAddressSets;
      inputRules = (ruleModelOrRuleset.inputRules or [ ]) ++ extraInputRules;
      forwardRules = (ruleModelOrRuleset.forwardRules or [ ]) ++ extraForwardRules;
      outputRules = (ruleModelOrRuleset.outputRules or [ ]) ++ extraOutputRules;
    }
  )
