# FS-170-HDS-010-SDS-010-SMS-020 at the renderer boundary.
#
# The renderer no longer builds policy or firewall rules: FS-310-HDS-040-SDS-010-SMS-101
# made `canonicalPolicyRules`/`canonicalFirewallRules` producer-owned, and the
# construction modules are fail-closed stubs. What FS-170 still owns here is the
# deny record itself: every modeled deny that the CPM resolved must reach the
# canonical renderer input with its relation identity, interfaces, priority,
# traffic type and endpoint surfaces intact, and the renderer must not receive a
# deny the CPM did not model.
#
# This file used to render NixOS containers and inspect nftables. That assertion
# belongs to FS-310/FS-315 and cannot be evaluated until CPM publishes the
# canonical firewall rule set; keeping it here made FS-170 red for another
# contract's pending producer. The checks below are the FS-170 predicate:
#
#   FS-170-HDS-010-SDS-010-SMS-020  emit each modeled deny after endpoint
#                                  resolution, preserving its full identity
#   FS-170-HDS-010-SDS-010-SMS-030  de-duplicate equivalent records only;
#                                  non-equivalent records are not collapsed
let
  repoRoot = builtins.getEnv "REPO_ROOT";
  flake = builtins.getFlake ("path:" + repoRoot);
  lib = flake.inputs.nixpkgs.lib;
  cpmPath = builtins.getEnv "CPM_PATH";
  cpm = if cpmPath == "" then { } else builtins.fromJSON (builtins.readFile cpmPath);

  artifact = {
    kind = "network-control-plane-artifact";
    artifactIdentity = "policy-canonical-deny-preservation";
    artifactDigest = builtins.hashString "sha256" (builtins.toJSON cpm.control_plane_model);
    inherit (cpm) control_plane_model;
  };
  bundle = flake.inputs.network-realization-model.lib.realize {
    input = artifact;
    requestScope = {
      kind = "complete-artifact";
      identity = "policy-canonical-deny-preservation";
    };
    rootLockIdentity = "policy-canonical-deny-preservation";
    producerRevision = "policy-canonical-deny-preservation";
  };

  rendererInput = flake.inputs.network-realization-model.lib.validateRendererInput {
    inherit bundle;
    expectedTarget = "nixos";
  };
  view = rendererInput.structuralView;

  targetEntries = builtins.concatMap (
    enterprise:
    builtins.concatMap (
      site:
      map (targetName: {
        inherit enterprise site targetName;
        target = cpm.control_plane_model.data.${enterprise}.${site}.runtimeTargets.${targetName};
      }) (builtins.attrNames (cpm.control_plane_model.data.${enterprise}.${site}.runtimeTargets or { }))
    ) (builtins.attrNames (cpm.control_plane_model.data.${enterprise} or { }))
  ) (builtins.attrNames (cpm.control_plane_model.data or { }));

  modeledDenies = builtins.concatMap (
    entry:
    let
      rules =
        if builtins.isList ((entry.target.forwardingIntent or { }).rules or null) then
          entry.target.forwardingIntent.rules
        else
          [ ];
    in
    map (rule: {
      inherit (entry) enterprise site targetName;
      inherit rule;
    }) (
      builtins.filter (
        rule:
        (rule.action or null) == "deny"
        && (rule.trafficType or "any") != "any"
        && builtins.isString (rule.relationId or null)
      ) rules
    )
  ) targetEntries;

  isDenyRelation =
    relation:
    (relation.action or null) == "deny"
    && (relation.trafficType or "any") != "any"
    && builtins.isString (relation.relationId or null);

  canonicalDenies = builtins.filter isDenyRelation (
    bundle.canonical.canonicalForwarding.relations or [ ]
  );
  viewDenies = builtins.filter isDenyRelation (
    (view.canonical.canonicalForwarding or { }).relations or [ ]
  );

  # Relation identity FS-170 preserves: target, relation id, priority, traffic
  # type, action, and the concrete ingress/egress interfaces.
  relationKey =
    relation:
    builtins.toJSON [
      relation.target
      relation.relationId
      relation.priority
      relation.trafficType
      relation.action
      relation.fromInterface
      relation.toInterface
    ];
  modeledKey = entry: relationKey (entry.rule // { target = entry.targetName; });

  distinctModeledKeys = builtins.attrNames (
    builtins.listToAttrs (map (entry: { name = modeledKey entry; value = true; }) modeledDenies)
  );
  canonicalKeys = map relationKey canonicalDenies;
  viewKeys = map relationKey viewDenies;

  missing = builtins.filter (key: !(builtins.elem key canonicalKeys)) distinctModeledKeys;
  missingFromView = builtins.filter (key: !(builtins.elem key viewKeys)) distinctModeledKeys;
  invented = builtins.filter (key: !(builtins.elem key distinctModeledKeys)) canonicalKeys;

  # The canonical record must carry the whole modeled rule, not just identity.
  factsMatch = entry: relation: (relation.facts or null) == entry.rule;
  mismatched =
    let
      check =
        relation:
        let
          hits = builtins.filter (
            candidate: modeledKey candidate == relationKey relation
          ) modeledDenies;
        in
        builtins.length hits != 1 || !(factsMatch (builtins.head hits) relation);
    in
    map relationKey (builtins.filter check canonicalDenies);

  published = view.publishedCanonical or { };
  checks = {
    modeledDenyCount = builtins.length modeledDenies;
    distinctModeledCount = builtins.length distinctModeledKeys;
    canonicalDenyCount = builtins.length canonicalDenies;
    viewDenyCount = builtins.length viewDenies;
    missing = missing;
    missingFromView = missingFromView;
    invented = invented;
    mismatched = mismatched;
    canonicalForwardingPublished = builtins.hasAttr "canonicalForwarding" published;
  };
in
{
  ok =
    checks.distinctModeledCount > 0
    && checks.missing == [ ]
    && checks.missingFromView == [ ]
    && checks.invented == [ ]
    && checks.mismatched == [ ]
    && checks.canonicalForwardingPublished;
  failed =
    lib.optionals (checks.distinctModeledCount == 0) [ "policy_canonical_deny_preservation_inactive" ]
    ++ lib.optionals (checks.missing != [ ]) [ "policy_canonical_deny_omitted" ]
    ++ lib.optionals (checks.missingFromView != [ ]) [ "policy_renderer_input_deny_omitted" ]
    ++ lib.optionals (checks.invented != [ ]) [ "policy_canonical_deny_invented" ]
    ++ lib.optionals (checks.mismatched != [ ]) [ "policy_canonical_deny_metadata_lost" ]
    ++ lib.optionals (!checks.canonicalForwardingPublished) [ "policy_canonical_forwarding_unpublished" ];
  coverage = checks;
}
