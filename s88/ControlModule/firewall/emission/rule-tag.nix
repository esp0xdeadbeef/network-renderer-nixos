{ lib }:

let

  nftCommentLimit = 128;

  escapeComment = value: builtins.replaceStrings [ "\\" "\"" ] [ "\\\\" "\\\"" ] value;

  sanitize = value: builtins.replaceStrings [ "\n" "\r" "\t" "\\" "\"" ] [ " " " " " " "" "" ] value;

  truncate = value: builtins.substring 0 nftCommentLimit value;

  normalizedText = text: builtins.replaceStrings [ "  " "\t" ] [ " " " " ] (sanitize text);

  shortHash = text: builtins.substring 0 12 (builtins.hashString "sha256" (normalizedText text));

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
        hasLabel = rule ? label && builtins.isString rule.label && rule.label != "";
        generatedTag = makeTag scope rule.id ordinal;
        comment =
          if hasLabel then

            truncate (sanitize rule.label)
          else if builtins.stringLength generatedTag <= nftCommentLimit then
            generatedTag
          else
            throw "s88/ControlModule/firewall/emission/rule-tag.nix: nft rule tag exceeds ${toString nftCommentLimit} bytes: ${generatedTag}";
      in
      {
        inherit (rule) id;
        inherit ordinal;
        tag = generatedTag;
        inherit comment;
        line = "${rule.text} comment \"${escapeComment comment}\"";
      }
    ) sorted;

  manifestOf =
    scope: tagged:
    map (rule: {
      chain = scope;
      inherit (rule) id ordinal comment;

      ruleNumber = rule.ordinal;
    }) tagged;
in
{
  inherit
    escapeComment
    nftCommentLimit
    shortHash
    normalizedText
    makeTag
    assignChain
    manifestOf
    ;
}
