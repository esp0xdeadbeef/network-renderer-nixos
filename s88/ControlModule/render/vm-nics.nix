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
    nic: isVhostNic nic && !(builtins.isString (nic.model or null))
  ) nics;
  modelDeclaredForVhost = builtins.length vhostNicWithoutModel == 0;

  # A vhost NIC names both adapters; without them it cannot be rendered.
  vhostNicWithoutAdapter = builtins.filter (
    nic: isVhostNic nic && hostAdapterOf nic == null
  ) nics;
  adaptersDeclaredForVhost = builtins.length vhostNicWithoutAdapter == 0;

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
    && modelDeclaredForVhost
    && adaptersDeclaredForVhost;

  # A BINDING THAT CANNOT BE RENDERED IS A HARD FAILURE, NOT A WARNING.
  #
  # These were warnings and the module then emitted `-nic none`: a legacy binding
  # (no explicit NIC set, a duplicate nicId, a vhost NIC with no `hostAdapter` or
  # `model`) rendered *successfully* with the QEMU NIC output silently suppressed.
  # The rendered host then had no network and every layer reported success -- the
  # exact failure mode FS-982-HDS-010-SDS-010-SMS-130 exists to prevent. A warning
  # in the renderer is a decision to continue with less than the model asked for;
  # the renderer does not get to make that decision.
  fail = code: message: throw "FS-982-HDS-010-SDS-010-SMS-130: ${code} [platform-binding]: ${message}";
  _valid =
    if !targetPresent then
      (if bindingDeclaresVmTargets then
        fail "VM_NIC_PLATFORM_BINDING_MISSING"
          "the validated NixOS binding declares VM targets but has no target for host '${hostName}'"
       else
        true)
    else if !explicitNicSet || nics == [ ] || !validNics then
      fail "VM_NIC_BINDING_INVALID"
        "the host target must declare explicitNicSet=true and an ordered non-empty NIC set with stable IDs, explicit bridge attachments and, for a vhost NIC, hostAdapter + model"
    else if duplicateIds then
      fail "VM_NIC_DUPLICATE_OWNER" "the host target repeats a nicId"
    else if !expectedCountValid then
      fail "VM_NIC_CARDINALITY_MISMATCH" "expectedNicCount does not match the ordered NIC set"
    else if !adaptersDeclaredForVhost then
      fail "VM_NIC_ADAPTER_MISSING"
        "a vhost NIC states no hostAdapter; the renderer will not compose a host device name for the binding"
    else if !modelDeclaredForVhost then
      fail "VM_NIC_MODEL_MISSING"
        "a vhost NIC states no device model; the renderer will not choose one for the binding"
    else
      true;

  vhostQueues = nic: if builtins.isInt (nic.queues or null) then nic.queues else 1;
  # THE ADAPTER NAMES ARE THE BINDING'S FACTS.
  #
  # This module composed `"tap-${nicId}"` and `"vnic-${nicId}"` itself. Those are
  # realization facts -- the host creates the tap, QEMU attaches the device to the
  # netdev id -- and a name the binding does not state is a name the renderer
  # invented. The binding now carries `hostAdapter` and `containerAdapter`
  # (nixos/library/10-vms/nixos-shell-vm/renderer-pipeline-producer.nix); the
  # renderer reads them and, for a vhost NIC that needs both, emits nothing unless
  # both are present.
  hostAdapterOf = nic: if builtins.isString (nic.hostAdapter or null) then nic.hostAdapter else null;
  # `id=` IS A LOCAL TOKEN, NOT A REALIZATION FACT.
  #
  # The QEMU netdev id only has to be unique inside one argument list; no host, no
  # model and no NixOS system names it. Composing it here is not the invention the
  # `tap-`/`vnic-` names were: those were device identities the host and the guest
  # had to agree on. A binding that wants to state it may (`containerAdapter`);
  # otherwise the renderer's own token is derived from the NIC it renders.
  containerAdapterOf = nic:
    if builtins.isString (nic.containerAdapter or null) then nic.containerAdapter
    else "vnic-${nic.nicId}";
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
      "tap,id=${containerAdapterOf nic},ifname=${hostAdapterOf nic},script=no,downscript=no,vhost=on,queues=${toString queues}"
      "-device"
      "${nic.model},netdev=${containerAdapterOf nic}${macDevice},mq=on,vectors=${toString (2 * queues + 2)}"
    ];

  optionFor = nic: if isVhostNic nic then vhostOptionsFor nic else [ (plainOptionFor nic) ];
in
{
  handled = bindingDeclaresVmTargets;
  # `rendered` answers "did this binding produce NIC output?", so a consumer may
  # use it to decide whether to emit QEMU options at all. It must therefore be
  # false when there is no output to emit.
  #
  # It used to be `builtins.seq _valid true`, which is true for every binding
  # that does not *fail* -- including one that declares no `vmTargets` at all,
  # which is the correct answer for a non-VM host (the s-nodus board). The flake
  # gate reads `rendered` to decide whether to emit
  # `virtualisation.qemu.networkingOptions`, so such a host still got QEMU
  # options and failed to evaluate wherever the qemu-vm module is not imported:
  #
  #   The option `specialisation.<name>.configuration.virtualisation.qemu'
  #   does not exist
  #
  # `_valid` is still forced first, so a binding that should fail closed fails
  # here exactly as before rather than being silently reported as unrendered.
  rendered = builtins.seq _valid valid;
  # Force the binding verdict before any argument is produced, so a consumer that
  # reads only `networkingOptions` cannot render a legacy binding silently.
  networkingOptions = builtins.seq _valid (if valid then [ "-nic none" ] ++ lib.concatMap optionFor nics else [ ]);
  provenance =
    if !valid then
      [ ]
    else
      map (nic: {
        inherit (nic) nicId attachment;
        hostAdapter = hostAdapterOf nic;
        containerAdapter = containerAdapterOf nic;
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
        tap = hostAdapterOf nic;
        bridge = nic.attachment.name;
      }) (builtins.filter isVhostNic nics);

}
