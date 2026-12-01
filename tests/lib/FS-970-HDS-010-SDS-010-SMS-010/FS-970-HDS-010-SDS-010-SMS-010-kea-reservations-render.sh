#!/usr/bin/env bash
# GAMP-ID: FS-970-HDS-010-SDS-010-SMS-010
# GAMP-SCOPE: software-module-test
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

template_from_command() {
  awk '{ for (i = 1; i <= NF; i++) if ($i == "--template") { print $(i + 1); exit } }' <<<"$1"
}

# Realise the derivation the evaluation named. The derivation travels in the
# command's string context (see the evals below): `nix derivation show <output>`
# needs the output's deriver in the store DB, and on a fresh CI store it answers
# `{"derivations":null}` -- which killed shard 9 of run 46599254201 in jq
# instead of naming the path that was missing.
realize_template() {
  local label="$1"
  local drv
  drv="$(require_derivation "${label}" "$2")"
  nix-store --realise "${drv}" >/dev/null
}

kea4_json="$(
  env REPO_ROOT="${repo_root}" nix eval --json \
    --extra-experimental-features 'nix-command flakes' \
    --impure --expr '
      let
        repoRoot = builtins.getEnv "REPO_ROOT";
        flake = builtins.getFlake ("path:" + repoRoot);
        lib = flake.inputs.nixpkgs.lib;
        pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
        kea = import (repoRoot + "/s88/ControlModule/access/render/kea.nix") {
          inherit lib pkgs;
          scope = {
            fileStem = "client-v4";
            interfaceName = "tenant-client";
            subnetId = 1;
            subnet = "10.20.20.0/24";
            pool = "10.20.20.100 - 10.20.20.199";
            router = "10.20.20.1";
            dnsServers = [ "10.20.20.1" ];
            domain = "lan.";
            reservations = [{
              mac = "02:10:20:00:00:10";
              address = "10.20.20.10";
              cidr = "10.20.20.10/32";
              hostOffset = 10;
              hostname = "client-fixed-10";
            }];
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
          };
        };
      in
        let
          command = builtins.toString kea.systemd.services."gen-kea-client-v4".serviceConfig.ExecStart;
          templateDrv = builtins.filter (
            path: builtins.match ".*-template[.]json[.]drv" path != null
          ) (builtins.attrNames (builtins.getContext command));
        in
        {
          inherit command;
          templateDrv = if templateDrv == [ ] then null else builtins.head templateDrv;
        }
    '
)"
kea4_command="$(jq -r '.command' <<<"${kea4_json}")"

kea4_firewall_contract="$(
  env REPO_ROOT="${repo_root}" nix eval --json \
    --extra-experimental-features 'nix-command flakes' \
    --impure --expr '
      let
        repoRoot = builtins.getEnv "REPO_ROOT";
        flake = builtins.getFlake ("path:" + repoRoot);
        lib = flake.inputs.nixpkgs.lib;
        pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
        kea = import (repoRoot + "/s88/ControlModule/access/render/kea.nix") {
          inherit lib pkgs;
          scope = {
            fileStem = "client-v4";
            interfaceName = "tenant-client";
            subnetId = 1;
            subnet = "10.20.20.0/24";
            pool = "10.20.20.100 - 10.20.20.199";
            router = "10.20.20.1";
            dnsServers = [ "10.20.20.1" ];
            domain = "lan.";
            leaseState = null;
          };
        };
        service = kea.systemd.services."kea-dhcp4-client-v4";
        firewall = kea.systemd.services."nft-allow-dhcp4-client-v4";
      in {
        command = firewall.serviceConfig.ExecStart;
        serviceAfter = service.after;
        serviceRequires = service.requires;
        firewallAfter = firewall.after;
        firewallRequires = firewall.requires;
      }
    '
)"

