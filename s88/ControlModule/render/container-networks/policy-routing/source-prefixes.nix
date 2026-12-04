{
  lib,
  containerModel,
}:

let
  # THE MODEL NAMES THE PREFIXES AN INGRESS SELECTS. THIS FILE MAPPERS THEM.
  #
  # It used to decide them: `scopeForAccess` matched a lane's access name against
  # `containerModel.site.tenantPrefixOwners`, and when that found nothing the file
  # fell through to `allTenantsScope` (every tenant prefix) or to a
  # `sourceKind == "p2p"` branch. Each branch was the renderer answering "which
  # access is this?" and "what kind of box is this?" -- questions only the model
  # may answer. Measured consequences on the FS-380-...-050 lab: the downstream
  # selector's client ingress carried no `From`, and the branch that handed every
  # tenant prefix to an interface attached a tenant's rules to whichever
  # interfaces could route it.
  #
  # `policyRoutingSourcePrefixes` is the model's answer: family + prefix per
  # rendered interface, published by network-control-plane-model (3d7b742). A
  # consumer reads it; when it is absent the renderer fails closed with a named
  # diagnostic instead of choosing a scope.
  modelled =
    if builtins.isAttrs (containerModel.policyRoutingSourcePrefixes or null) then
      containerModel.policyRoutingSourcePrefixes
    else
      null;

  # A MODELLED PREFIX IS EITHER STATIC OR READ FROM A PROVIDER FILE.
  #
  # Both are named in the model: `prefix` for an address it knows, `sourceFile`
  # for one that does not exist until the provider writes it. The renderer maps
  # whichever field the model states and rejects an entry that states neither.
  emptyScope = {
    staticPrefixes = [ ];
    sourceFiles = [ ];
  };

  entryFor =
    renderedInterfaceName: entry:
    if !builtins.isAttrs entry then
      throw "FS-380-HDS-020-SDS-010-SMS-050: policyRoutingSourcePrefixes.${renderedInterfaceName} entry must be an attribute set (got ${builtins.toJSON entry})"
    else if !(builtins.isInt (entry.family or null)) then
      throw "FS-380-HDS-020-SDS-010-SMS-050: policyRoutingSourcePrefixes.${renderedInterfaceName} entry publishes no integer family (got ${builtins.toJSON entry})"
    else if builtins.isString (entry.sourceFile or null) then
      {
        kind = "sourceFile";
        inherit (entry) family sourceFile;
      }
    else if builtins.isString (entry.prefix or null) then
      {
        kind = "static";
        inherit (entry) family prefix;
      }
    else
      throw "FS-380-HDS-020-SDS-010-SMS-050: policyRoutingSourcePrefixes.${renderedInterfaceName} entry states neither a prefix nor a sourceFile (got ${builtins.toJSON entry})";
in
{
  # NOTHING IS A VALID ANSWER; A GUESS IS NOT.
  #
  # When the model names no source prefixes for an interface, the renderer emits
  # no source-scoped rule for it. It does not fall back to another interface's
  # scope, to every tenant prefix, or to a branch on the interface's kind -- those
  # were all the renderer answering a question only the model may answer.
  forInterface =
    renderedInterfaceName:
    if modelled == null then
      emptyScope
    else
      let
        entries = modelled.${renderedInterfaceName} or null;
      in
      if !(builtins.isList entries) then
        emptyScope
      else
        let
          mapped = map (entry: entryFor renderedInterfaceName entry) entries;
        in
        {
          staticPrefixes = map (entry: { inherit (entry) family prefix; }) (
            builtins.filter (entry: entry.kind == "static") mapped
          );
          sourceFiles = map (entry: { inherit (entry) family sourceFile; }) (
            builtins.filter (entry: entry.kind == "sourceFile") mapped
          );
        };
}
