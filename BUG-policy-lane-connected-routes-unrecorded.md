# BUG: the policy node renders per-lane connected routes the bundle does not publish

`FS-310-HDS-020-SDS-010-SMS-060` is still red in the local suite, and after measuring both
directions of the dedupe key the cause is not the key — it is that the policy node installs
fabric link prefixes into its per-lane tables without a canonical record naming them.

## Measured

Fixture `tests/fixtures/s-router-overlay-dns-lane-policy`, container `s-router-policy`,
rendered by `tests/FS-310-HDS-020-SDS-010-SMS-060.sh`:

```
s-router-policy|4|1002|10.10.0.0/31|50   claimed by ens4, ens6, ens9
s-router-policy|4|1006|10.10.0.0/31|50   claimed by ens4, ens6, ens9
s-router-policy|4|1002|10.20.15.0/24|50  claimed by ens4, ens6, ens9
(13 groups in total across the policy node and the upstream selector)
```

The bundle for that fixture publishes `10.10.0.0/31` exactly twice, both on the access-admin
and downstream-selector targets:

```
{ target = esp0xdeadbeef-site-a-s-router-access-admin;
  iface  = p2p-s-router-access-admin-s-router-downstream-selector;
  runtime = "transit"; dst = "10.10.0.0/31"; policyOnly = null }
{ target = esp0xdeadbeef-site-a-s-router-access-admin;
  iface  = p2p-s-router-access-admin-s-router-downstream-selector;
  runtime = "transit"; dst = "10.10.0.0/31"; policyOnly = true;
  reason = "policy-table-internal-reachability" }
{ same two records on target esp0xdeadbeef-site-a-s-router-downstream-selector,
  runtime = "access-admin" }
```

Nothing names `s-router-policy` for that prefix, and nothing names `ens4`/`ens6`/`ens9`.
So the three routes the policy node renders — in tables 1002, 1004 and 1006 — are
**invented**: the renderer's per-lane connected-route projection copies a link prefix into
every lane table it can reach.

## Why the test reports "duplicate" and not "invented"

The check's `invented` predicate looks only at default routes:

```nix
invented = builtins.filter (r: builtins.elem r.dst [ "0.0.0.0/0" "::/0" ])
  (builtins.filter (r: !(hasCanonical r)) rendered);
```

so a non-default prefix with no model record is not reported as invented — it shows up only
through the duplicate predicate, as the same record-free prefix appearing on several lanes.
Both symptoms have one cause.

## What a fix looks like

The per-lane connected route (`policy-table-internal-reachability`) has to be *published* by
the CPM for the target that installs it, or the renderer has to stop projecting a link prefix
into tables the model did not name. The previous two attempts at the dedupe key (4494ff1f,
reverted in db0e8361) are the evidence that the key is the wrong lever: with
`(table, dst, metric)` the duplicates vanish and FS-540-040 breaks, because the DNS policy pair
is two routes that differ by gateway.

Not attempted here, deliberately: loosening `invented` to non-default prefixes would turn this
into a red the same day, which is correct, but the fix belongs to the projection that creates
the records, not to the check.
