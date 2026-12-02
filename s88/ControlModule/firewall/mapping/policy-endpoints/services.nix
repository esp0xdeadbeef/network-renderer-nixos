{ lib
, currentSite
, communicationContract
, ownership
, tenantInterfaceByName
, tenantInterfacesByName
, common
,
}:

let
  inherit (common) sortedStrings;

  ownershipEndpoints =
    if ownership ? endpoints && builtins.isList ownership.endpoints then
      lib.filter
        (
          endpoint:
          builtins.isAttrs endpoint
          && endpoint ? name
          && builtins.isString endpoint.name
          && endpoint ? tenant
          && builtins.isString endpoint.tenant
        )
        ownership.endpoints
    else
      [ ];

  serviceDefinitions =
    let
      cpmServices =
        if currentSite ? services && builtins.isList currentSite.services then currentSite.services else [ ];
      contractServices =
        if communicationContract ? services && builtins.isList communicationContract.services then
          communicationContract.services
        else
          [ ];
    in
    lib.filter
      (
        service: builtins.isAttrs service && service ? name && builtins.isString service.name
      )
      (if cpmServices != [ ] then cpmServices else contractServices);

  stringList =
    value:
    if builtins.isList value then
      lib.filter builtins.isString value
    else
      [ ];

  providerTenantFor =
    providerName:
    let
      matches = lib.filter (endpoint: endpoint.name == providerName) ownershipEndpoints;
    in
    # ONE ENDPOINT PER PROVIDER NAME, OR NO ANSWER.
    #
    # `length > 0 then (builtins.head matches).tenant` answered with the first
    # endpoint whenever several shared a provider name -- a tenant the model never
    # assigned to that provider, chosen by list order. Two endpoints with one name
    # are a conflict; the lookup returns null, which the caller already handles
    # (FS-310-HDS-010-SDS-010-SMS-120).
    if builtins.length matches == 1 then (builtins.head matches).tenant else null;
in
{
  serviceInterfacesByName = builtins.listToAttrs (
    map
      (
        service:
        let
          providers =
            if service ? providers && builtins.isList service.providers then
              lib.filter builtins.isString service.providers
            else
              [ ];

          providerTenants =
            if service ? providerTenants && builtins.isList service.providerTenants then
              lib.filter builtins.isString service.providerTenants
            else
              lib.filter (tenant: tenant != null) (map providerTenantFor providers);

          interfaces = sortedStrings (
            lib.concatMap
              (
                tenant:
                if builtins.hasAttr tenant tenantInterfacesByName then
                  tenantInterfacesByName.${tenant}
                else if builtins.hasAttr tenant tenantInterfaceByName then
                  [ tenantInterfaceByName.${tenant} ]
                else
                  [ ]
              )
              providerTenants
          );
        in
        {
          name = service.name;
          value = interfaces;
        }
      )
      serviceDefinitions
  );

  servicePreferredUplinksByName = builtins.listToAttrs (
    map
      (service: {
        name = service.name;
        value = stringList (service.preferredUplinks or null);
      })
      serviceDefinitions
  );

  servicePreferredUplinksByRelation =
    builtins.listToAttrs (
      map
        (service: {
          name = service.name;
          value =
            if builtins.isAttrs (service.preferredUplinksByRelation or null) then
              service.preferredUplinksByRelation
            else
              { };
        })
        serviceDefinitions
    );
}
