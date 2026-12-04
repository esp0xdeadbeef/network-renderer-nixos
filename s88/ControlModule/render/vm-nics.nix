{
  lib,
  platformBinding ? null,
  hostName,
}:

let
  deployment =
    if
      platformBinding != null
      && builtins.isAttrs platformBinding
      && builtins.isAttrs ((platformBinding.categories or { }).deployment or null)
    then
      platformBinding.categories.deployment
    else
      { };
  vmTargets = if builtins.isAttrs (deployment.vmTargets or null) then deployment.vmTargets else { };
  bindingDeclaresVmTargets = deployment ? vmTargets;
  target = vmTargets.${hostName} or null;
  targetPresent = builtins.isAttrs target;
  explicitNicSet = targetPresent && (target.explicitNicSet or false) == true;
  nics = if targetPresent && builtins.isList (target.nics or null) then target.nics else [ ];

  nicIdFor =
    nic: if builtins.isAttrs nic && builtins.isString (nic.nicId or null) then nic.nicId else "";
  nicIds = map nicIdFor nics;
  uniqueNicIds = lib.unique nicIds;
  validMac =
    address:
    builtins.isString address
    &&
      builtins.match "[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]" address
      != null;
  validateNic =
    nic:
    let
      attachment = if builtins.isAttrs (nic.attachment or null) then nic.attachment else { };
      mac = nic.mac or null;
      macValid =
        mac == null
        || (
          builtins.isAttrs mac && (mac.sourceClass or null) == "public" && validMac (mac.address or null)
        );
    in
    builtins.isAttrs nic
    && nicIdFor nic != ""
    && (attachment.kind or null) == "bridge"
    && builtins.isString (attachment.name or null)
    && attachment.name != ""
    && (!(nic ? model) || (builtins.isString nic.model && nic.model != ""))
    && (!(nic.stableMacRequired or false) || mac != null)
    && macValid;
  validNics = builtins.all validateNic nics;

  # `-device` HAS NO "LET QEMU CHOOSE" FORM.
  #
  # The plain path can omit `model=` and QEMU picks its default NIC; a vhost NIC
  # is emitted as `-device <model>,netdev=…`, which names a driver. So a vhost NIC
  # whose binding states no `model` cannot be rendered at all -- and picking
  # `virtio-net-pci` for it (what this file used to do, in both the default and the
  # hardcoded device string) is the renderer inventing a platform fact the binding
  # never stated. Such a NIC suppresses QEMU NIC output with a named diagnostic.
  vhostNicWithoutModel = builtins.filter (
    nic: (nic.vhost or false) == true && !(builtins.isString (nic.model or null))
  ) nics;
  modelDeclaredForVhost = builtins.length vhostNicWithoutModel == 0;

  missingTarget = bindingDeclaresVmTargets && !targetPresent;
  invalidTarget = targetPresent && (!explicitNicSet || nics == [ ] || !validNics);
  duplicateIds = targetPresent && builtins.length nicIds != builtins.length uniqueNicIds;
  expectedCountValid =
    !targetPresent
    || !(target ? expectedNicCount)
    || (builtins.isInt target.expectedNicCount && target.expectedNicCount == builtins.length nics);
  valid =
    targetPresent
    && explicitNicSet
    && nics != [ ]
    && validNics
    && !duplicateIds
    && expectedCountValid
    && modelDeclaredForVhost;

  warning = code: message: "FS-982-HDS-010-SDS-010-SMS-130: ${code} [platform-binding]: ${message}";
  warnings =
    lib.optional missingTarget (
      warning "VM_NIC_PLATFORM_BINDING_MISSING" "the validated NixOS binding declares VM targets but has no target for host '${hostName}'; QEMU NIC output is suppressed"
    )
    ++ lib.optional invalidTarget (
      warning "VM_NIC_BINDING_INVALID" "the host target must declare explicitNicSet=true and an ordered non-empty NIC set with stable IDs and explicit bridge attachments; QEMU NIC output is suppressed"
    )
    ++ lib.optional duplicateIds (
      warning "VM_NIC_DUPLICATE_OWNER" "the host target repeats a nicId; QEMU NIC output is suppressed"
    )
    ++ lib.optional (!expectedCountValid) (
      warning "VM_NIC_CARDINALITY_MISMATCH" "expectedNicCount does not match the ordered NIC set; QEMU NIC output is suppressed"
    )
    ++ lib.optional (!modelDeclaredForVhost) (
      warning "VM_NIC_MODEL_MISSING"
        "a vhost NIC states no device `model`; the renderer cannot emit `-device` without one and will not choose a model for the binding; QEMU NIC output is suppressed"
    );

  vhostQueues = nic: if builtins.isInt (nic.queues or null) then nic.queues else 1;
  vhostTapName = nic: "tap-${nic.nicId}";
  isVhostNic = nic: (nic.vhost or false) == true;

  # THE DEVICE MODEL IS A BINDING FACT, NOT A DEFAULT TO INVENT.
  #
  # This read `nic.model or "virtio-net-pci"`: when the validated binding did not
  # name the device model, the renderer supplied one. That is the same class as
  # every other invented fact -- the output then cannot be told apart from a
  # binding that really asked for virtio-net-pci. Without the field the `model=`
  # segment is omitted and QEMU's own default applies; the binding states a model
  # when it needs one.
  plainOptionFor =
    nic:
    let
      bridge = nic.attachment.name;
      modelOption = if builtins.isString (nic.model or null) then ",model=${nic.model}" else "";
      macOption = if nic.mac or null == null then "" else ",mac=${nic.mac.address}";
    in
    "-nic bridge,br=${bridge}${macOption}${modelOption}";

  vhostOptionsFor =
    nic:
    let
      queues = vhostQueues nic;
      macDevice = if nic.mac or null == null then "" else ",mac=${nic.mac.address}";
    in
    [
      "-netdev"
      "tap,id=vnic-${nic.nicId},ifname=${vhostTapName nic},script=no,downscript=no,vhost=on,queues=${toString queues}"
      "-device"
      "${nic.model},netdev=vnic-${nic.nicId}${macDevice},mq=on,vectors=${toString (2 * queues + 2)}"
    ];

  optionFor = nic: if isVhostNic nic then vhostOptionsFor nic else [ (plainOptionFor nic) ];
in
{
  handled = bindingDeclaresVmTargets;
  rendered = valid;
  networkingOptions = if valid then [ "-nic none" ] ++ lib.concatMap optionFor nics else [ ];
  provenance =
    if !valid then
      [ ]
    else
      map (nic: {
        inherit (nic) nicId attachment;
        # The provenance record says what the binding said, including "nothing".
        model = nic.model or null;
        macSourceClass = if nic.mac or null == null then null else nic.mac.sourceClass;
        bindingIdentity = platformBinding.bindingIdentity;
      }) nics;

  vhostTapAttachments =
    if !valid then
      [ ]
    else
      map (nic: {
        tap = vhostTapName nic;
        bridge = nic.attachment.name;
      }) (builtins.filter isVhostNic nics);

  inherit warnings;
}
