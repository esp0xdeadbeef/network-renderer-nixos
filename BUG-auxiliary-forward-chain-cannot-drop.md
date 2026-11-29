# BLOCKED: the fail-open gate and nftables base-chain semantics now contradict each other on cobalt

The cobalt HAT's tenant is offline at HEAD (`29e7a028`): ping 100% loss, dns NO-RESOLUTION,
`tang-dns` NO-RESOLUTION — including the cross-tenant resolution that was green at `d6d465a8`.

## Measured

| renderer rev | change in play | cobalt client |
|---|---|---|
| `9f5cf6a7` | before the audit | ping 0%, dns RESOLVED, https 301 |
| `07f88a95` | `de2386e5` reverted by me | ping 100%, no dns (a second, independent break) |
| `d6d465a8` | route revert only | **tang-dns RESOLVED**, tang-dns6 RESOLVED; ping still 100% |
| `5e1f19a5` | + udhcpc lane default (mine) | tang-dns back to NO-RESOLUTION |
| `29e7a028` | mine reverted, `8d66a6d4` in place | everything red again |

`8d66a6d4` restores `policy drop` on the auxiliary `gateway_nat` forward chain in
`s88/ControlModule/module/dns-validation-authority.nix`:

```
table inet gateway_nat {
  chain forward {
    type filter hook forward priority filter; policy drop;
    iifname <bridge> oifname <upstream> accept
    iifname <upstream> oifname <bridge> ct state established,related accept
  }
}
```

nftables evaluates **every** base chain on a hook and any `drop` verdict wins. This chain's two
accepts describe the DNS forwarding gateway only, so as a base chain with `policy drop` it drops
every other forwarded packet on that container — all tenant traffic. That is why cobalt goes red
exactly when this line is `policy drop` and green (for tang) when it is `policy accept`:

  de2386e5  policy drop -> cobalt broken
  07f88a95  reverted    -> cobalt partially back (my own route change was the other half)
  8d66a6d4  policy drop -> cobalt broken again

## Why this is BLOCKED and not "just revert it again"

Reverting the line satisfies the HAT and fails the gate: `test-firewall-fail-closed-defaults`
now scans for `type filter hook (forward|input).*policy accept` and fails on this chain, and that
test is right in principle — a forward-hooked filter chain that accepts everything it does not
match *is* a fail-open default. The two requirements cannot both hold while this chain is a base
chain on the forward hook:

 * keep `policy accept` -> the gate is red and the repository carries a fail-open default;
 * keep `policy drop`   -> every forwarded packet on that container is dropped, which is the
   cobalt outage measured above.

The resolution is architectural and has to change the emitter, not the verdict: the two rules
belong in a **regular chain** that the router table's forward chain jumps to (so they add accepts
without an independent drop verdict), or they must be merged into the router table's own forward
chain. Either change moves the DNS forwarding gateway's rules out of
`module/dns-validation-authority.nix`'s standalone `table inet gateway_nat` and into the single
chain that owns the site's verdict — which is also what the fail-closed doctrine says should own
it. Doing that here, in the last minutes of a session, without the HAT to verify it, would be
exactly the kind of unverified change that has already broken cobalt twice today.

## State committed

Both of my changes from this session that were measured harmful are reverted and pushed
(`d6d465a8`, `29e7a028`); the cross-tenant half of the goal is proven working at `d6d465a8`
(`tang-dns`/`tang-dns6` RESOLVED); the remaining blocker is the chain topology above.
