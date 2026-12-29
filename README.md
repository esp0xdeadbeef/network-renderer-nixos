# network-renderer-nixos

NixOS renderer: consumes one validated canonical bundle (plus optional validated platform binding) and produces a NixOS configuration attribute set (networkd, containers, nftables firewall/NAT, DNS/DHCP/RA, routes, ingress, overlays, secrets, state).

## Contract

The authoritative requirements and ownership matrix are in the canonical FS:
`network-codex-agent/GAMP/FS/README.md`. This repository's FS coverage:
FS-110 FS-150 FS-161 FS-168 FS-169 FS-210 FS-230 FS-260 FS-310 FS-320 FS-321 FS-322 FS-770 FS-982 FS-992

Every renderer/model layer consumes only its declared upstream contract (one
validated canonical realization bundle plus optional validated platform binding
for renderers); raw intent/inventory/CPM authority is never a renderer input.
Invalid, partial or ambiguous input fails visibly at the owning layer. Outputs
are deterministic and fail closed.

## API / usage

`libBySystem.<system>.renderer.canonical.hostModule` (NixOS module), `.canonical.hostConfiguration` (evaluated config attrset for tests), `.canonical.validateInput`; content-addressed cache wrapper `scripts/render-cache.sh`.

## Tests

```bash
./run-all-tests.sh
```

The suite is FS-driven and lives in `tests/`:
`tests/test_firewall_contract.sh tests/test_nixos_render_contract.sh tests/test_render_cache.sh`.
