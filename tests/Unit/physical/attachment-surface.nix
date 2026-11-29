{ lib }:

let
  surfaceClasses = [
    "physical"
    "external-bridge"
    "internal-bridge"
  ];

  collapsedRefPattern = "^eth[0-9]+$";

  isNonEmptyString = value: builtins.isString value && value != "";

  reject = diagnostic: detail: throw "${diagnostic}: ${detail}";
in
{
  binding = {
    bindAttachmentSurface =
      {
        attachment,
        target,
        candidateSurfaces ? null,
      }:
      let
        surfaceClass = attachment.surfaceClass or null;
        surfaceRef = attachment.surfaceRef or null;
        surfaceRefSource = attachment.surfaceRefSource or null;
        expressible = target.expressibleSurfaceClasses or [ ];
      in

      if (target.runtimeDiscoveryAvailable or false) then
        reject "runtime-discovery-forbidden" "attachment surfaces are named by the model, not discovered from ip-link output"

      else if !(builtins.isString surfaceClass) || !(builtins.elem surfaceClass surfaceClasses) then
        reject "surface-class-invalid" "'${toString surfaceClass}' is not one of ${lib.concatStringsSep ", " surfaceClasses}"

      else if !(isNonEmptyString surfaceRef) then
        reject "surface-ref-missing" "surfaceRef must be a non-empty string"

      else if !(isNonEmptyString surfaceRefSource) then
        reject "surface-ref-source-missing" "surfaceRefSource must name where the surface came from"

      else if candidateSurfaces != null then
        reject "substituted-surface" "surface '${surfaceRef}' is named by the model; candidates ${toString candidateSurfaces} were offered instead"

      else if builtins.match collapsedRefPattern surfaceRef != null then
        reject "surface-record-collapsed" "surfaceRef '${surfaceRef}' is a runtime interface name, not a declared surface"

      else if !(builtins.elem surfaceClass expressible) then
        {
          limitation = "surface-class-not-expressible";
          inherit surfaceClass;
          expressibleSurfaceClasses = expressible;
          detail = "${surfaceClass} cannot be expressed by this target";
        }

      else
        {
          inherit surfaceClass surfaceRef surfaceRefSource;
          role = attachment.role or null;
          direction = attachment.direction or null;
          scope = attachment.scope or null;
        };
  };
}
