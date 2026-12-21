{ lib, runtimeTarget ? { }, interfaces ? { }, ... }:

let
  common = import ./forwarding-intent/common.nix { inherit lib; };
  ifaceView = import ./forwarding-intent/interfaces.nix { inherit lib interfaces; };
in
let
  forwarding =
    if builtins.isAttrs (runtimeTarget.forwardingIntent or null) then
      runtimeTarget.forwardingIntent
    else if builtins.isAttrs (runtimeTarget.forwarding or null) then
      runtimeTarget.forwarding
    else
      { };
  normalizedExplicitForwardPairs = import ./forwarding-intent/explicit-pairs.nix {
    inherit lib common runtimeTarget;
    nodeForwarding = forwarding;
    inherit (ifaceView) resolveInterfaceTokens;
  };
in
{
  nodeForwarding = forwarding;
  inherit normalizedExplicitForwardPairs;
  inherit (ifaceView) interfaceEntries interfaceNames;
}
