{ lib }:

let
  asList = value: if value == null then [ ] else if builtins.isList value then value else [ value ];
  asStringList = value: lib.filter builtins.isString (asList value);
  sortedStrings =
    values:
    lib.sort builtins.lessThan (
      lib.unique (lib.filter (value: builtins.isString value && value != "") values)
    );
  attrPathOrNull =
    attrs: path:
    if path == [ ] then
      attrs
    else if !builtins.isAttrs attrs then
      null
    else
      let
        key = builtins.head path;
        rest = builtins.tail path;
      in
      if builtins.hasAttr key attrs then attrPathOrNull attrs.${key} rest else null;
  valuesFromPaths =
    { roots, paths }:
    lib.concatMap
      (path:
        lib.concatMap
          (root:
            let
              value = attrPathOrNull root path;
            in
            if value == null then [ ] else [ value ])
          roots)
      paths;
  attrOr = attrs: name: fallback: if builtins.isAttrs attrs && builtins.hasAttr name attrs then attrs.${name} else fallback;
in
{
  inherit
    asList
    asStringList
    sortedStrings
    attrPathOrNull
    valuesFromPaths
    attrOr
    ;
}
