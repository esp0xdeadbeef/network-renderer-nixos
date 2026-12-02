# Boundary: network-renderer-nixos

Document: Network Renderer NixOS Boundary
Status: Definitive
Owner: Supplier
Source FS: `GAMP/FS/README.md` § "FS-310 Renderer Policy Boundary"
Source SMS: `GAMP/SMS/FS-310-HDS-010-SDS-010-SMS-120.md` (Renderer No-Naming-Inference Module)

This is the input and output contract of this repository, written as explicit
lists. It cites only FS text that exists; it adds none.

## Consumes

The renderer reads these canonical facts and nothing else. Every one is a named
field of the validated canonical realization bundle; each is a direct read, not
a derivation.

| Fact | Where it is read | Path in the bundle |
| --- | --- | --- |
| interface identity | `s88/ControlModule/mapping/container-runtime/model/container-assembly.nix` | `interfaces.<key>` (the modeled interface key, `ifName`, `renderedIfName`, `containerInterfaceName`, `hostInterfaceName`, `interfaceAliases`) |
| interface role record | `s88/ControlModule/firewall/lookup/forwarding-intent/interfaces.nix`, `interface-view.nix` | `interfaces.<key>.roles.{wan,overlay,transit,uplink,localAdapter}` |
| lane membership | `s88/ControlModule/render/container-networks/policy-routing/*` | `interfaces.<key>.backingRef.lane.{access,kind,scope,scopes,tenant,uplink,uplinks,tableId}` |
| policy-routing allocation | `s88/ControlModule/render/container-networks/policy-routing/aggregate.nix` | `interfaces.<key>.policyRoutingAllocation.{tableId,priority,tableRulePriority,dynamicRulePriority,mainSuppressPriority,source}` |
| routes | `s88/ControlModule/render/container-networks/interface-units.nix` | `canonicalRoutes[]` where `route.target` is this runtime target |
| forwarding decision | `s88/ControlModule/firewall/lookup/forwarding-intent/explicit-pairs.nix` | `runtimeTarget.forwarding.{mode,rules[]}` (`fromInterface`, `toInterface`, `action`, `direction`, `connectionState`, `transportAuthority`) |
| NAT intent | `s88/ControlModule/firewall/lookup/forwarding-intent.nix` | `runtimeTarget.natIntent`, `runtimeTarget.egress.nat` |
| DHCP / RA advertisements | `s88/ControlModule/access/lookup/advertisements/authoritative.nix` | `runtimeTarget.advertisements.{dhcp4,dhcpv6,ipv6Ra}[]` |
| DNS resolver facts | `s88/ControlModule/render/containers/dns-services/facts.nix` | `runtimeTarget.services.dns.{forwarders,listen,allowFrom,recursionMode,localZones,policyRouting}` |
| protected reservation set | `s88/ControlModule/access/render/runtime-reservation-materializer.py` | `advertisements.<family>[].reservationSource.{schema,sourceClass,sourceFile}` |
| interface roles on the runtime view | `s88/ControlModule/mapping/container-runtime/interfaces/normalize.nix` | `runtimeTarget.effectiveRuntimeRealization.interfaces.<key>.roles` |
| platform binding | `s88/Unit/physical/attachment-surface.nix` | `platformBinding` (at most one, validated) |

## Must never consume

- `intent.nix`, `inventory.nix`, `inventory-nixos.nix`, any raw source tree
  (`FS-310-HDS-040-SDS-010-SMS-100`).
- Raw CPM (`control_plane_model`) as a semantic input; only the validated
  bundle (`Unit/api/default.nix#canonicalFromCpm` is the sanctioned conversion).
- Any peer renderer's artifacts, and any host/profile file that stands in for a
  modeled fact (`FS-982`).
- A name as truth: an interface name, relation id, `sourceKind`, `backingRef.kind`,
  a lane or tenant name, an example name — used to decide a role, a lane, a
  tenant, a policy table, a forwarding decision, or a DNS egress
  (`FS-310-HDS-010-SDS-010-SMS-120`).
