#!/usr/bin/env bash
# GAMP-ID: FS-465-HDS-010-SDS-010-SMS-020
# GAMP-SCOPE: software-module-test
#
# SPEC:   GAMP/SMS/FS-465-HDS-010-SDS-010-SMS-020.md
# OWNER:  network-renderer-nixos
# MODULE: overlay path MTU advertisement consumer (DHCPv4 + IPv6 RA)
#
# FS-465 applies to every selected overlay technology. The case renders both
# client-advertisement surfaces directly from one contract per technology:
#
#   positive 1  wireguard-named contract -> interface-mtu 1320 + AdvLinkMTU 1320
#   positive 2  nebula-named contract    -> interface-mtu 1300 + AdvLinkMTU 1300
#   negative 1  no source technology     -> both surfaces reject the contract
#   negative 2  no contract              -> no option, no directive, no default
#   negative 3  a diagnostic             -> warning naming the code, no value
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

fail() {
  printf 'FAIL overlay-mtu-advertisement: %s\n' "$*" >&2
  exit 1
}

# One scope, shared by every case; the contract is the only field that varies.
scope_expr() {
  local contract="$1"
  cat <<EOF
scope = {
  fileStem = "client-v4";
  interfaceName = "tenant-client";
  subnetId = 1;
  subnet = "10.20.20.0/24";
  pool = "10.20.20.100 - 10.20.20.199";
  router = "10.20.20.1";
  dnsServers = [ "10.20.20.1" ];
  domain = "lan.";
  scopeId = "client";
  reservations = [ ];
  leaseState = {
    service = "dhcp4";
    id = "client-v4";
    kind = "lease-state";
    mode = "ephemeral";
    required = false;
    interface = "tenant-client";
    tenant = "client";
    source = "inventory-realization";
    runtimeLocation = "ephemeral";
  };
  ${contract}
};
EOF
}

ra_expr() {
  local contract="$1"
  printf 'import ("%s" + "/s88/ControlModule/access/render/ra-path-mtu.nix") { scope = { %s }; }' "${repo_root}" "${contract}"
}

kea_expr() {
  local contract="$1"
  printf '
    let
      repoRoot = "%s";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
      %s
      module = import ("%s" + "/s88/ControlModule/access/render/kea.nix") {
        inherit lib pkgs;
        inherit scope;
      };
    in
    module.systemd.services."gen-kea-client-v4".serviceConfig.ExecStart
  ' "${repo_root}" "$(scope_expr "$contract")" "${repo_root}"
}

kea_template() {
  local contract="$1"
  local report
  # Evaluating the generated script forces configJson, and therefore the
  # contract validation. The template is a derivation in the script's context.
  report="$(nix eval --json --no-write-lock-file --impure \
    --extra-experimental-features 'nix-command flakes' \
    --expr "
      let
        rendered = $(kea_expr "$contract");
      in
      { script = rendered; context = builtins.attrNames (builtins.getContext rendered); }
    " 2>"${tmp_dir}/kea.err")" \
    || { cat "${tmp_dir}/kea.err" >&2; fail "the DHCPv4 renderer did not render the advertisement module"; }

  local template template_drv
  template="$(jq -r '.script' <<<"${report}" | grep -o -- '--template [^ ]*' | awk '{print $2}')"
  [[ -n "${template}" ]] || fail "the DHCPv4 renderer built no config template reference"
  template_drv="$(jq -r '.context[] | select(endswith(".json.drv"))' <<<"${report}" | head -1)"
  [[ -n "${template_drv}" ]] || fail "the DHCPv4 renderer exposed no config-template derivation"
  local built
  built="$(nix build --no-link --print-out-paths --no-write-lock-file --impure \
    --extra-experimental-features 'nix-command flakes' \
    "${template_drv}^*" 2>"${tmp_dir}/kea-build.err")" \
    || fail "the DHCPv4 renderer's config template did not build:
$(cat "${tmp_dir}/kea-build.err")"
  [[ -f "${built}" ]] || fail "the DHCPv4 renderer's config template is missing after the build"
  printf '%s\n' "${built}"
}

interface_mtu_of() {
  local template="$1"
  jq -c '[.Dhcp4.subnet4[0]["option-data"][] | select(.name == "interface-mtu") | .data]' "${template}"
}

# --- positive 1: wireguard-named contract ----------------------------------
wg_contract='interfaceMtu = { value = 1320; source = "inventory-overlay"; sourceService = "wireguard"; sourceOverlays = [ "wg-egress" ]; };'
wg_template="$(kea_template "${wg_contract}")"
[[ "$(interface_mtu_of "${wg_template}")" == '["1320"]' ]] \
  || fail "P1 the DHCPv4 surface did not emit interface-mtu 1320 for a wireguard contract: $(interface_mtu_of "${wg_template}")"
wg_ra="$(nix eval --no-write-lock-file --impure --json --expr "$(ra_expr 'pathMtu = { value = 1320; source = "inventory-overlay"; sourceService = "wireguard"; sourceOverlays = [ "wg-egress" ]; };')")" \
  || fail "P1 the IPv6 RA surface rejected a wireguard contract"
