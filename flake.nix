{
  description = "network-renderer-nixos";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    nixos-network-compiler.url = "github:esp0xdeadbeef/nixos-network-compiler";
    nixos-network-compiler.inputs.nixpkgs.follows = "nixpkgs";
    nixos-network-compiler.inputs.network-labs.follows = "network-labs";

    network-control-plane-model.url = "github:esp0xdeadbeef/network-control-plane-model";
    network-control-plane-model.inputs.nixpkgs.follows = "nixpkgs";
    network-control-plane-model.inputs.network-labs.follows = "network-labs";
    network-control-plane-model.inputs.network-forwarding-model.follows = "network-forwarding-model";

    network-control-plane-model.inputs.network-forwarding-model.inputs.network-compiler.follows =
      "network-compiler";

    network-compiler.url = "github:esp0xdeadbeef/network-compiler";
    network-compiler.inputs.network-labs.follows = "network-labs";

    network-forwarding-model.url = "github:esp0xdeadbeef/network-forwarding-model";
    network-forwarding-model.inputs.nixpkgs.follows = "nixpkgs";
    network-forwarding-model.inputs.network-labs.follows = "network-labs";
    network-forwarding-model.inputs.network-compiler.follows = "network-compiler";

    network-realization-model.url = "github:esp0xdeadbeef/network-realization-model";
    network-realization-model.inputs.nixpkgs.follows = "nixpkgs";

    network-labs.url = "github:esp0xdeadbeef/network-labs";
    network-labs.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-network-compiler,
      network-control-plane-model,
      network-forwarding-model,
      network-realization-model,
      network-labs,
      ...
    }:
    let
      lib = nixpkgs.lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = lib.genAttrs systems;

      api = import ./s88/Enterprise/default.nix {
        inherit lib;
        repoRoot = ./.;
        flakeInputs = {

          inherit
            nixpkgs
            nixos-network-compiler
            network-control-plane-model
            network-forwarding-model
            network-realization-model
            ;
        };
      };

      hostModule =
        {
          cpm ? null,
          controlPlane ? null,
          hostName,
          system ? null,
          ...
        }@rendererInput:
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          resolvedSystem = if system != null then system else pkgs.stdenv.hostPlatform.system;
          effectiveCpm = if cpm != null then cpm else controlPlane;
          artifactCompilerOut =
            if rendererInput ? compilerOut then
              rendererInput.compilerOut
            else if effectiveCpm != null && builtins.isAttrs effectiveCpm && effectiveCpm ? compilerOut then
              effectiveCpm.compilerOut
            else
              null;
          artifactForwardingOut =
            if rendererInput ? forwardingOut then
              rendererInput.forwardingOut
            else if effectiveCpm != null && builtins.isAttrs effectiveCpm && effectiveCpm ? forwardingOut then
              effectiveCpm.forwardingOut
            else
              null;
          hostBuild = api.renderer.buildHostFromControlPlane {
            controlPlaneOut =
              if effectiveCpm != null then
                effectiveCpm
              else
                throw "network-renderer-nixos hostModule: 'cpm' or 'controlPlane' (control plane model) is required. Per FS-310, renderers consume ONLY CPM output.";
            selector = hostName;
            system = resolvedSystem;
            compilerOut = artifactCompilerOut;
            forwardingOut = artifactForwardingOut;

            canonicalCollectionsInput =
              if rendererInput ? canonicalCollections && builtins.isAttrs rendererInput.canonicalCollections then
                rendererInput.canonicalCollections
              else
                api.canonicalFromCpm effectiveCpm;
          };
          rendered = hostBuild.renderedHost;
          renderedNetdevs = rendered.netdevs or { };
          renderedNetworks = rendered.networks or { };
          renderedContainers = rendered.containers or { };
          requiresNetworkd = import ./s88/ControlModule/render/host-networkd-requirement.nix { };
          userLib = rendererInput.lib or lib;

          hostManagementRender = import ./s88/ControlModule/render/host-management.nix {
            inherit lib hostName renderedNetworks;
            cpm = effectiveCpm;

            canonicalCollections = rendererInput.canonicalCollections or { };
          };
          vmNicRender = import ./s88/ControlModule/render/vm-nics.nix {
            inherit lib hostName;
            platformBinding = rendererInput.validatedPlatformBinding or null;
          };

          containerBridges = import ./s88/ControlModule/render/container-bridges.nix {
            inherit lib hostName renderedNetdevs;
            platformBinding = rendererInput.validatedPlatformBinding or null;
          };
          hostCompatibilityDiagnostics =
            import ./s88/ControlModule/render/host-compatibility-diagnostics.nix
              {
                inherit lib config;
                vmNicHandled = vmNicRender.handled;
              };

          mgmtHost =
            if effectiveCpm != null && effectiveCpm ? deploymentHosts then
              effectiveCpm.deploymentHosts.${hostName} or null
            else
              null;
          mgmtUplink =
            if mgmtHost != null && mgmtHost ? uplinks then mgmtHost.uplinks.management or null else null;
          mgmtMode = if mgmtUplink != null && mgmtUplink ? mode then mgmtUplink.mode else null;
          mgmtParent = if mgmtUplink != null && mgmtUplink ? parent then mgmtUplink.parent else null;
          mgmtVlanId = if mgmtMode == "vlan" && mgmtUplink ? vlan then mgmtUplink.vlan else null;

          mgmtIpv4 = if mgmtUplink != null && mgmtUplink ? ipv4 then mgmtUplink.ipv4 else null;

          mgmtAddressIsDhcp =
            hostManagementRender.manageDhcp || (mgmtIpv4 != null && (mgmtIpv4.enable or false) == true);

          mgmtValidate =
            if mgmtAddressIsDhcp && !hostManagementRender.handled then
              if mgmtMode == null then
                throw "network-renderer-nixos: host ${hostName} management uplink has ipv4.enable=true but no 'mode' field (must be 'vlan' or 'native')"
              else if mgmtParent == null then
                throw "network-renderer-nixos: host ${hostName} management uplink has ipv4.enable=true but no 'parent' field (must be the physical interface name, e.g. 'eth0' or 'enp1s0')"
              else if mgmtMode == "vlan" && mgmtVlanId == null then
                throw "network-renderer-nixos: host ${hostName} management uplink mode=vlan but no 'vlan' field"
              else
                null
            else
              null;

          renderedHasMgmtVlan =
            mgmtVlanId != null
            && builtins.hasAttr "11-${mgmtParent}.${toString mgmtVlanId}" renderedNetdevs
            && builtins.hasAttr "20-${mgmtParent}" renderedNetworks
            && builtins.hasAttr "21-${mgmtParent}.${toString mgmtVlanId}" renderedNetworks
            && builtins.hasAttr "30-vlan${toString mgmtVlanId}" renderedNetworks;

          renderedHasNativeMgmt =
            mgmtAddressIsDhcp
            && mgmtMode == "native"
            && mgmtParent != null
            && builtins.hasAttr "20-${mgmtParent}" renderedNetworks;

          legacyMgmtNetdevs =
            if mgmtVlanId != null then
              {
                "10-${mgmtParent}.${toString mgmtVlanId}" = {
                  netdevConfig = {
                    Name = "${mgmtParent}.${toString mgmtVlanId}";
                    Kind = "vlan";
                  };
                  vlanConfig = {
                    Id = mgmtVlanId;
                  };
                };
                "20-vlan${toString mgmtVlanId}" = {
                  netdevConfig = {
                    Name = "vlan${toString mgmtVlanId}";
                    Kind = "bridge";
                  };
                };
              }
            else
              { };

          legacyMgmtNetworks =
            if mgmtVlanId != null then
              {
                "10-${mgmtParent}" = {
                  matchConfig.Name = mgmtParent;
                  networkConfig = {
                    DHCP = "no";
                    LinkLocalAddressing = "no";
                    VLAN = [ "${mgmtParent}.${toString mgmtVlanId}" ];
                  };
                };
                "20-${mgmtParent}.${toString mgmtVlanId}" = {
                  matchConfig.Name = "${mgmtParent}.${toString mgmtVlanId}";
                  networkConfig = {
                    DHCP = "no";
                    LinkLocalAddressing = "no";
                    Bridge = "vlan${toString mgmtVlanId}";
                  };
                };
                "30-vlan${toString mgmtVlanId}" = {
                  matchConfig.Name = "vlan${toString mgmtVlanId}";
                  networkConfig = {
                    DHCP = "ipv4";
                    LinkLocalAddressing = "no";
                    IPv6AcceptRA = "no";
                  };
                };
              }
            else if mgmtAddressIsDhcp && mgmtMode == "native" && mgmtParent != null then
              {

                "10-${mgmtParent}" = {
                  matchConfig.Name = mgmtParent;
                  networkConfig = {
                    DHCP = "ipv4";
                    LinkLocalAddressing = "no";
                    IPv6AcceptRA = "no";
                  };
                };
              }
            else
              { };

          mgmtNetdevs =
            if hostManagementRender.handled then
              { }
            else if renderedHasMgmtVlan then
              { }
            else
              legacyMgmtNetdevs;

          mgmtNetworks =
            hostManagementRender.networks
            // (
              if hostManagementRender.handled || renderedHasMgmtVlan || renderedHasNativeMgmt then
                { }
              else
                legacyMgmtNetworks
            );

          mgmtCarriers = import ./s88/ControlModule/render/host-bridge-carriers.nix { inherit lib; } {
            netdevs = mgmtNetdevs;
            networks = mgmtNetworks;
          };
          mgmtNetdevsFinal = mgmtCarriers.netdevs;
          mgmtNetworksFinal = mgmtCarriers.networks;

          mgmtDhcpOverride =
            if !hostManagementRender.handled && renderedHasMgmtVlan && mgmtAddressIsDhcp then
              {
                "30-vlan${toString mgmtVlanId}" =
                  let
                    existing = renderedNetworks."30-vlan${toString mgmtVlanId}" or { };
                  in
                  existing
                  // {
                    networkConfig = (existing.networkConfig or { }) // {
                      DHCP = "ipv4";
                      LinkLocalAddressing = "no";
                      IPv6AcceptRA = "no";
                    };
                  };
              }
            else
              { };

          hostRequiresNetworkd = requiresNetworkd {
            inherit renderedContainers;
            renderedNetdevs = renderedNetdevs // mgmtNetdevsFinal;
            renderedNetworks = renderedNetworks // mgmtNetworksFinal;
          };

          publicIngressConfig = import ./s88/ControlModule/module/public-ingress.nix {
            lib = userLib;
            inherit pkgs hostName;
            controlPlane = effectiveCpm;
            runtimeFacts = rendererInput.runtimeFacts or { };

            canonicalCollections = rendererInput.canonicalCollections or { };
          };
          dnsValidationAuthorityConfig = import ./s88/ControlModule/module/dns-validation-authority.nix {
            lib = userLib;
            inherit pkgs hostName;
            controlPlane = effectiveCpm;

            canonicalCollections = rendererInput.canonicalCollections or { };
          };
        in
        {
          imports = [
            hostBuild.artifactModule
            publicIngressConfig
            dnsValidationAuthorityConfig
          ];

          # `vm-nics.nix` reports an unrenderable binding as a hard failure, not
          # a warning, so there is no warnings attribute to collect here.
          warnings =
            hostManagementRender.warnings
            ++ hostCompatibilityDiagnostics.warnings;

          assertions =
            let
              v2_server = config.containers.access-vlan2.config.services.unbound.settings.server or { };
              v2_lz = v2_server.local-zone or [ ];
              v2_ld = v2_server.local-data or [ ];
              v2_inc = v2_server.include or [ ];
              v3_server = config.containers.access-vlan3.config.services.unbound.settings.server or { };
              v3_lz = v3_server.local-zone or [ ];
              v3_acl = v3_server.access-control or [ ];
              core_server = config.containers.core.config.services.unbound.settings.server or { };
              core_acl = core_server.access-control or [ ];
              core_fwd = config.containers.core.config.services.unbound.settings.forward-zone or [ ];
              forced = builtins.deepSeq [
                v2_lz
                v2_ld
                v2_inc
                v3_lz
                v3_acl
                core_acl
                core_fwd
              ] true;
            in
            [
              {
                assertion = forced;
                message = "container DNS config evaluated for parity contract";
              }
            ];

          networking.useNetworkd = lib.mkIf hostRequiresNetworkd true;
          systemd.network.enable = lib.mkIf hostRequiresNetworkd true;
          networking.useDHCP = lib.mkIf hostRequiresNetworkd false;
          networking.useHostResolvConf = userLib.mkForce false;

          systemd.network.netdevs = renderedNetdevs // mgmtNetdevsFinal;
          environment.etc."network-artifacts/container-veth-attachments.json".text = builtins.toJSON {
            attachments = containerBridges.vethAttachments (rendered.containers or { });
            renderedContainerNames = builtins.attrNames (rendered.containers or { });
            renderedContainerVeths = builtins.mapAttrs (_: c: builtins.attrNames (c.extraVeths or { })) (
              rendered.containers or { }
            );
            bindingTargets =
              (rendererInput.validatedPlatformBinding or { }).categories.deployment.containerTargets or { };
          };

          systemd.network.networks =
            renderedNetworks
            // mgmtNetworksFinal
            // mgmtDhcpOverride

            // builtins.listToAttrs (
              map (veth: {
                name = "40-${veth}";
                value = {
                  matchConfig.Name = veth;
                  networkConfig.Bridge = (containerBridges.vethAttachments (rendered.containers or { })).${veth};
                };
              }) (builtins.attrNames (containerBridges.vethAttachments (rendered.containers or { })))
            );
          containers =
            let

              forcedContainers = builtins.mapAttrs (
                cn: ccfg:
                if builtins.isAttrs (ccfg.config or null) then
                  let
                    _force = builtins.deepSeq (ccfg.config.services.unbound.settings or null) null;
                  in
                  ccfg
                else
                  ccfg
              ) renderedContainers;
            in

            containerBridges.applyAll forcedContainers;

          systemd.services = builtins.listToAttrs (
            map (name: {
              name = "container@${name}";
              value = {
                after = [ "sops-nix.service" ];
              };
            }) (builtins.attrNames (rendered.containers or { }))
          );

          boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkOverride 1500 true;
        }
        // lib.optionalAttrs vmNicRender.rendered {
          virtualisation.qemu.networkingOptions = lib.mkForce vmNicRender.networkingOptions;
          environment.etc."network-artifacts/vm-nic-provenance.json".text =
            builtins.toJSON vmNicRender.provenance;
        }
        // builtins.seq mgmtValidate { };

      canonicalRendererInput =
        {
          bundle,
          platformBinding ? null,
        }:
        network-realization-model.lib.validateRendererInput {
          inherit bundle platformBinding;
          expectedTarget = "nixos";
        };

      canonicalHostModule =
        {
          bundle,
          platformBinding ? null,
          ...
        }@rendererInput:
        let
          validated = canonicalRendererInput { inherit bundle platformBinding; };
          forwarded = builtins.removeAttrs rendererInput [
            "bundle"
            "platformBinding"
          ];
        in
        hostModule (
          forwarded
          // {

            cpm = validated.structuralView;

            canonicalCollections = validated.canonical or { };
            canonicalBundleIdentity = validated.bundleIdentity;
            canonicalBindingIdentity = validated.bindingIdentity;
            validatedPlatformBinding = validated.validatedPlatformBinding or null;
          }
        );

      canonicalBuildHost =
        {
          bundle,
          platformBinding ? null,
          ...
        }@rendererInput:
        let
          validated = canonicalRendererInput { inherit bundle platformBinding; };
          forwarded = builtins.removeAttrs rendererInput [
            "bundle"
            "platformBinding"
          ];
          rendered = api.renderer.buildHostFromControlPlane (
            forwarded
            // {

              controlPlaneOut = validated.structuralView;

              canonicalCollectionsInput = validated.canonical or { };
            }
          );
        in
        rendered
        // {
          canonicalInput = {
            bundleIdentity = validated.bundleIdentity;
            bindingIdentity = validated.bindingIdentity;
            requestScope = validated.requestScope;
          };
        };

      mkVmApiForSystem =
        system:
        let
          buildVm =
            {
              cpm ? null,
              boxName,
              simulatedContainerDefaults ? { },
            }:
            let
              hostBuild = api.renderer.buildHostFromControlPlane {
                controlPlaneOut =
                  if cpm != null then
                    cpm
                  else
                    throw "network-renderer-nixos buildVm: 'cpm' (control plane model) is required.";
                selector = boxName;
                inherit system;
              };

              renderedHost = hostBuild.renderedHost;

              renderedContainersRaw = renderedHost.containers or { };

              renderedContainers = lib.mapAttrs (
                _name: container:
                simulatedContainerDefaults // (if builtins.isAttrs container then container else { })
              ) renderedContainersRaw;
            in
            {
              inherit boxName;

              renderedNetdevs = renderedHost.netdevs or { };
              renderedNetworks = renderedHost.networks or { };
              inherit renderedContainers;

              inherit (hostBuild) compilerOut forwardingOut controlPlaneOut;

              artifactModule =
                { ... }:
                {
                  environment.etc."network-artifacts/compiler.json".text = builtins.toJSON hostBuild.compilerOut;
                  environment.etc."network-artifacts/forwarding.json".text = builtins.toJSON hostBuild.forwardingOut;
                  environment.etc."network-artifacts/control-plane.json".text =
                    builtins.toJSON hostBuild.controlPlaneOut;
                };
            };
        in
        {
          vm = {
            build = buildVm;
          };
        };

      mkLibForSystem =
        system:
        let
          vmApi = mkVmApiForSystem system;
        in
        api
        // vmApi
        // {
          capabilities.delegatedPrefixTenantRoutes = true;
          capabilities.publicIngressNatIntent = true;
          renderer =
            api.renderer
            // {
              inherit hostModule;
              canonical = {
                buildHost = canonicalBuildHost;
                hostModule = canonicalHostModule;
                hostConfiguration =
                  rendererInput:
                  let
                    module = canonicalHostModule rendererInput;
                    evaluated = nixpkgs.lib.nixosSystem {
                      inherit system;
                      modules = [ module ];
                    };
                  in
                  evaluated.config;
                validateInput = canonicalRendererInput;
              };
            }
            // vmApi;
        };
    in
    {

      devShells = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          default = pkgs.mkShell {
            name = "network-tests";
            packages = [
              pkgs.git
              pkgs.jq
              pkgs.openssh
              pkgs.python3
              pkgs.ripgrep
              pkgs.zstd
              pkgs.sops
              pkgs.age
            ];
          };
        }
      );

      lib = api // {
        renderer = api.renderer // {
          inherit hostModule;
          canonical = {
            buildHost = canonicalBuildHost;
            hostModule = canonicalHostModule;
            validateInput = canonicalRendererInput;
          };
        };
      };

      libBySystem = forAllSystems mkLibForSystem;

      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          renderDryConfig = import ./s88/Unit/tools/render-dry-config-app.nix {
            inherit pkgs self;
          };
        in
        {
          jq = pkgs.jq;
          render-dry-config = renderDryConfig;
          default = renderDryConfig;
        }
      );

      apps = forAllSystems (
        system:
        let
          program = "${self.packages.${system}.render-dry-config}/bin/render-dry-config";
        in
        {
          render-dry-config = {
            type = "app";
            inherit program;
          };

          default = {
            type = "app";
            inherit program;
          };
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          bundle = network-realization-model.lib.realize {
            input = import "${network-realization-model}/examples/cpm-result.nix";
            requestScope = {
              kind = "complete-artifact";
              identity = "nixos-renderer-boundary";
            };
            rootLockIdentity = "network-renderer-nixos-flake-lock";
            producerRevision = network-realization-model.rev;
          };
          accepted = canonicalRendererInput { inherit bundle; };
          rawRejected =
            !(builtins.tryEval (
              builtins.deepSeq (canonicalRendererInput {
                bundle = { kind = "network-control-plane-artifact"; };
              }) true
            )).success;
        in
        assert accepted.bundleIdentity == bundle.bundleIdentity;
        assert rawRejected;
        {
          canonical-renderer-input = pkgs.runCommand "network-renderer-nixos-canonical-input" { } ''
            touch "$out"
          '';

          no-inference-guard = pkgs.runCommand "network-renderer-nixos-no-inference-guard" { } ''
            ${pkgs.bash}/bin/bash ${./scripts/no-inference-guard.sh} --repo ${./.} --paths s88
            touch "$out"
          '';
        }
      );
    };
}
