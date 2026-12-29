{ lib }:

# FS-992: every rendered host bridge carries an always-up dummy member so the
# bridge (and every VLAN child on it) stays carrier-up independently of
# physical cables/ports. Physical ports remain optional members.
{ netdevs, networks }:

let
  sortedAttrNames = attrs: lib.sort builtins.lessThan (builtins.attrNames attrs);

  netdevNameFor =
    key:
    let
      nd = netdevs.${key}.netdevConfig or null;
    in
    if builtins.isAttrs nd && builtins.isString (nd.Name or null) then nd.Name else key;

  isBridge =
    key:
    let
      nd = netdevs.${key}.netdevConfig or null;
    in
    builtins.isAttrs nd && (nd.Kind or null) == "bridge";

  bridgeEntries = map (key: {
    inherit key;
    name = netdevNameFor key;
  }) (builtins.filter isBridge (sortedAttrNames netdevs));

  takenInterfaceNames = builtins.listToAttrs (
    map (key: {
      name = netdevNameFor key;
      value = true;
    }) (sortedAttrNames netdevs)
  );

  # Deterministic, <=15 chars (IFNAMSIZ), and unique against every rendered
  # interface. The numeric salt is only consulted on a hash collision.
  dummyNameFor =
    taken: bridgeName: attempt:
    let
      digest = builtins.hashString "sha256" "${bridgeName}:${toString attempt}";
      candidate = "dum-" + builtins.substring 0 10 digest;
    in
    if taken ? ${candidate} then dummyNameFor taken bridgeName (attempt + 1) else candidate;

  foldBridge =
    acc: bridge:
    let
      dummyName = dummyNameFor acc.taken bridge.name 0;
      netdevKey = "15-${dummyName}";
      networkKey = "25-${dummyName}";
    in
    {
      taken = acc.taken // { ${dummyName} = true; };
      dummies = acc.dummies // { ${bridge.name} = dummyName; };
      netdevs = acc.netdevs // {
        ${netdevKey} = {
          netdevConfig = {
            Name = dummyName;
            Kind = "dummy";
          };
        };
      };
      networks = acc.networks // {
        ${networkKey} = {
          matchConfig.Name = dummyName;
          linkConfig = {
            ActivationPolicy = "always-up";
            RequiredForOnline = "no";
          };
          networkConfig = {
            Bridge = bridge.name;
            ConfigureWithoutCarrier = true;
            DHCP = "no";
            IPv6AcceptRA = false;
            LinkLocalAddressing = "no";
          };
        };
      };
    };

  staged = builtins.foldl' foldBridge {
    taken = takenInterfaceNames;
    dummies = { };
    netdevs = netdevs;
    networks = networks;
  } bridgeEntries;

  bridgeNames = map (entry: entry.name) bridgeEntries;

  # Existing bridge .network units keep their addresses/DHCP/RA etc, but they
  # never wait on carrier: the dummy member supplies carrier at boot.
  strengthenedNetworks = builtins.mapAttrs (
    _key: network:
    let
      matchName = network.matchConfig.Name or null;
    in
    if matchName != null && builtins.elem matchName bridgeNames then
      network
      // {
        linkConfig = (network.linkConfig or { }) // {
          ActivationPolicy = "always-up";
          RequiredForOnline = "no";
        };
        networkConfig = (network.networkConfig or { }) // {
          ConfigureWithoutCarrier = true;
        };
      }
    else
      network
  ) staged.networks;
in
{
  netdevs = staged.netdevs;
  networks = strengthenedNetworks;
  bridgeDummyNames = staged.dummies;
}
