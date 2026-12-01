{
  mkRoute,
  routeOutputInterface,
  canonicalPolicyRoutesByInterface ? { },
}:

{
  interfaceName,
  rawRoutesForPolicyTable,
  sourceIfNames,
  tableId,
  tableForOutputIfName ? (_outputIfName: tableId),
  tableForRoute ? (_route: null),
  extraTableForRoute ? (_route: null),
  admittedOutDestinations ? [ ],
  modeledScopedDestinations ? [ ],
}:
let
  rawPolicyRoutes = builtins.concatMap (
    sourceIfName:
    map (route: route // { _s88PolicySourceIfName = sourceIfName; }) (
      rawRoutesForPolicyTable admittedOutDestinations tableId interfaceName sourceIfName
        modeledScopedDestinations
    )
  ) sourceIfNames;
in

let

  keyOfRoute = r: "${toString (r.Table or r.table or "")}|${r.Destination or r.dst or ""}";

  canonicalDevices = builtins.foldl' (
    acc: ifName:
    builtins.foldl' (
      inner: r:
      let
        routeIdentity = keyOfRoute r;
      in
      inner // { ${routeIdentity} = (inner.${routeIdentity} or [ ]) ++ [ ifName ]; }
    ) acc (canonicalPolicyRoutesByInterface.${ifName} or [ ])
  ) { } (builtins.attrNames canonicalPolicyRoutesByInterface);

  foldRouteSet = builtins.foldl' (
    routesAcc: rawRoute:
    let
      sourceIfName = rawRoute._s88PolicySourceIfName;
      outputIfName = routeOutputInterface sourceIfName rawRoute;
      outputTableId = tableForOutputIfName outputIfName;
      routeTableOverride = tableForRoute rawRoute;
      effectiveTableId = if routeTableOverride == null then outputTableId else routeTableOverride;
      renderedRoute = mkRoute (
        (builtins.removeAttrs rawRoute [
          "_s88PolicySourceIfName"
          "_s88ForwardTargetDefault"
        ])
        // {

          table = effectiveTableId;
        }
      );
      extraTableId =
        let
          requested = extraTableForRoute rawRoute;
        in
        if requested == null || requested == effectiveTableId then null else requested;
      extraRoute =
        if renderedRoute == null || extraTableId == null then
          null
        else
          mkRoute (
            (builtins.removeAttrs rawRoute [
              "_s88PolicySourceIfName"
              "_s88ForwardTargetDefault"
            ])
            // {
              table = extraTableId;
            }
          );
      routeKey = if renderedRoute == null then "" else keyOfRoute renderedRoute;
      rawDevices =
        if builtins.hasAttr routeKey canonicalDevices then canonicalDevices.${routeKey} else [ ];
      namedDevices = builtins.attrNames (
        builtins.listToAttrs (
          map (n: {
            name = n;
            value = true;
          }) rawDevices
        )
      );
      installIfName =
        if namedDevices == [ ] then
          interfaceName
        else if builtins.elem outputIfName namedDevices then
          outputIfName
        else if builtins.elem interfaceName namedDevices then
          interfaceName
        else
          null;
      annotatedRoute =
        if renderedRoute == null then
          null
        else
          renderedRoute
          // {
            _s88Multipath = rawRoute.multipath or null;
            _s88Table = effectiveTableId;
          };
      annotatedExtraRoute =
        if extraRoute == null then
          null
        else
          extraRoute
          // {
            _s88Multipath = rawRoute.multipath or null;
            _s88Table = extraTableId;
          };
    in
    if annotatedRoute == null || installIfName == null then
      routesAcc
    else
      routesAcc
      // {
        ${installIfName} =
          (routesAcc.${installIfName} or [ ])
          ++ [ annotatedRoute ]
          ++ (if annotatedExtraRoute != null then [ annotatedExtraRoute ] else [ ]);
      }
  ) { } rawPolicyRoutes;

  routeIdentity =
    route:
    builtins.toJSON (
      builtins.removeAttrs route [
        "_s88Multipath"
        "_s88Table"
      ]
    );
in
builtins.mapAttrs (
  _: routes:
  builtins.attrValues (
    builtins.listToAttrs (
      map (route: {
        name = routeIdentity route;
        value = route;
      }) routes
    )
  )
) foldRouteSet
