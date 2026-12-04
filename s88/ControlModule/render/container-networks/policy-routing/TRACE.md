# Policy Routing CODE Trace

Status: Effective - Change Controlled

This file is the repo-local CODE trace for the NixOS policy-routing
ControlModule package. It explains why each source file exists, which S88 layer
owns it, and which controlled construction specification it implements.

Parent design:

- `FS-310-HDS-010-SDS-010-SMS-130`
- `FS-320-HDS-030-SDS-010-SMS-040`
- `FS-320-HDS-030-SDS-010-SMS-050`
- `FS-370-HDS-010-SDS-010-SMS-120`
- `FS-520-HDS-010-SDS-010-SMS-040`

Dead-code rule: a Nix policy-routing source file that is not listed here is not
traceable CODE. It must either be added here with a specific CMC function and
focused test evidence, or removed.

| CODE SURFACE | S88 LAYER | SPEC TRACE | WHY THIS FUNCTION EXISTS |
| --- | --- | --- | --- |
| `s88/ControlModule/render/container-networks/policy-routing.nix` | Target Renderer -> EquipmentModule route/rule projection -> ControlModule package assembler | `CMC-FUNC-POLICY-ROUTING-010` | Imports the policy-routing submodules and returns the assembled policy-routing artifact set for one rendered NixOS container-network target. |
| `s88/ControlModule/render/container-networks/policy-routing/forwarding-rules.nix` | Target Renderer -> EquipmentModule forwarding accepts -> ControlModule route-selectability classifier | `CMC-FUNC-POLICY-ROUTING-001` | Classifies explicit CPM forwarding accepts before route selection so L4/service-only accepts remain firewall material unless CPM supplies source scope. |
| `s88/ControlModule/render/container-networks/policy-routing/peers.nix` | Target Renderer -> EquipmentModule p2p addressing helpers -> ControlModule peer derivation | `CMC-FUNC-POLICY-ROUTING-004`, `CMC-FUNC-POLICY-ROUTING-005`, `CMC-FUNC-POLICY-ROUTING-009` | Calculates the peer address of explicit `/31` and `/127` interface contracts so route helpers can use modeled point-to-point links without guessing topology. |
| `s88/ControlModule/render/container-networks/policy-routing/policy-only-projection.nix` | Target Renderer -> EquipmentModule policy-only route gate -> ControlModule source authorization | `CMC-FUNC-POLICY-ROUTING-002`, `CMC-FUNC-POLICY-ROUTING-003` | Allows policy-only route projection only for CPM-declared policy-routing sources, preventing route authority from being inferred from arbitrary interfaces. |
| `s88/ControlModule/render/container-networks/policy-routing/route-helpers.nix` | Target Renderer -> EquipmentModule route normalization -> ControlModule route helper library | `CMC-FUNC-POLICY-ROUTING-003`, `CMC-FUNC-POLICY-ROUTING-009` | Normalizes modeled route gateways, connected scopes, policy-only flags, service DNS intents, and output-interface selection for policy-table route projection. |
| `s88/ControlModule/render/container-networks/policy-routing/routes-by-output-interface.nix` | Target Renderer -> EquipmentModule route grouping -> ControlModule output-interface grouping | `CMC-FUNC-POLICY-ROUTING-003`, `CMC-FUNC-POLICY-ROUTING-010` | Groups rendered policy-table routes by output interface while preserving the source ingress used to derive each route candidate. |
| `s88/ControlModule/render/container-networks/policy-routing/rules.nix` | Target Renderer -> EquipmentModule RPDB selectors -> ControlModule static rule emission | `CMC-FUNC-POLICY-ROUTING-006` | Emits static Linux policy rules for unscoped, source-scoped, and destination-scoped selectors without erasing selector identity. |
| `s88/ControlModule/render/container-networks/policy-routing/service-dns-routes.nix` | Target Renderer -> EquipmentModule service DNS route preference -> ControlModule DNS route selector | `CMC-FUNC-POLICY-ROUTING-003` | Prefers explicit service DNS reachability routes over generic routes for the same destination/table so resolver egress follows the modeled DNS lane. |
| `s88/ControlModule/render/container-networks/policy-routing/source-prefixes.nix` | Target Renderer -> EquipmentModule tenant/source prefixes -> ControlModule source prefix resolver | `CMC-FUNC-POLICY-ROUTING-004`, `CMC-FUNC-POLICY-ROUTING-008` | Resolves static and runtime-file source prefixes from CPM tenant prefix ownership and lane ownership for source-scoped policy rules. |
| `s88/ControlModule/render/container-networks/policy-routing/local-origin-dns.nix` | Target Renderer -> EquipmentModule service DNS return path -> ControlModule local-origin route projection | `CMC-FUNC-POLICY-ROUTING-003`, `CMC-FUNC-POLICY-ROUTING-005` | Derives the return route a local resolver needs for its own service address from the modelled DNS role, so the reply to a tenant query leaves by the lane that owns the resolver rather than the default lane. |
| `s88/ControlModule/render/container-networks/policy-routing/multipath-merge.nix` | Target Renderer -> EquipmentModule route merge -> ControlModule duplicate-primitive folding | `CMC-FUNC-POLICY-ROUTING-003`, `CMC-FUNC-POLICY-ROUTING-010` | Folds repeated writes of the *same* primitive (family, table, destination, metric, gateway, preferred source) from one interface into one kernel object, and keeps every route that differs in any of those fields. |
| `s88/ControlModule/render/container-networks/policy-routing/relation-selection-rules.nix` | Target Renderer -> EquipmentModule relation selectors -> ControlModule rule emission | `CMC-FUNC-POLICY-ROUTING-006` | Emits the RPDB selector that binds a relation-declared lane to the table the CPM assigns that lane, keeping the selector scoped to the modelled source rather than to an interface name. |
| `s88/ControlModule/render/container-networks/policy-routing/target-originated-selection.nix` | Target Renderer -> EquipmentModule target-origin authorization -> ControlModule selector gate | `CMC-FUNC-POLICY-ROUTING-002` | Decides whether router-originated traffic may use a policy table from the CPM's own target-originated selection contract, and refuses when only an interface name suggests it. |


| (nuked) | policy construction | FS-310-HDS-040-SDS-010-SMS-101 | The ten modules that built `ip rule` entries and lane route placement are gone: policy is `canonicalPolicyRules` (network-realization-schema b041584) published by CPM and projected by network-realization-model. `policy-routing.nix` maps that collection to systemd-networkd and fails closed with the pointer when a target has policy scope and no plan. |