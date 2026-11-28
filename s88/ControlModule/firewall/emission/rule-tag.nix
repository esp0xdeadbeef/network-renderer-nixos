{ lib }:

let
  nftCommentLimit = 128;

  escapeComment = value: builtins.replaceStrings [ "\\" "\"" ] [ "\\\\" "\\\"" ] value;

  sanitize =
    value:
    builtins.replaceStrings [ "\n" "\r" "\t" ] [ " " " " " " ] (
      builtins.replaceStrings [ "\\" "\"" ] [ "" "" ] value
    );

  normalizedText = text: builtins.replaceStrings [ "  " "\t" ] [ " " " " ] (sanitize text);

  shortHash =
    text:
    let
      hashed = builtins.hashString "sha256" (normalizedText text);
    in
    builtins.substring 0 12 hashed;

  makeTag =
    scope: id: ordinal:
    "${sanitize scope}:${sanitize id}#${toString ordinal}";

  assignChain =
    scope: rules:
    let
      keyed = map (rule: rule // { _sortKey = "${rule.orderKey}\u0000${rule.text}"; }) rules;
      sorted = lib.sort (left: right: builtins.lessThan left._sortKey right._sortKey) keyed;
    in
    lib.imap0 (
      index: rule:
      let
        ordinal = index + 1;
        tag = makeTag scope rule.id ordinal;
      in
      {
        inherit (rule) id text ordinal;
        tag = tag;
        line = "${rule.text} comment \"${escapeComment tag}\"";
      }
    ) sorted;

  assertTagFits =
    tag:
    if builtins.stringLength tag <= nftCommentLimit then
      tag
    else
      throw "s88/ControlModule/firewall/emission/rule-tag.nix: nft rule tag exceeds ${toString nftCommentLimit} bytes (${toString (builtins.stringLength tag)}): ${tag}";

  tagChain =
    scope: rules: map (rule: rule // { tag = assertTagFits rule.tag; }) (assignChain scope rules);
in
{
  inherit
    escapeComment
    nftCommentLimit
    shortHash
    normalizedText
    makeTag
    tagChain
    ;
}
