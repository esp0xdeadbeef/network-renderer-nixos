{ lib }:

let
  stringHasPrefix = prefix: value: builtins.isString value && lib.hasPrefix prefix value;
in
{
  inherit stringHasPrefix;

  sortedAttrNames = attrs: lib.sort builtins.lessThan (builtins.attrNames attrs);

  hasIpv6Address = address: builtins.isString address && lib.hasInfix ":" address;

  stringContains = needle: value: builtins.isString value && lib.hasInfix needle value;

  stripCidr =
    value: if builtins.isString value then builtins.head (lib.splitString "/" value) else null;

  interfaceNameFor =
    iface:
    if iface ? containerInterfaceName && builtins.isString iface.containerInterfaceName then
      iface.containerInterfaceName
    else if iface ? interfaceName && builtins.isString iface.interfaceName then
      iface.interfaceName
    else if iface ? hostInterfaceName && builtins.isString iface.hostInterfaceName then
      iface.hostInterfaceName
    else if iface ? ifName && builtins.isString iface.ifName then
      iface.ifName
    else
      throw ''
        render/container-networks: could not resolve container interface name

        iface:
        ${builtins.toJSON iface}
      '';
}
