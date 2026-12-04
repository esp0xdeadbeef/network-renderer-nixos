# NUKED: this file decided which firewall rules exist. Do not bring it back.
#
# The rule SET is model meaning, and the collection is named now:
#
#   use `canonicalFirewallRules` (network-realization-schema b041584)
#       { inputRules; forwardRules; outputRules; natRules; runtimeAddressSets }
#   published by network-control-plane-model and projected by
#   network-realization-model.
#
# A rule whose address is only known at runtime (dynamic public IPv4/IPv6) states
# `runtimeAddressSet = "<set>";` and the host fills that nft set on boot — that is
# how a rule stays out of static config without the renderer inventing one.
#
# See s88/ControlModule/firewall/default.nix, which now maps the collection into
# the emission layer and fails closed with this path when a target needs a
# firewall and the bundle publishes none.
#
# Named by FS-310-HDS-010-SDS-010-SMS-110 / SMS-111; the contract entry that keeps
# this gone is network-realization-model/lib/renderer-input-contract.nix.
throw "FS-310-HDS-010-SDS-010-SMS-110: firewall rules are not built in the renderer; use canonicalFirewallRules from network-control-plane-model (via network-realization-model)"