jq -e '
  (.command | test("allow-dhcp-service[.]sh.*ipv4.*tenant-client.*67.*allow-dhcp4-service-client-v4"))
  and (.serviceAfter | index("nft-allow-dhcp4-client-v4.service") != null)
  and (.serviceRequires | index("nft-allow-dhcp4-client-v4.service") != null)
  and (.firewallAfter | index("nftables.service") != null)
  and (.firewallRequires | index("nftables.service") != null)
' <<<"${kea4_firewall_contract}" >/dev/null \
  || fail "FAIL kea-reservations-render: interface-scoped DHCPv4 firewall contract missing"

kea6_json="$(
  env REPO_ROOT="${repo_root}" nix eval --json \
    --extra-experimental-features 'nix-command flakes' \
    --impure --expr '
      let
        repoRoot = builtins.getEnv "REPO_ROOT";
        flake = builtins.getFlake ("path:" + repoRoot);
        lib = flake.inputs.nixpkgs.lib;
        pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
        kea = import (repoRoot + "/s88/ControlModule/access/render/kea-dhcp6.nix") {
          inherit lib pkgs;
          scope = {
            fileStem = "client-v6";
            interfaceName = "tenant-client";
            subnetId = 1;
            subnet = "fd42:dead:beef:20::/64";
            pool = "fd42:dead:beef:20::100 - fd42:dead:beef:20::1ff";
            dnsServers = [ "fd42:dead:beef:20::1" ];
            domain = "lan.";
            reservations = [{
              mac = "02:10:20:00:00:10";
              address = "fd42:dead:beef:20:0:0:0:10";
              cidr = "fd42:dead:beef:20:0:0:0:10/128";
              hostOffset = 16;
              hostname = "client-fixed-10";
            }];
            leaseState = {
              service = "dhcpv6";
              id = "client-v6";
              kind = "lease-state";
              mode = "ephemeral";
              required = false;
              interface = "tenant-client";
              tenant = "client";
              source = "inventory-realization";
              runtimeLocation = "ephemeral";
            };
          };
        };
      in
        let
          command = builtins.toString kea.systemd.services."gen-kea-dhcp6-client-v6".serviceConfig.ExecStart;
          templateDrv = builtins.filter (
            path: builtins.match ".*-template[.]json[.]drv" path != null
          ) (builtins.attrNames (builtins.getContext command));
        in
        {
          inherit command;
          templateDrv = if templateDrv == [ ] then null else builtins.head templateDrv;
        }
    '
)"
kea6_command="$(jq -r '.command' <<<"${kea6_json}")"

kea4_template="$(template_from_command "${kea4_command}")"
kea6_template="$(template_from_command "${kea6_command}")"
[[ -n "${kea4_template}" && -n "${kea6_template}" ]] \
  || fail "FAIL kea-reservations-render: materializer command omitted a config template"

realize_template kea-reservations-render-v4 "$(jq -r '.templateDrv // ""' <<<"${kea4_json}")"
realize_template kea-reservations-render-v6 "$(jq -r '.templateDrv // ""' <<<"${kea6_json}")"

jq -e '
  .Dhcp4.subnet4[0].reservations
  == [{
    "hw-address": "02:10:20:00:00:10",
    "ip-address": "10.20.20.10",
    "hostname": "client-fixed-10"
  }]
' "${kea4_template}" >/dev/null \
  || fail "FAIL kea-reservations-render: DHCPv4 static reservation missing from template"

jq -e '
  .Dhcp6.subnet6[0].reservations
  == [{
    "hw-address": "02:10:20:00:00:10",
    "ip-addresses": ["fd42:dead:beef:20:0:0:0:10"],
    "hostname": "client-fixed-10"
  }]
' "${kea6_template}" >/dev/null \
  || fail "FAIL kea-reservations-render: DHCPv6 static reservation missing from template"

grep -F 'runtime-reservation-materializer.py' <<<"${kea4_command}${kea6_command}" >/dev/null \
  || fail "FAIL kea-reservations-render: config generation bypasses the standalone materializer"

echo "PASS kea-reservations-render"
