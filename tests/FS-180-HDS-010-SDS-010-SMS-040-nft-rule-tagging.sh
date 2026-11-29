#!/usr/bin/env bash
# GAMP-ID: FS-180-HDS-010-SDS-010-SMS-040
# GAMP-SCOPE: construction-test
#
# The firewall tagging contract.
#
# This test exists because the ruleset emitter used to concatenate rule strings
# and pass them through `lib.unique`, so a rule's only identity was its rendered
# text: rules whose source had no comment were emitted untagged, `nft -a` rule
# numbers could not be mapped back to the model, and adding an unrelated
# relation renumbered the chain. Each assertion below pins one clause of the
# contract documented in
# s88/ControlModule/firewall/emission/rule-tag.nix.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

fail() {
  echo "FAIL nft-rule-tagging: $*" >&2
  exit 1
}

result="$(
  REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
    let
      root = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + root);
      lib = flake.inputs.nixpkgs.lib;
      render = import (root + "/s88/ControlModule/firewall/emission/render-ruleset.nix") {
        inherit lib;
      };

      pairLabelled = {
        "in" = [ "eth0" ];
        out = [ "eth1" ];
        match = "meta l4proto tcp";
        comment = "labelled-tcp";
      };
      pairAnonymous = {
        "in" = [ "eth0" ];
        out = [ "eth1" ];
        match = "meta l4proto udp";
      };
      pairSecond = {
        "in" = [ "eth2" ];
        out = [ "eth1" ];
        match = "meta l4proto udp";
      };
      # Sorts before the others, so it is the rule used to prove that adding an
      # unrelated relation does not renumber anything.
      pairInserted = {
        "in" = [ "eth0" ];
        out = [ "eth1" ];
        match = "meta l4proto sctp";
      };

      args = extraPairs: {
        forwardPairs = [ pairLabelled pairAnonymous pairSecond ] ++ extraPairs;
        forwardRules = [ "iifname \"eth7\" oifname \"eth8\" accept comment \"raw-label\"" ];
        inputRules = [ "iifname \"eth9\" accept condition-state established" ];
        natInterfaces = [ "wan0" ];
        natPostroutingRules4 = [ "oifname \"wan0\" masquerade" ];
        clampMssInterfaces = [ "wan0" "ppp1" ];
        clampMssMtuByName = { ppp1 = 1492; };
      };

      before = render ((args [ ]) // { emit = "both"; });
      after = render ((args [ pairInserted ]) // { emit = "both"; });

      # Rule lines of the ruleset, i.e. the lines inside a chain that actually
      # describe a verdict. Chain headers and brace lines are excluded.
      ruleLines =
        text:
        lib.filter (
          line:
          let
            trimmed = lib.trim line;
          in
          trimmed != ""
          && !(lib.hasPrefix "type " trimmed)
          && !(lib.hasPrefix "chain " trimmed)
          && !(lib.hasPrefix "table " trimmed)
          && trimmed != "}"
        ) (lib.splitString "\n" text);

      # A rule is identified when it carries a comment. nft permits exactly one
      # comment per rule, so "has a comment" is the whole test.
      untagged = lib.filter (line: !(lib.hasInfix "comment \"" line)) (ruleLines before.ruleset);

      # Ordinals must run 1..n with no gaps and no repeats, per chain, which is
      # what makes an ordinal equal to the nft rule number.
      ordinalsAreContiguous =
        manifest:
        let
          chains = lib.unique (map (rule: rule.chain) manifest);
          ordinalsFor = chain: map (rule: rule.ruleNumber) (lib.filter (rule: rule.chain == chain) manifest);
          contiguous =
            chain:
            let
              numbers = lib.sort (a: b: a < b) (ordinalsFor chain);
              expected = lib.range 1 (builtins.length numbers);
            in
            numbers == expected;
        in
        lib.all contiguous chains;

      # nft rule numbers are positions, so inserting a rule that sorts earlier
      # necessarily shifts the rules after it -- that is a property of nft, not a
      # defect. What must hold is that a rule keeps its identity is stable: the same
      # model fact keeps the same id, and no unrelated rule acquires or loses
      # one. Without that, a shifted number cannot be followed.
      identityStable =
        let
          ids = manifest: map (rule: "${rule.chain}\u0000${rule.id}") manifest;
          beforeIds = ids before.manifest;
          afterIds = ids after.manifest;
          preserved = lib.all (id: builtins.elem id afterIds) beforeIds;
          added = lib.subtractLists beforeIds afterIds;
        in
        preserved && builtins.length added == 1;

      # Rendering the same model twice must give byte-identical output, or a rule
      # number means nothing across two runs.
      deterministic = render ((args [ ]) // { emit = "both"; }) == before;

      orderProbeBlocks = render {
        emit = "ruleset";
        forwardPairs = [
          { "in" = [ "eth0" ]; out = [ "eth1" ]; action = "deny"; match = "meta l4proto tcp tcp dport { 53 }"; comment = "deny-first"; }
          { "in" = [ "eth0" ]; out = [ "eth1" ]; action = "allow"; match = "meta l4proto tcp"; comment = "allow-second"; }
        ];
      };
      denyBeforeAllow =
        let
          lines = lib.splitString "\n" orderProbeBlocks;
          denyAt = lib.lists.findFirstIndex (line: lib.hasInfix "deny-first" line) null lines;
          allowAt = lib.lists.findFirstIndex (line: lib.hasInfix "allow-second" line) null lines;
        in
        denyAt != null && allowAt != null && denyAt < allowAt;

      duplicateFact = render { emit = "manifest"; forwardPairs = [ pairLabelled pairLabelled ]; };
      singleFact = render { emit = "manifest"; forwardPairs = [ pairLabelled ]; };
      duplicateRuleset = render { emit = "ruleset"; forwardPairs = [ pairLabelled pairLabelled ]; };
    in
    {
      renderedRuleCount = builtins.length (ruleLines before.ruleset);
      manifestRuleCount = builtins.length before.manifest;
      untaggedCount = builtins.length untagged;
      untaggedSample = lib.take 5 untagged;
      ordinalsContiguous = ordinalsAreContiguous before.manifest;
      identityStable = identityStable;
      deterministic = deterministic;
      forwardCountOne = builtins.length (lib.filter (rule: rule.chain == "fw-fwd") singleFact);
      forwardCountDuplicate = builtins.length (lib.filter (rule: rule.chain == "fw-fwd") duplicateFact);
      duplicateLabelPreserved = lib.hasInfix "comment \"labelled-tcp\"" duplicateRuleset;
      denyBeforeAllow = denyBeforeAllow;
    }
  '
)" || fail "nix eval of the tagging probe failed"

get() {
  local file
  file="$(mktemp)"
  printf '%s' "${result}" >"${file}"
  _jq -r ".$1" "${file}"
  rm -f "${file}"
}

rendered="$(get renderedRuleCount)"
manifest_count="$(get manifestRuleCount)"
untagged="$(get untaggedCount)"

# 1. Every rendered rule appears in the manifest, once.
[[ "${rendered}" -gt 0 ]] || fail "probe rendered no rules"
[[ "${rendered}" -eq "${manifest_count}" ]] \
  || fail "manifest lists ${manifest_count} rules but the ruleset has ${rendered}"

# 2. No rule is anonymous.
if [[ "${untagged}" -ne 0 ]]; then
  echo "untagged rules:" >&2
  printf '%s' "${result}" | _jq -c '.untaggedSample' >&2
  fail "${untagged} rendered rule(s) carry no identifying comment"
fi

# 3. Ordinals are contiguous from 1 per chain, so ordinal == nft rule number.
[[ "$(get ordinalsContiguous)" == "true" ]] \
  || fail "chain ordinals are not contiguous from 1, so they are not nft rule numbers"

# 4. Rule identity survives insertion, and rendering is deterministic.
[[ "$(get identityStable)" == "true" ]] \
  || fail "rule identity was not preserved when an unrelated relation was added"
[[ "$(get deterministic)" == "true" ]] \
  || fail "the same model rendered two different rulesets"

# 5. The renderer does not reorder the chain. nft is first-match-wins, so the
# order is policy; sorting by text or id can move a deny behind an accept the
# model placed after it.
[[ "$(get denyBeforeAllow)" == "true" ]] \
  || fail "renderer reordered the chain: a deny the model listed first no longer precedes the allow"

# 6. The renderer does not deduplicate: that is NFM/CPM's job.
one="$(get forwardCountOne)"
duplicate="$(get forwardCountDuplicate)"
[[ "${duplicate}" -eq "$((one + 1))" ]] \
  || fail "renderer collapsed a duplicate model fact (1 pair -> ${one} rules, 2 pairs -> ${duplicate} rules); deduplication belongs in NFM/CPM"
[[ "$(get duplicateLabelPreserved)" == "true" ]] \
  || fail "duplicate facts lost their label in the rendered ruleset"

pass "nft-rule-tagging: every rule identified, ordinals are nft rule numbers, model order preserved, no renderer-side deduplication"
