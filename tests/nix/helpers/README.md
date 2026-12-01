# `tests/nix/helpers`: the model and render builders the cases share

Every Nix helper a test case needs to get from a fixture (`intent.nix` +
`inventory-nixos.nix`) to a control plane, a canonical bundle, a rendered host or
a rendered container lives here. They were separate files under `tests/nix/`
before, and each spelled the artifact envelope itself.

| helper | returns | use it for |
|---|---|---|
| `model-from-paths.nix` | `{ cpm, bundle, canonical, canonicalRoutes, runtimeTargets, targetFor, routesFor, routesForDst, canonicalRoutesMaterialize, buildForBox, buildHostFromControlPlane, ... }` | any case that must compare a render against the model it came from |
| `realize.nix` | the validated bundle for one CPM artifact | a case that already built a control plane and only needs the projection |
| `realize-canonical.nix` | `bundle.canonical` (the canonical collections) | a case passing `canonicalCollections` into `renderer.hostModule` / `buildHostFromControlPlane` |
| `build-containers-from-paths.nix` | `{ <containerName> = <nixos config>; }` | a case evaluating one box's containers |
| `build-host-from-paths.nix` | `hostBuild // { bundle; canonicalCollections; }` | a case evaluating a rendered host |
| `build-cpm-from-paths.nix` | the control-plane artifact (what `nix eval --json --file` prints) | fixtures cut from a control plane |

## Rules

- **One evaluation.** A case that asserts on the model must build the config and
  read the model from the same helper call, not from a second evaluation that can
  drift. `model-from-paths.nix` is that single evaluation.
- **Do not hardcode what the model publishes.** Tables, next hops and
  destination sets are model facts. Use `routesForDst` / `canonicalRoutesMaterialize`
  instead of writing a number into a predicate; a hardcoded hop goes stale the
  moment the fixture changes, and the failure then reads as a renderer bug.
- **No invention.** These helpers only project and render what the control plane
  and the realization schema publish. A helper that derives a value the model does
  not carry is a renderer-in-reverse; add the fact upstream instead.
- `targetFor <containerName>` is the realization model's own mapping
  (`canonicalRuntimeTargets.targets[].logicalNode.name`). It fails closed on
  ambiguity rather than picking one.
