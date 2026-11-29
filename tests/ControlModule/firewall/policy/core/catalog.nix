{
  communicationContract,
  ownership,
  source,
  common,
}:

let
  toNamedAttrs =
    values:
    builtins.listToAttrs (
      map
        (entry: {
          name = entry.name;
          value = entry;
        })
        (builtins.filter (entry: builtins.isAttrs entry && builtins.isString (entry.name or null)) values)
    );
in
{
  trafficTypeDefinitions =
    if communicationContract ? trafficTypes && builtins.isList communicationContract.trafficTypes then
      toNamedAttrs communicationContract.trafficTypes
    else
      { };

  serviceDefinitions =
    if communicationContract ? services && builtins.isList communicationContract.services then
      toNamedAttrs communicationContract.services
    else
      { };

  ownershipEndpoints =
    if ownership ? endpoints && builtins.isList ownership.endpoints then
      toNamedAttrs ownership.endpoints
    else
      { };

  inventoryEndpoints =
    if source ? endpoints && builtins.isAttrs source.endpoints then source.endpoints else { };

  allowRelations =
    if communicationContract ? relations && builtins.isList communicationContract.relations then
      builtins.filter builtins.isAttrs communicationContract.relations
    else if
      communicationContract ? allowedRelations && builtins.isList communicationContract.allowedRelations
    then
      builtins.filter builtins.isAttrs communicationContract.allowedRelations
    else
      [ ];
}
