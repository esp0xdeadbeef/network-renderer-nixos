{
  lib,
  lookup,
  naming,
  attach,
}:

let
  inherit (naming)
    validInterfaceName
    semanticBaseInterfaceName
    semanticHostVethBaseName
    assignUniqueContainerInterfaceNames
    assignUniqueHostVethNames
    ;
  inherit (attach)
    sourceKindForInterface
    attachTargetForInterface
    interfaceNameFromAttachTarget
    interfaceNameFromUpstream
    ;

  isKernelStyleInterfaceName =
    name:
    builtins.isString name
    && (
      builtins.match "eth[0-9]+" name != null
      || builtins.match "ens[0-9]+" name != null
      || builtins.match "eno[0-9]+" name != null
      || builtins.match "enp[0-9s.]+" name != null
      || builtins.match "enx[0-9a-fA-F]+" name != null
      || name == "lo"
    );

  addressListForInterface =
    iface:
    let
      existing = if builtins.isList (iface.addresses or null) then iface.addresses else [ ];
      addr4 = if builtins.isString (iface.addr4 or null) then [ iface.addr4 ] else [ ];
      addr6 = if builtins.isString (iface.addr6 or null) then [ iface.addr6 ] else [ ];
      ipv4Address =
        if builtins.isAttrs (iface.ipv4 or null) && builtins.isString (iface.ipv4.address or null) then
          [ iface.ipv4.address ]
        else
          [ ];
      ipv6Address =
        if builtins.isAttrs (iface.ipv6 or null) && builtins.isString (iface.ipv6.address or null) then
          [ iface.ipv6.address ]
        else
          [ ];
    in
    lib.unique (existing ++ addr4 ++ addr6 ++ ipv4Address ++ ipv6Address);

  routeListForInterface =
    iface:
    let
      routes = iface.routes or [ ];
    in
    if builtins.isList routes then
      routes
    else if builtins.isAttrs routes then
      (if builtins.isList (routes.ipv4 or null) then routes.ipv4 else [ ])
      ++ (if builtins.isList (routes.ipv6 or null) then routes.ipv6 else [ ])
    else
      [ ];

  explicitRuntimeInterfaceName =
    iface:
    if validInterfaceName (iface.runtimeIfName or null) then
      iface.runtimeIfName
    else if validInterfaceName (iface.renderedIfName or null) then
      iface.renderedIfName
    else
      null;

  effectiveInterfaceNameForInterface =
    {
      ifName,
      iface,
      attachTarget,
    }:
    let
      renderedIfName = iface.renderedIfName or ifName;
      sourceKind = sourceKindForInterface iface;
      upstreamName = interfaceNameFromUpstream iface;
      attachName = interfaceNameFromAttachTarget attachTarget;
      explicitRuntimeName = explicitRuntimeInterfaceName iface;
    in
    if sourceKind == "wan" && explicitRuntimeName != null then
      explicitRuntimeName
    else if sourceKind == "wan" && upstreamName != null then
      upstreamName
    else if isKernelStyleInterfaceName renderedIfName && attachName != null then
      attachName
    else
      renderedIfName;

  entryFor =
    {
      unitName,
      containerName,
      interfaces,
    }:
    ifName:
    let
      iface = interfaces.${ifName};
      sourceKind = sourceKindForInterface iface;
      attachTarget = attachTargetForInterface { inherit unitName ifName iface; };
      hasExplicitRuntimeName = explicitRuntimeInterfaceName iface != null;
    in

    if attachTarget == null then
      builtins.trace "WARNING: skipping interface '${ifName}' for '${unitName}' — no attach target" null
    else if sourceKind == "core-egress" && !hasExplicitRuntimeName then
      null
    else
      let
        desiredInterfaceName = effectiveInterfaceNameForInterface { inherit ifName iface attachTarget; };
        bridgeEligibleWanIfNames = lib.filter (
          name:
          let
            candidateIface = interfaces.${name};
            candidateAttach = attachTargetForInterface {
              inherit unitName;
              ifName = name;
              iface = candidateIface;
            };
          in
          sourceKindForInterface candidateIface == "wan"
          && builtins.isString (candidateAttach.renderedHostBridgeName or null)
        ) (lookup.sortedAttrNames interfaces);
        primaryHostBridgeIfName =
          if builtins.length bridgeEligibleWanIfNames == 1 then
            builtins.head bridgeEligibleWanIfNames
          else
            null;
        usePrimaryHostBridge =
          primaryHostBridgeIfName == ifName && explicitRuntimeInterfaceName iface == null;

        primaryHostBridgeContainerInterfaceName =
          if
            !(builtins.isString (iface.renderedIfName or null)) || !(validInterfaceName iface.renderedIfName)
          then
            throw "network-renderer-nixos: container interface ${ifName} of ${unitName} uses the primary host bridge but the canonical bundle carries no valid runtime interface name for it (renderedIfName must come from network-realization-schema, not from the renderer); GAMP: FS-320-HDS-020-SDS-010-SMS-020"
          else
            iface.renderedIfName;
        realizationPortName =
          if
            attachTarget ? identity
            && builtins.isAttrs attachTarget.identity
            && builtins.isString (attachTarget.identity.portName or null)
          then
            attachTarget.identity.portName
          else
            null;
        interfaceAliases = lib.unique (
          lib.filter builtins.isString [
            ifName
            (iface.ifName or null)
            (iface.renderedIfName or null)
            desiredInterfaceName
            realizationPortName
            (iface.sourceInterface or null)
            (iface.backingRef.name or null)
          ]
        );
      in
      {
        inherit ifName;
        value = {
          inherit
            ifName
            sourceKind
            desiredInterfaceName
            usePrimaryHostBridge
            realizationPortName
            interfaceAliases
            ;
          runtimeInterfaceAudit = {
            logicalInterfaceName = ifName;
            desiredInterfaceName = desiredInterfaceName;
            sourceKind = sourceKind;
            aliases = interfaceAliases;
            cpmIdentity = {
              ifName = ifName;
              renderedIfName = iface.renderedIfName or null;
              sourceInterface = iface.sourceInterface or null;
              backingRef = iface.backingRef or { };
              identity = attachTarget.identity or { };
            };
          };
          hostVethBaseName = semanticHostVethBaseName {
            inherit containerName desiredInterfaceName;
            adapterName = if iface ? adapterName then iface.adapterName else null;
          };
          hostVethName = if usePrimaryHostBridge then null else null;
          renderedIfName = iface.renderedIfName or ifName;
          containerInterfaceBaseName =
            if usePrimaryHostBridge then
              primaryHostBridgeContainerInterfaceName
            else
              semanticBaseInterfaceName desiredInterfaceName;
          containerInterfaceName =
            if usePrimaryHostBridge then primaryHostBridgeContainerInterfaceName else null;
          adapterName =
            if iface ? adapterName && builtins.isString iface.adapterName then iface.adapterName else null;
          addresses = addressListForInterface iface;
          routes = routeListForInterface iface;
          policyRoutingAllocation = iface.policyRoutingAllocation or null;
          mtu = if builtins.isInt (iface.mtu or null) then iface.mtu else null;
          renderedHostBridgeName = attachTarget.renderedHostBridgeName;
          assignedUplinkName = attachTarget.assignedUplinkName or null;
          hostInterfaceName = if usePrimaryHostBridge then null else null;
          connectivity = iface.connectivity or { };
          interfaceClass = iface.interfaceClass or { };
          # THE PUBLISHED ROLE RECORD, CARRIED THROUGH UNCHANGED.
          #
          # FS-310-HDS-020-SDS-010-SMS-060 publishes `roles.{wan,uplink,transit,
          # localAdapter,overlay}` per interface. This view dropped it, so the
          # consumers below classified from `sourceKind` -- the node's identity
          # token -- instead of reading the role the model states. Carrying the
          # record is not a decision: nothing here reads or rewrites it.
          roles = iface.roles or { };
          backingRef = iface.backingRef or { };
          dynamicAddressing = iface.dynamicAddressing or { };
          hostBridge = iface.hostBridge or null;
          identity = attachTarget.identity or { };

          providerDevice = iface.providerDevice or null;
          adapterClass = iface.adapterClass or null;
          # THE SESSION ADAPTER THE MODEL PUBLISHED, CARRIED THROUGH.
          #
          # A PPPoE WAN has two records: the L2 handoff (`wan`) and the provider
          # session it runs (`ppp0`). The CPM states the relation on the handoff
          # as `runtimeAdapter = "ppp0"`; dropping it here left the firewall
          # unable to spell the egress the target realized, so it emitted
          # `oifname "wan"` for traffic that leaves `ppp0`. This is a runtime
          # interface name (platform mechanic), not a role: nothing reads it to
          # classify the interface.
          runtimeAdapter = iface.runtimeAdapter or null;
          exclusionReason = iface.exclusionReason or null;
          virtualAdapter = iface.virtualAdapter or false;
          upstream =
            if
              iface ? connectivity
              && builtins.isAttrs iface.connectivity
              && builtins.isString (iface.connectivity.upstream or null)
            then
              iface.connectivity.upstream
            else
              null;
        }
        // lib.optionalAttrs (iface ? ipv4) { ipv4 = iface.ipv4; }
        // lib.optionalAttrs (iface ? ipv6) { ipv6 = iface.ipv6; };
      };
in
{
  normalizedInterfacesForUnit =
    {
      unitName,
      containerName,
      interfaces,
    }:
    let
      entriesRaw = builtins.filter (x: x != null) (
        map (entryFor { inherit unitName containerName interfaces; }) (lookup.sortedAttrNames interfaces)
      );
      entries = assignUniqueContainerInterfaceNames (assignUniqueHostVethNames entriesRaw);
      interfaceNames = map (entry: entry.value.containerInterfaceName) entries;
      _validateUniqueInterfaceNames =
        if builtins.length interfaceNames == builtins.length (lib.unique interfaceNames) then
          true
        else
          throw ''
            s88/CM/network/mapping/container-runtime.nix: effective container interface names are not unique for unit '${unitName}'

            interface names:
            ${builtins.toJSON interfaceNames}

            interfaces:
            ${builtins.toJSON interfaces}
          '';
    in
    builtins.seq _validateUniqueInterfaceNames (
      builtins.listToAttrs (
        map (entry: {
          name = entry.ifName;
          value = entry.value;
        }) entries
      )
    );
}
