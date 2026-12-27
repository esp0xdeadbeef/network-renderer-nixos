{ lib, renderedModel, uplinks ? { }, wanUplinkName ? null }:

let
  attrsOrEmpty = value: if builtins.isAttrs value then value else { };
  services = attrsOrEmpty (renderedModel.services or null);
  dns = attrsOrEmpty (services.dns or null);
  dnsFile =
    if builtins.isString (dns.dnsFile or null) && dns.dnsFile != "" then dns.dnsFile else null;

  pppoe = attrsOrEmpty (services.pppoe or null);
  pppoeClient = attrsOrEmpty (pppoe.client or null);
  pppoeDynamic = (pppoeClient.usePeerDns or false) == true;

  interfaces = attrsOrEmpty (renderedModel.interfaces or null);
  ifaceNameFor =
    logicalName:
    let
      iface = attrsOrEmpty (interfaces.${logicalName} or null);
    in
    if builtins.isString (iface.containerInterfaceName or null) && iface.containerInterfaceName != "" then
      iface.containerInterfaceName
    else if builtins.isString (iface.hostInterfaceName or null) && iface.hostInterfaceName != "" then
      iface.hostInterfaceName
    else
      logicalName;

  assignedUplinkFor =
    logicalName:
    let
      iface = attrsOrEmpty (interfaces.${logicalName} or null);
    in
    if
      builtins.isString (iface.assignedUplinkName or null)
      && builtins.hasAttr iface.assignedUplinkName uplinks
    then
      uplinks.${iface.assignedUplinkName}
    else if
      (iface.sourceKind or null) == "wan"
      && builtins.isString wanUplinkName
      && builtins.hasAttr wanUplinkName uplinks
    then
      uplinks.${wanUplinkName}
    else
      { };

  wanInterfaces = builtins.filter (
    name: ((attrsOrEmpty (interfaces.${name} or null)).sourceKind or null) == "wan"
  ) (builtins.attrNames interfaces);

  dhcpEntries = map (
    name:
    let
      uplink = attrsOrEmpty (assignedUplinkFor name);
      ipv4 = attrsOrEmpty (uplink.ipv4 or null);
    in
    {
      inherit name;
      interface = ifaceNameFor name;
      usePeerDns = (ipv4.usePeerDns or false) == true;
      dhcpClient = ipv4.dhcpClient or "systemd";
    }
  ) wanInterfaces;

  dhcpDynamicEntries = builtins.filter (entry: entry.usePeerDns) dhcpEntries;
  dhcpDynamic = dhcpDynamicEntries != [ ];
  dynamic = pppoeDynamic || dhcpDynamic;

  unsupportedDhcpClients = lib.unique (
    map (entry: entry.dhcpClient) (builtins.filter (entry: entry.dhcpClient != "udhcpc") dhcpDynamicEntries)
  );

  validationErrors =
    lib.optional
      (dynamic && dnsFile == null)
      "peer-advertised provider DNS requires services.dns.dnsFile to name the runtime source path"
    ++ lib.optional
      (unsupportedDhcpClients != [ ])
      ("peer-advertised DHCP DNS is only realized for udhcpc, not: ${builtins.concatStringsSep ", " unsupportedDhcpClients}")
    ++ lib.optional
      (!dynamic && dnsFile == null)
      "provider DNS requires services.dns.dnsFile or an explicit peer-DNS selection";
in
{
  inherit
    dnsFile
    pppoeDynamic
    dhcpDynamic
    dynamic
    dhcpEntries
    dhcpDynamicEntries
    validationErrors
    ;
  mode = if dnsFile == null then "missing" else if dynamic then "dynamic" else "static";
}