- A default for a modeled fact: `or "core"`, `or {}`, `or false`, `or [ ]` on a
  fact the model publishes.

## Must never emit or derive

- A route, rule, NAT, DNS forwarder, DHCP/RA scope, or policy table the bundle
  did not declare.
- An interface role classified from `sourceKind`, from what an interface is
  *not*, or from its name.
- A name lookup that continues with its first match, or with the name it was
  given.
- An interface token, lane, tenant or policy table that did not resolve to
  exactly one modeled record.
- A forwarding or NAT authority defaulted on (or converted to a denial) when the
  model is silent.
- A field recovered by slicing a canonical identity.

## Fails closed

Every case below names the diagnostic that must be raised. A missing,
ambiguous, or extra fact is a failure, never a repair.

| Condition | Diagnostic |
| --- | --- |
| missing `roles.<role>` for one of this node's interfaces | `FS-310-HDS-010-SDS-010-SMS-120: interface '<if>' carries no explicit roles.<role> fact ...` |
| role, lane or tenant selected by a name pattern | `FS-310-HDS-010-SDS-010-SMS-120 [role-from-name]` |
| role produced by an exclusion | `FS-310-HDS-010-SDS-010-SMS-120 [membership-by-exclusion]` |
| lookup answered with its first match / raw name | `FS-310-HDS-010-SDS-010-SMS-120 [ambiguous-lookup]` |
| interface token resolved to nothing | `FS-310-HDS-010-SDS-010-SMS-120 [token-passthrough]` |
| forwarding/NAT authority defaulted on | `FS-310-HDS-010-SDS-010-SMS-120 [authority-default]` |
| canonical identity sliced for a field | `FS-310-HDS-010-SDS-010-SMS-120 [identity-split]` |
| lane publishes a table its routes do not install | `FS-310-HDS-010-SDS-010-SMS-120: lane '<lane>' ... the renderer will not reconcile the two by choosing one` |
| missing policy-routing allocation | `FS-310-HDS-010-SDS-010-SMS-130: ... lacks CPM policyRoutingAllocation` |
| missing `policyRoutingSources` / `networkBehavior` | `FS-310-HDS-020-SDS-010-SMS-060` |
| bundle not validated | `NR_RENDERER_BUNDLE_UNVALIDATED` (`FS-310-HDS-040-SDS-010-SMS-100`) |
| unvalidated platform binding | `NR_PLATFORM_BINDING_UNVALIDATED` (`FS-310-HDS-040-SDS-010-SMS-100`) |
| incomplete advertisement data | `FS-310-HDS-010-SDS-010-SMS-110` |
| unauthorized forwarding rule | `FS-310-HDS-010-SDS-010-SMS-130: ... transportAuthority.admissible = false` |
| self-referential DNS forwarder | `DNS_RENDERER_CONTRACT_DIVERGENCE` (`FS-540-HDS-010-SDS-010-SMS-035`) |
| protected reservation record invalid | `diagnostic.runtime-reservation-secret-record-invalid` (`FS-970-HDS-010-SDS-010-SMS-010`) |
| surface the target cannot express | `surface-class-not-expressible` limitation (`FS-320-HDS-050-SDS-010-SMS-010`) |

## Where this contract is tested

- `tests/FS-310-HDS-010-SDS-010-SMS-120-s88-name-resolution.sh` — every
  name-resolving site of `s88/`, seven seeded predicates, no waiver file.
- `tests/FS-310-HDS-010-SDS-010-SMS-120-renderer.sh` — `builtins.match`
  classification.
- `scripts/no-inference-guard.sh` — identity splitting, name prefixes,
  `or "<literal>"` defaults (blocking flake check).
- `tests/FS-310-HDS-040-SDS-010-SMS-100.sh` — canonical-only consumption gate.
