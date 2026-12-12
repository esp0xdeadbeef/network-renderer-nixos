#!/usr/bin/env bash
# GAMP-ID: FS-710-HDS-010-SDS-010-SMS-020
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

source "${repo_root}/tests/lib/test-common.sh"

example_root="${repo_root}/tests/fixtures/s-router-overlay-dns-lane-policy"

nix_eval_true_or_fail "provider-overlay-interface-not-materialized" env \
  REPO_ROOT="${repo_root}" \
  INTENT_PATH="${example_root}/intent.nix" \
  INVENTORY_PATH="${example_root}/inventory-nixos.nix" \
  nix eval \
    --extra-experimental-features 'nix-command flakes' \
    --impure --expr '
      let
        repoRoot = "path:" + builtins.getEnv "REPO_ROOT";
        repoPath = builtins.getEnv "REPO_ROOT";
        intentPath = builtins.getEnv "INTENT_PATH";
        inventoryPath = builtins.getEnv "INVENTORY_PATH";
        flake = builtins.getFlake repoRoot;
        lib = flake.inputs.nixpkgs.lib;
        system = "x86_64-linux";
        built = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/build-host-from-paths.nix") {
          selector = "s-router-test";
          inherit system intentPath inventoryPath;
        };
        runtimeTarget = built.runtimeTargets."espbranch.site-b.espbranch-site-b-b-router-core-nebula";
        rendered = built.renderedHost.containers."b-router-core-nebula";
        evaluated =
          (flake.inputs.nixpkgs.lib.nixosSystem {
            inherit system;
            modules = [ rendered.config ];
          }).config;
        networks = evaluated.systemd.network.networks;
        services = evaluated.systemd.services or { };
        namesWithPrefix = prefix: lib.filter (name: lib.hasPrefix prefix name) (builtins.attrNames services);
        # THE PROVIDER WORK IS A SERVICE, AND WHICH SERVICE IT IS MATTERS.
        #
        # This test asked for two `s88-provider-route-*` services. That list no
        # longer exists for this fixture, on purpose: d0bb2cd2 stops the
        # provider-created route list from installing a
        # gateway-less policy-table default (FS-370-HDS-010-SDS-010-SMS-130),
        # because the lease installs it. The
        # overlay routes here are exactly those defaults, so there is nothing
        # for a route service to do -- while the interface and the 66 policy rules
        # on it are still the provider side, and they are what the renderer must
        # create before traffic can use nebula1.
        providerInterfaceServices = namesWithPrefix "s88-provider-interface";
        providerPolicyRuleServices = namesWithPrefix "s88-provider-policy-rule";
        providerRouteServices = namesWithPrefix "s88-provider-route";
        # THE EXCLUSION ITSELF, AS A NEGATIVE: a provider route that installs
        # 0.0.0.0/0 or ::/0 without a next hop is the on-link default d0bb2cd2
        # removed. Read from the generated script, so a re-introduction fails here
        # rather than on a lab host.
        installsOnLinkDefault =
          name:
          let
            script = services.${name}.serviceConfig.ExecStart or "";
            path = if builtins.isString script then builtins.head (lib.splitString " " script) else "";
            body =
              if builtins.isString path && lib.hasPrefix "/nix/store" path then
                builtins.readFile path
              else
                "";
          in
          (lib.hasInfix "0.0.0.0/0" body && !(lib.hasInfix " via " body))
          || (lib.hasInfix "::/0" body && !(lib.hasInfix " via " body));
        nftRules = evaluated.networking.nftables.ruleset or "";
        # THE OVERLAY IS PROVIDER-CREATED; THE FIREWALL IS THE MODEL.
        #
        # This case used to require `iifname "nebula1" accept`, which the deleted
        # `firewall/policy/core.nix` emitted as `allow-overlay-to-core`. That was
        # renderer-local policy: FS-310-HDS-040-SDS-010-SMS-101 makes
        # canonicalFirewallRules the only firewall authority, and the modeled
        # collection for this target authorizes only the delegated-public-egress
        # pair `upstream -> nebula1`. A blanket overlay input accept has no
        # modeled authority (FS-310-HDS-010-SDS-010-SMS-110, FS-170), so it must
        # stay absent rather than return as a renderer default.
        extraVethNames = builtins.attrNames (rendered.extraVeths or { });
        interfaceNames = builtins.attrNames (runtimeTarget.interfaces or { });
        hasOverlayName = name: lib.hasInfix "overlay" name || lib.hasInfix "ovly" name;
      in
        !(builtins.any hasOverlayName interfaceNames)
        && !(builtins.any hasOverlayName extraVethNames)
        && !(networks ? "10-overlay-west")
        && !(networks ? "10-overlay-east-west")
        && builtins.length providerInterfaceServices >= 1
        && builtins.length providerPolicyRuleServices >= 2
        && !(builtins.any installsOnLinkDefault providerRouteServices)
        && !(lib.hasInfix "iifname \"nebula1\" accept" nftRules)
        # Stateful returns over the overlay are authorized once for the forward
        # chain (ct state established,related accept) rather than per interface
        # pair; the directional accept rule below still pins the overlay path.
        && lib.hasInfix "ct state established,related accept" nftRules
        && lib.hasInfix "iifname \"upstream\" oifname \"nebula1\"" nftRules
    '

echo "PASS provider-overlay-interface-not-materialized"
