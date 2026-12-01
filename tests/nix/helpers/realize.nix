{
  realizationModel,
  cpm,
  identity,
  artifactIdentity ? "renderer-test-artifact",
  rootLockIdentity ? "renderer-test-flake-lock",
}:

realizationModel.lib.realize {
  input = {
    kind = "network-control-plane-artifact";
    inherit artifactIdentity;
    artifactDigest = builtins.hashString "sha256" (builtins.toJSON cpm.control_plane_model);
    inherit (cpm) control_plane_model;
  };
  requestScope = {
    kind = "complete-artifact";
    inherit identity;
  };
  inherit rootLockIdentity;
  producerRevision = realizationModel.rev or "uncommitted";
}
