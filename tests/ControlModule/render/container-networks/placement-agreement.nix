{ lib }:

let
  placeOf = route: {
    table = route.Table or route.table or null;
    dst = route.Destination or route.dst or null;
    gateway = route.Gateway or route.gateway or null;
    metric = route.Metric or route.metric or null;
  };

  identityWithoutTable =
    place: "${toString place.dst}|${toString place.gateway}|${toString place.metric}";

  disagreements =
    {
      canonicalRoutes ? [ ],
      derivedRoutes ? [ ],
    }:
    let
      canonicalPlaces = map placeOf (lib.filter builtins.isAttrs canonicalRoutes);
      derivedPlaces = map placeOf (lib.filter builtins.isAttrs derivedRoutes);
    in
    builtins.concatMap (
      derived:
      map (canonical: { inherit derived canonical; }) (
        builtins.filter (
          canonical:
          canonical.dst != null
          && identityWithoutTable canonical == identityWithoutTable derived
          && canonical.table != derived.table
        ) canonicalPlaces
      )
    ) (builtins.filter (place: place.dst != null) derivedPlaces);
in
{
  inherit disagreements placeOf;

  assertAgrees =
    {
      ifName,
      canonicalRoutes ? [ ],
      derivedRoutes ? [ ],
    }:
    let
      found = disagreements { inherit canonicalRoutes derivedRoutes; };
    in
    if found == [ ] then
      true
    else
      let
        first = builtins.head found;
        d = first.derived;
        c = first.canonical;
      in
      throw "FS-310-HDS-020-SDS-010-SMS-060: a rendered route's place disagrees with the canonical record. Route identity (interface, table, dst, gateway, metric): rendered ('${ifName}', ${toString d.table}, '${toString d.dst}', '${toString d.gateway}', '${toString d.metric}') vs canonical ('${ifName}', ${toString c.table}, '${toString c.dst}', '${toString c.gateway}', '${toString c.metric}'). The renderer recomputed the output interface and table and then appended the canonical record beside the derived copy, so one model route becomes two target primitives in two tables. A renderer may not choose a route's table or lane occurrence. ${builtins.toString (builtins.length found)} disagreement(s) on interface '${ifName}'.";
}
