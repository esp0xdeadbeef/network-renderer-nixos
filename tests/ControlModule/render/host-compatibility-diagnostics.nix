{
  lib,
  config,
  vmNicHandled ? false,
}:

let
  # A HOST-LOCAL RESERVATION SET IS A DECLARATION, NOT A GENERATED SERVICE NAME.
  #
  # This detected the host-local Kea post-processor by the spelling of the service
  # the NixOS Kea module generates (`gen-kea-*`): a naming convention deciding a
  # fact, which FS-310-HDS-010-SDS-010-SMS-120 forbids, and it could not tell a
  # post-processor from any other unit the module names that way. What the warning is
  # about is reservations declared on the host instead of materialized by the
  # renderer, so the declaration is read.
  hostDeclaredKeaReservations =
    let
      reservations = lib.attrByPath [ "services" "kea" "dhcp4" "settings" "reservations" ] [ ] config;
    in
    if builtins.isList reservations then reservations else [ ];
  reservationPostProcessorServices = hostDeclaredKeaReservations;

  localQemuOptions =
    if vmNicHandled then
      null
    else
      lib.attrByPath [ "virtualisation" "qemu" "networkingOptions" ] null config;
  hasLocalQemuOptions =
    localQemuOptions != null
    && (
      (builtins.isList localQemuOptions && localQemuOptions != [ ])
      || (builtins.isString localQemuOptions && localQemuOptions != "")
    );
in
{
  inherit reservationPostProcessorServices hasLocalQemuOptions;
  warnings =
    lib.optional (reservationPostProcessorServices != [ ])
      "FS-970-HDS-010-SDS-020-SMS-040: RUNTIME_RESERVATION_SOURCE_OUTSIDE_CPM [inventory]: host-local Kea reservation post-processing is present without renderer-owned protected reservation-set materialization; declare advertisement.reservationSource in inventory and remove the host-local post-processor"
    ++ lib.optional hasLocalQemuOptions "FS-982-HDS-010-SDS-010-SMS-130: VM_NIC_PLATFORM_BINDING_MISSING [inventory]: the host profile supplies QEMU networking options without a validated canonical VM-target binding; move NIC identity, attachment, model, and accepted MAC sources into the platform binding";
}
