# NUKED: this file built policy in the renderer. Do not bring it back.
#
# The rules it produced (which ingress carries a scope, which lanes exist, the
# suppress-main rule, the return routes) are POLICY, and policy is a canonical
# collection now:
#
#   use `canonicalPolicyRules` (network-realization-schema b041584) published by
#   network-control-plane-model and projected by network-realization-model.
#
# See network-renderer-nixos s88/ControlModule/render/container-networks/policy-routing.nix,
# which maps that collection to systemd-networkd and fails closed with this path
# when the bundle carries policy scope but publishes no plan.
#
# The same files were named in FS-310-HDS-040-SDS-010-SMS-101 and
# FS-380-HDS-020-SDS-010-SMS-050; the contract entry that keeps them gone is
# network-realization-model/lib/renderer-input-contract.nix ("canonicalPolicyRules").
throw "FS-310-HDS-040-SDS-010-SMS-101: policy is not built in the renderer; use canonicalPolicyRules from network-control-plane-model (via network-realization-model)"
