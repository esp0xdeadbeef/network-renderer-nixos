{
  lib,
  renderedInterfaceNames,
  routesByInterface,
  canonicalRoutes ? [ ],
}:
let
  renderedNameOf =
    ifName:
    let
      rendered = renderedInterfaceNames.${ifName} or null;
    in
    if builtins.isString rendered && rendered != "" then rendered else ifName;

  isPolicyTable = route: builtins.isInt (route.Table or null) && route.Table != 254;

  keyOf =
    route:
    let
      dst = route.Destination or null;
      family = if builtins.isString dst && lib.hasInfix ":" dst then 6 else 4;
    in
    if !(builtins.isString dst) then
      null
    else
      "${toString family}|${toString route.Table}|${dst}|${toString (route.Metric or 0)}";

  modelledInterfaceFor =
    route:
    let
      dst = route.Destination or null;
      family = if builtins.isString dst && lib.hasInfix ":" dst then 6 else 4;
      hits = builtins.filter (
        c:
        (c.dst or null) == dst
        && (if builtins.isString (c.dst or null) && lib.hasInfix ":" c.dst then 6 else 4) == family
      ) canonicalRoutes;
      names = lib.unique (
        builtins.filter builtins.isString (
          map (c: if builtins.isString (c.runtimeIfName or null) then c.runtimeIfName else null) hits
        )
      );
    in
    if builtins.length names == 1 then builtins.head names else null;

  entries = builtins.concatLists (
    map (
      ifName:
      let
        rendered = renderedNameOf ifName;
      in
      map (route: {
        inherit ifName rendered route;
        key = keyOf route;
      }) (lib.filter isPolicyTable (routesByInterface.${ifName} or [ ]))
    ) (builtins.attrNames routesByInterface)
  );

  keyed = builtins.filter (e: e.key != null) entries;
  unkeyed = builtins.filter (e: e.key == null) entries;

  groups = lib.groupBy (e: e.key) keyed;

  keepFor =
    group:
    let
      modelled = modelledInterfaceFor (builtins.head group).route;
      preferred = builtins.filter (e: e.rendered == modelled) group;
    in
    if preferred != [ ] then
      (builtins.head preferred).ifName
    else
      (builtins.head (lib.sort (a: b: a.rendered < b.rendered) group)).ifName;

  kept = builtins.attrValues (builtins.mapAttrs (_: group: keepFor group) groups);

  keptEntries = builtins.filter (e: builtins.elem e.ifName kept) keyed;
  all = keptEntries ++ unkeyed;
in
builtins.mapAttrs (
  ifName: _: map (e: e.route) (builtins.filter (e: e.ifName == ifName) all)
) routesByInterface
