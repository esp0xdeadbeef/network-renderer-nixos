{
  flake,
  cpm,
  identity,
}:

let
  realizationModel = flake.inputs.network-realization-model;
  bundle = import ./realize.nix {
    inherit
      realizationModel
      cpm
      identity
      ;
    artifactIdentity = identity;
    rootLockIdentity = "${identity}-flake-lock";
  };
in
bundle.canonical or { }