jq -e '.directive == "AdvLinkMTU 1320;" and .pathMtu == 1320 and .warnings == []' <<<"${wg_ra}" >/dev/null \
  || fail "P1 the IPv6 RA surface did not emit AdvLinkMTU 1320 for a wireguard contract: ${wg_ra}"

# --- positive 2: nebula-named contract -------------------------------------
nb_contract='interfaceMtu = { value = 1300; source = "inventory-overlay"; sourceService = "nebula"; sourceOverlays = [ "nebula" ]; };'
nb_template="$(kea_template "${nb_contract}")"
[[ "$(interface_mtu_of "${nb_template}")" == '["1300"]' ]] \
  || fail "P2 the DHCPv4 surface did not emit interface-mtu 1300 for a nebula contract: $(interface_mtu_of "${nb_template}")"
nb_ra="$(nix eval --no-write-lock-file --impure --json --expr "$(ra_expr 'pathMtu = { value = 1300; source = "inventory-overlay"; sourceService = "nebula"; sourceOverlays = [ "nebula" ]; };')")" \
  || fail "P2 the IPv6 RA surface rejected a nebula contract"
jq -e '.directive == "AdvLinkMTU 1300;" and .pathMtu == 1300 and .warnings == []' <<<"${nb_ra}" >/dev/null \
  || fail "P2 the IPv6 RA surface did not emit AdvLinkMTU 1300 for a nebula contract: ${nb_ra}"

# --- negative 1: no source technology --------------------------------------
bad_contract='interfaceMtu = { value = 1300; source = "inventory-overlay"; sourceService = ""; sourceOverlays = [ "nebula" ]; };'
if nix eval --json --no-write-lock-file --impure --extra-experimental-features 'nix-command flakes' \
  --expr "$(kea_expr "${bad_contract}")" >/dev/null 2>"${tmp_dir}/bad-kea.err"; then
  fail "N1 the DHCPv4 surface accepted a contract naming no technology"
fi
grep -Fq 'interface-MTU contract' "${tmp_dir}/bad-kea.err" \
  || fail "N1 the DHCPv4 rejection did not name the interface-MTU contract:
$(cat "${tmp_dir}/bad-kea.err")"

if nix eval --no-write-lock-file --impure --json --expr "$(ra_expr 'pathMtu = { value = 1300; source = "inventory-overlay"; sourceService = ""; sourceOverlays = [ "nebula" ]; };')" >/dev/null 2>"${tmp_dir}/bad-ra.err"; then
  fail "N1 the IPv6 RA surface accepted a contract naming no technology"
fi
grep -Fq 'path-MTU contract' "${tmp_dir}/bad-ra.err" \
  || fail "N1 the IPv6 RA rejection did not name the path-MTU contract:
$(cat "${tmp_dir}/bad-ra.err")"

# --- negative 2: no contract -----------------------------------------------
none_template="$(kea_template '')"
[[ "$(interface_mtu_of "${none_template}")" == '[]' ]] \
  || fail "N2 the DHCPv4 surface emitted an interface-mtu with no contract: $(interface_mtu_of "${none_template}")"
none_ra="$(nix eval --no-write-lock-file --impure --json --expr "$(ra_expr '')")" \
  || fail "N2 the IPv6 RA surface failed on an absent contract"
jq -e '.directive == "" and .pathMtu == null and .warnings == []' <<<"${none_ra}" >/dev/null \
  || fail "N2 the IPv6 RA surface emitted a default with no contract: ${none_ra}"

# --- negative 3: a diagnostic instead of a value ---------------------------
diag_ra="$(nix eval --no-write-lock-file --impure --json --expr "$(ra_expr '
  pathMtuDiagnostic = {
    traceId = "FS-465-HDS-010-SDS-010-SMS-010";
    code = "ACCESS_OVERLAY_PATH_MTU_AMBIGUOUS";
    sourceLayer = "inventory";
    message = "two technologies disagree";
  };')")" || fail "N3 the IPv6 RA surface rejected a valid diagnostic"
jq -e '.directive == "" and .pathMtu == null and (.warnings | length) == 1 and (.warnings[0] | test("ACCESS_OVERLAY_PATH_MTU_AMBIGUOUS"))' <<<"${diag_ra}" >/dev/null \
  || fail "N3 the IPv6 RA surface did not report the diagnostic without a value: ${diag_ra}"

# --- recovery: the same scope with the technology restored advertises again -
recovered="$(nix eval --no-write-lock-file --impure --json --expr "$(ra_expr 'pathMtu = { value = 1300; source = "inventory-overlay"; sourceService = "nebula"; sourceOverlays = [ "nebula" ]; };')")"
jq -e '.directive == "AdvLinkMTU 1300;"' <<<"${recovered}" >/dev/null \
  || fail "the recovery run did not advertise the restored technology"

echo "PASS overlay-mtu-advertisement"
