# THE CONSUMED-PATH DECLARATION FOR network-renderer-nixos.
#
# FS-172-HDS-020-SDS-010-SMS-010: "every canonical JSON pointer a repository
# reads is declared, and every declared pointer is actually read". The audit is
# `tests/FS-172-HDS-020-SDS-010-SMS-010-boundary-manifest.sh`; it fails while this
# list is empty and fails again if a read is missing or a grant is dead.
#
# AUTHOR IT FROM THE FS ROWS THIS REPOSITORY IMPLEMENTS, NOT FROM WHAT THE CODE
# READS. The rows below are the renderer's canonical input: FS-310-HDS-040-SDS-010
# names the canonical collections a renderer may map, FS-310-HDS-040-SDS-010-SMS-100
# makes this renderer consume only the validated bundle, FS-310-HDS-040-SDS-010-SMS-101
# adds the policy plan, and FS-310-HDS-010-SDS-010-SMS-110 adds the firewall rule set.
# The declaration names the facts this renderer maps; it does not grant a raw
# source, a peer renderer, or a reconstructed value.
#
# Entries are EXACT dotted pointers with the FS row that grants each one.
# A wildcard, a bracket, a prefix or a bare section name is not a declaration and
# fails as BOUNDARY_CONTRACT_WIDENED.
[
  # FS-310-HDS-040-SDS-010-SMS-100: the validated bundle's canonical site
  # collection is this renderer's site input. `byEnterprise` is the grouping the
  # host-management and dry-config lookups read; `sites` is the published site
  # list the container-network projection reads. Neither is reconstructed from a
  # name.
  {
    pointer = "canonicalSites.byEnterprise";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "the canonical site records grouped by enterprise; the placement and WAN-attachment facts the renderer maps";
  }
  {
    pointer = "canonicalSites.sites";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "the published site list the container-network projection reads; the renderer maps its named facts and re-derives none of them";
  }

  # FS-310-HDS-040-SDS-010-SMS-100: the forwarding collection the renderer maps
  # into runtime target facts. Its relation records are the only forwarding
  # membership source; the renderer does not rebuild a relation from a name.
  {
    pointer = "canonicalForwarding.relations";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "the published forwarding relations; the renderer maps the named target and relation facts and invents no forwarding membership";
  }

  # FS-310-HDS-040-SDS-010-SMS-100: the runtime-target records decide which
  # canonical target this host or container owns. The renderer selects its own
  # slice from the published records; it does not choose a target by name.
  {
    pointer = "canonicalRuntimeTargets.targets";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "the per-target placement and runtime facts; the renderer maps only the targets the bundle publishes";
  }

  # FS-310-HDS-040-SDS-010-SMS-100: the route collection carries the modeled
  # destinations and their target/table facts. The renderer filters the published
  # records for its target and installs the observed fields.
  {
    pointer = "canonicalRoutes.target";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "a canonical route states the runtime target it belongs to; the renderer slices the published route set by this field and elects no route";
  }

  # FS-310-HDS-040-SDS-010-SMS-101: the ordered policy plan is a canonical
  # collection. The renderer maps it one-to-one into [RoutingPolicyRule]; every
  # field below is a published fact, not a renderer decision.
  {
    pointer = "canonicalPolicyRules.target";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "a policy rule states the runtime target it belongs to; the renderer slices the plan by the same identity it uses for routes";
  }
  {
    pointer = "canonicalPolicyRules.priority";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the model assigns rule ordering; the renderer never picks policy precedence";
  }
  {
    pointer = "canonicalPolicyRules.table";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the table the published rule selects; the renderer never elects a table";
  }
  {
    pointer = "canonicalPolicyRules.iif";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the modeled ingress identity; the renderer resolves it to the name the target realized and fails closed on an unknown ingress";
  }
  {
    pointer = "canonicalPolicyRules.from";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the modeled source scope, when published; the renderer maps it and does not infer a source";
  }
  {
    pointer = "canonicalPolicyRules.family";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the address family the published rule selects; the renderer does not read a family out of address text";
  }
  {
    pointer = "canonicalPolicyRules.suppressPrefixLength";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the modeled main-table suppression; removing it would create an unmodeled bypass";
  }

  # FS-310-HDS-010-SDS-010-SMS-110: the firewall rule set is a canonical
  # collection. The renderer only spells the published pairs, NAT surfaces and
  # runtime address sets as nft text; it does not build policy.
  {
    pointer = "canonicalFirewallRules.target";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the runtime target a firewall slice belongs to; the renderer selects its own slice and does not build a rule set";
  }
  {
    pointer = "canonicalFirewallRules.forwardPairs";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published forwarded pairs; the renderer only resolves interface names and emits the model's decision";
  }
  {
    pointer = "canonicalFirewallRules.inputPairs";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published terminating pairs; the renderer emits them without inventing an input allow";
  }
  {
    pointer = "canonicalFirewallRules.natInterfaces4";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published IPv4 masquerade surfaces; an empty list is modeled no-NAT, not a missing fact";
  }
  {
    pointer = "canonicalFirewallRules.nat4SourcePrefixes";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published IPv4 source scope for masquerade; the renderer does not broaden it";
  }
  {
    pointer = "canonicalFirewallRules.nat6Interfaces";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published IPv6 masquerade surfaces; the renderer does not add an unmodeled NAT66 behavior";
  }
  {
    pointer = "canonicalFirewallRules.nat6SourcePrefixes";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published IPv6 source scope for masquerade; the renderer does not broaden it";
  }
  {
    pointer = "canonicalFirewallRules.runtimeAddressSets";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published runtime address sets a deferred rule names; the renderer does not substitute an address";
  }
  {
    pointer = "canonicalFirewallRules.inputRules";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published ready-made input rules, additive to the pairs; the renderer emits them as given";
  }
  {
    pointer = "canonicalFirewallRules.forwardRules";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published ready-made forward rules, additive to the pairs; the renderer emits them as given";
  }
  {
    pointer = "canonicalFirewallRules.outputRules";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published ready-made output rules; the renderer emits them as given";
  }

  # FS-310-HDS-040-SDS-010-SMS-100: the renderer receives the canonical
  # collections through the validated bundle's collection map. These entries
  # name the map reads; the collection pointers above name the fields of the
  # records they carry. Neither is a raw CPM or peer-renderer read.
  {
    pointer = "canonicalCollections.canonicalSites";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "the validated bundle's site collection, read by the firewall and public-ingress lookups";
  }
  {
    pointer = "canonicalCollections.canonicalPolicyRules";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the validated bundle's policy plan, read by the container renderer";
  }
  {
    pointer = "canonicalCollections.canonicalFirewallRules";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the validated bundle's firewall rule set, read by the container renderer and the firewall module";
  }
]
