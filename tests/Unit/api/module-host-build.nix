{
  lib ? null,
  selectors,
  buildHostFromControlPlane,
}:

{
  lib ? null,
  system ? "x86_64-linux",
  hostName,
  cpm ? null,
  controlPlane ? null,
  compilerOut ? null,
  forwardingOut ? null,
  source ? { },
  selectorFile ? "s88/Unit/api/module-host-build.nix",
  containerDefaults ? { },
  disabled ? { },
  containerSelection ? { },

  runtimeFacts ? { },
}:

let
  effectiveLib =
    if lib != null then
      lib
    else
      throw ''
        s88/Unit/api/module-host-build.nix: lib is required
      '';

  resolvedCpm =
    if cpm != null then
      cpm
    else if controlPlane != null then
      controlPlane
    else
      throw ''
        s88/Unit/api/module-host-build.nix: cpm or controlPlane (control plane model) is required.
        Per FS-310-HDS-010-SDS-010-SMS-100, renderers must consume CPM output,
        not discover intent.nix/inventory.nix from disk.
        Provide pre-built CPM output via the 'cpm' or 'controlPlane' parameter.
      '';

  resolvedCompilerOut =
    if compilerOut != null then
      compilerOut
    else if builtins.isAttrs resolvedCpm && resolvedCpm ? compilerOut then
      resolvedCpm.compilerOut
    else
      { };

  resolvedForwardingOut =
    if forwardingOut != null then
      forwardingOut
    else if builtins.isAttrs resolvedCpm && resolvedCpm ? forwardingOut then
      resolvedCpm.forwardingOut
    else
      { };

  builtHost = buildHostFromControlPlane {
    controlPlaneOut = resolvedCpm;
    compilerOut = resolvedCompilerOut;
    forwardingOut = resolvedForwardingOut;
    inherit source;
    selector = hostName;
    inherit
      system
      containerDefaults
      disabled
      ;
    file = selectorFile;
  };

  selectedContainers = import ../../ControlModule/api/container-selection.nix {
    lib = effectiveLib;
    inherit
      containerSelection
      ;
    containers = builtHost.renderedHost.containers or { };
  };

  renderedHostNetwork = builtHost.renderedHost // {
    containers = selectedContainers;
  };

  debugPayload = import ../../ControlModule/api/debug-payload.nix {
    lib = effectiveLib;
    inherit
      system
      hostName
      renderedHostNetwork
      ;
    hostContext = builtHost.hostContext;
    intent = builtHost.fabricInputs;
    globalInventory = builtHost.globalInventory;
    compilerOut = builtHost.compilerOut;
    forwardingOut = builtHost.forwardingOut;
    controlPlaneOut = builtHost.controlPlaneOut;

  };

  artifactModule = import ../../ControlModule/api/artifact-module.nix { inherit debugPayload; };

  publicIngressModule =
    { pkgs, ... }:
    import ../../ControlModule/module/public-ingress.nix {
      lib = effectiveLib;
      inherit pkgs hostName runtimeFacts;
      controlPlane = resolvedCpm;
    };

  moduleArgs = {
    globalInventory = builtHost.globalInventory;
    hostContext = builtHost.hostContext;
    intent = builtHost.fabricInputs;
    fabricInputs = builtHost.fabricInputs;
    compilerOut = builtHost.compilerOut;
    forwardingOut = builtHost.forwardingOut;
    controlPlaneOut = builtHost.controlPlaneOut;
    inherit renderedHostNetwork;
  };
in
{
  inherit renderedHostNetwork debugPayload;

  inherit artifactModule moduleArgs;

  nixosModule = {
    imports = [
      artifactModule
      publicIngressModule
    ];

    _module.args = moduleArgs;

    networking.useNetworkd = true;
    systemd.network.enable = true;
    networking.useDHCP = false;
    networking.useHostResolvConf = effectiveLib.mkForce false;

    systemd.network.netdevs = renderedHostNetwork.netdevs or { };
    systemd.network.networks = renderedHostNetwork.networks or { };
    containers = renderedHostNetwork.containers or { };
  };
}
