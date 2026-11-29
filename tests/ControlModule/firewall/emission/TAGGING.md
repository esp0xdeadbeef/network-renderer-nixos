# nft rule tagging and numbering

Why this document lives in Markdown: the repository pre-commit hook strips every
`#` comment from staged `.nix` files, so a contract written inside
`rule-tag.nix` does not survive a commit.

Implementation: `rule-tag.nix` (contract) and `render-ruleset.nix` (emitter).
Test: `tests/test-nft-rule-tagging.sh`.

## The defect this replaces

The emitter concatenated rule strings and passed them through `lib.unique`, so
a rule's only identity was its rendered text.

* A rule whose source had no comment was emitted with **no comment at all**
  (`iifname "eth0" oifname "eth1" accept`), so it could not be identified in
  `nft list ruleset`.
* The emitter's own rules (`iifname "lo" accept`, `ct state invalid drop`, ...)
  were written untagged and *outside* the numbered set, so every model rule was
  offset from its nft rule number.
* `lib.unique` collapsed distinct relations that rendered identically, so the
  rendered rule count stopped being a function of the model.
* The NAT masquerade derived from `natInterfaces` and the MSS clamp rules in the
  mangle table were pasted in as raw text: the only untagged lines in those
  tables.

## The contract

For every rule, in every chain (filter input/forward/output, nat prerouting and
postrouting for v4 and v6, mangle):

1. **Position is the rule number.** `ordinal` is the 1-based position of the
   rule in its chain, including the rules the emitter writes itself. That is the
   number nft reports for the rule.
2. **Every rule is identified.** A rule with a label keeps the label as its nft
   comment, verbatim (including the historical 128-byte truncation), so existing
   `comment "..."` assertions and operator habits keep working. A rule with no
   label gets a generated `<scope>:<id>#<ordinal>` comment instead. `nft` allows
   one comment per rule, so no rule carries two.
3. **Ids are stable and distinguishing.** A caller-supplied model id wins;
   otherwise the id is a hash of the whole rule body, not just the interfaces, so
   two rules that differ only by their match clause stay distinct.
4. **Order is the model's, not the renderer's.** nft is first-match-wins, so the
   order of a chain is policy. Rules are numbered in the order the caller gives
   them, which is model order (the policy layer sorts relations by declared
   priority). The renderer never sorts by text or id.
5. **The renderer does not deduplicate.** Collapsing duplicate model facts is
   NFM/CPM's responsibility. A duplicated fact is visible as two numbered rules.
6. **The manifest is authoritative.** `emit = "manifest"` (or `"both"`) returns
   `(chain, id, ordinal, ruleNumber, comment)` produced from the same list that is
   rendered, so the manifest cannot disagree with the ruleset, and a rule number
   resolves without parsing nft output. `emit` defaults to `"ruleset"`, so
   existing callers are unaffected.

## Why order moved out of the renderer

An earlier version of this work sorted each chain by rule id so ordinals would be
reproducible. That was both a layering error and a security regression: measured
on the `s-router-overlay-dns-lane-policy` fixture, the renderer emitted

```
allow-branch-to-wan        (priority 100)
allow-branch-to-east-west  (priority 110)
allow-branch-dns-to-...    (priority  89)
deny-branch-dns-to-wan     (priority  90)
```

so a broad accept the model placed after a deny now preceded it and the deny
could no longer match. After the fix the forward-chain priorities are
non-decreasing again: 89, 90, 100, 110, 114, 115, 116, 120, 121.

## Measured behaviour

`tests/test-nft-rule-tagging.sh` asserts manifest count equals rendered rule
count, zero untagged rules, ordinals contiguous from 1 per chain, rule identity
stable when an unrelated relation is inserted, byte-identical re-render, the deny
stays before the allow it precedes in the model, and a duplicate fact yields two
rules.

On the `s-router-overlay-dns-lane-policy` fixture: 104 rules, 0 untagged, accepted
by `nft -c -f`; loaded into a network namespace, per-position comment and verdict
are identical to the rendered file and all 101 curated labels are preserved.
