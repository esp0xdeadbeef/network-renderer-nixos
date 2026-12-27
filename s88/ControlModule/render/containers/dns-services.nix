{
  lib,
  pkgs,
  renderedModel,
  forwardingIntent ? { },
  uplinks ? { },
  wanUplinkName ? null,
}:

let
  facts = import ./dns-services/facts.nix {
    inherit lib renderedModel forwardingIntent;
  };
in
if facts == null then
  { }
else
  let
    inherit (facts)
      interfaces
      realizedInterfaces
      listenAddresses
      allowFrom
      forwarders
      hasMixedForwarders
      registeredUpstreams
      registeredUpstreams4
      registeredUpstreams6
      localZones
      localRecords
      namespaceFallbackDecisions
      outgoingInterfaces
      recursionMode
      reproducibilityWarnings
      warningCodes
      localForwardZones
      requesterPolicies
      protectedReservationPublications
      dnsEgressPolicy
      validationAuthority
      infraHostTtl
      infraLameTtl
      strictEgress
      dnsFile
      ;

    providerDns = import ./module/provider-dns.nix {
      inherit lib renderedModel uplinks wanUplinkName;
    };
    _providerDnsValid =
      if providerDns.validationErrors == [ ] then
        true
      else
        throw (
          "network-renderer-nixos DNS DNS_PROVIDER_SOURCE_INVALID: "
          + builtins.concatStringsSep "; " providerDns.validationErrors
        );

    controlledAuthority = validationAuthority != null;

    resolverUpstreamHostRoutes =
      let
        routeDestination = route: route.dst or route.Destination or null;
        isV4Address = addr: builtins.isString addr && lib.hasInfix "." addr && !(lib.hasInfix ":" addr);
        forwarderAddresses = lib.unique (lib.filter isV4Address forwarders);
        addressesOf = ifName: ((realizedInterfaces.${ifName} or { }).routes or { }).ipv4 or [ ];
        runtimeNameOf =
          ifName:
          let
            realizedInterface = realizedInterfaces.${ifName} or { };
          in
          realizedInterface.runtimeIfName or realizedInterface.renderedIfName or ifName;
        interfaceCarrying =
          addr:
          let
            candidates = lib.filter (
              ifName: builtins.any (route: routeDestination route == "${addr}/32") (addressesOf ifName)
            ) (builtins.attrNames realizedInterfaces);
          in
          if candidates == [ ] then null else builtins.head candidates;
        nextHopFor =
          ifName:
          let
            candidates = builtins.filter (route: builtins.isString (route.via4 or null)) (addressesOf ifName);
          in
          if candidates == [ ] then null else (builtins.head candidates).via4;
        recordFor =
          addr:
          let
            ifName = interfaceCarrying addr;
            gateway = if ifName == null then null else nextHopFor ifName;
          in
          if ifName == null || gateway == null then
            null
          else
            {
              name = "10-${runtimeNameOf ifName}";
              value = {
                routes = [
                  {
                    Destination = "${addr}/32";
                    Gateway = gateway;
                    GatewayOnLink = true;
                    Metric = 50;
                  }
                ];
              };
            };
      in
      builtins.listToAttrs (builtins.filter (r: r != null) (map recordFor forwarderAddresses));

    rootHintsFile =
      if controlledAuthority then
        pkgs.writeText "controlled-root-hints" (
          builtins.concatStringsSep "\n" (
            [ ". 60 IN NS ${validationAuthority.root.nameServer}" ]
            ++ map (
              address: "${validationAuthority.root.nameServer} 60 IN A ${address}"
            ) validationAuthority.root.ipv4
            ++ map (
              address: "${validationAuthority.root.nameServer} 60 IN AAAA ${address}"
            ) validationAuthority.root.ipv6
          )
          + "\n"
        )
      else
        null;

    dnsFileForwarderMaterializer = pkgs.writeShellScriptBin "dns-file-forwarder-materializer" ''
      set -euo pipefail
      dns_file="$1"
      out_file="$2"
      wait_seconds="''${3:-0}"
      if [ "$wait_seconds" -gt 0 ]; then
        for _ in $(seq 1 "$wait_seconds"); do
          [ -s "$dns_file" ] && break
          sleep 1
        done
      fi
      if [ ! -s "$dns_file" ]; then
        echo "dns-file-forwarder-materializer: provider DNS source $dns_file is missing or empty" >&2
        exit 1
      fi
      mkdir -p "$(dirname "$out_file")"
      v4file="$(mktemp)"
      v6file="$(mktemp)"
      out_tmp="$(mktemp "$(dirname "$out_file")/.provider-forwarders.XXXXXX")"
      trap 'rm -f "$v4file" "$v6file" "$out_tmp"' EXIT
      {
        echo 'forward-zone:'
        echo '  name: "."'
        while IFS= read -r addr; do
          [ -n "$addr" ] || continue
          printf '  forward-addr: %s\n' "$addr"
          case "$addr" in
            *:*) printf '%s\n' "$addr" >> "$v6file" ;;
            *) printf '%s\n' "$addr" >> "$v4file" ;;
          esac
        done < <(tr ',' '\n' < "$dns_file" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$' | sort -u)
      } > "$out_tmp"
      chmod 0644 "$out_tmp"
      mv "$out_tmp" "$out_file"
      if [ -s "$v4file" ] && ${pkgs.nftables}/bin/nft list set inet router s88_dns_provider_upstream4 >/dev/null 2>&1; then
        ${pkgs.nftables}/bin/nft flush set inet router s88_dns_provider_upstream4
        ${pkgs.nftables}/bin/nft add element inet router s88_dns_provider_upstream4 "{ $(paste -sd, "$v4file") }"
      fi
      if [ -s "$v6file" ] && ${pkgs.nftables}/bin/nft list set inet router s88_dns_provider_upstream6 >/dev/null 2>&1; then
        ${pkgs.nftables}/bin/nft flush set inet router s88_dns_provider_upstream6
        ${pkgs.nftables}/bin/nft add element inet router s88_dns_provider_upstream6 "{ $(paste -sd, "$v6file") }"
      fi
    '';

    dnsProviderForwardersReload = pkgs.writeShellScriptBin "dns-provider-forwarders-reload" ''
      set -euo pipefail
      if ${pkgs.systemd}/bin/systemctl is-active --quiet unbound.service; then
        ${pkgs.unbound}/bin/unbound-control -c /etc/unbound/unbound.conf reload
      fi
    '';

    dnsOutgoingInterfaceMaterializer = pkgs.writeShellScriptBin "dns-outgoing-interface-materializer" ''
      set -euo pipefail
      out_file="$1"
      shift
      mkdir -p "$(dirname "$out_file")"
      : > "$out_file"
      for value in "$@"; do
        case "$value" in
          *.*.*.*|*:*)


            echo "outgoing-interface: $value" >> "$out_file"
            ;;
          *)


            ip -4 -o addr show "$value" 2>/dev/null | tr -s ' ' | cut -d' ' -f4 | cut -d'/' -f1 | while read -r ip; do
              [ -n "$ip" ] && echo "outgoing-interface: $ip" >> "$out_file"
            done || true
            ip -6 -o addr show "$value" scope global 2>/dev/null | tr -s ' ' | cut -d' ' -f4 | cut -d'/' -f1 | while read -r ip; do
              [ -n "$ip" ] && echo "outgoing-interface: $ip" >> "$out_file"
            done || true
            ;;
        esac
      done
    '';

    dnsEgressRoutingMaterializer = pkgs.writeShellScriptBin "dns-egress-routing-materializer" ''
      set -euo pipefail
      table_id="$1"
      fwmark="$2"
      priority="$3"
      ifname="$4"
      shift 4










      ip rule add priority "$priority" fwmark "$fwmark" lookup "$table_id" 2>/dev/null || true

      for spec in "$@"; do
        [ -n "$spec" ] || continue
        family="''${spec%% *}"
        rest="''${spec#* }"
        destination="''${rest%% *}"
        if [ "''${rest#* }" = "$rest" ]; then
          via=""
        else
          via="''${rest#* }"
        fi
        if [ "$family" = "ipv6" ]; then ipbin="ip -6"; else ipbin="ip"; fi
        if [ -n "$via" ]; then
          $ipbin route replace "$destination" via "$via" dev "$ifname" onlink table "$table_id" 2>/dev/null || true
        else
          # A provider-created interface (WireGuard/OpenVPN) can appear after
          # this oneshot is scheduled.  Asking `ip route show ... dev` for an
          # absent device exits non-zero; under `set -e` the command
          # substitution aborted the whole unit and left the DNS egress table
          # without a default route.  Treat "not here yet" as an empty lookup;
          # the unit is ordered after the provider interface unit where one
          # exists.
          live_default="$({ $ipbin route show default dev "$ifname" 2>/dev/null || true; } | head -1 || true)"
          live_via="$(printf '%s\n' "$live_default" | sed -n "s/.* via \([^ ]*\).*/\1/p" | head -1 || true)"
          if [ -n "$live_via" ]; then
            $ipbin route replace "$destination" via "$live_via" dev "$ifname" onlink table "$table_id" 2>/dev/null || true
          elif [ -n "$live_default" ]; then
            # A tunnel/provider interface has an on-link default (`default dev
            # overlay-* scope link`), with no gateway to copy.  Recreate that
            # exact on-link form in the policy table.
            $ipbin route replace "$destination" dev "$ifname" scope link table "$table_id" 2>/dev/null || true
          fi
        fi
      done
    '';

    requesterAccessControl = lib.concatMap (
      policy:
      map (cidr: "${cidr} ${policy.action}") (lib.filter builtins.isString (policy.sourcePrefixes or [ ]))
    ) requesterPolicies;

    routeDerivedUpstreamSource = forwarders != [ ] && outgoingInterfaces == [ ];

    accessControl = lib.unique (
      (map (cidr: "${cidr} allow") allowFrom)
      ++ (map (address: "${address} allow") listenAddresses)
      ++ requesterAccessControl
    );
    namespaceFallbackZoneSettings = map (
      decision: "${decision.namespace} static"
    ) namespaceFallbackDecisions;
    protectedReservationLocalZoneSettings =
      let

        namespaceIsForwarded =
          publication:
          builtins.any (
            zone:
            builtins.isAttrs zone
            && (zone.name or "") == publication.namespace
            && (zone.type or "static") == "transparent"
          ) localZones
          || builtins.any (
            zone: builtins.isAttrs zone && (zone.name or "") == publication.namespace
          ) localForwardZones;

        forwardZones = map (publication: "${publication.namespace} static") (
          builtins.filter (p: !(namespaceIsForwarded p)) protectedReservationPublications
        );

        reverseZones = lib.filter (z: z != null) (
          map (
            publication:
            let
              rn = publication.reverseNamespace or null;
            in
            if builtins.isString rn && rn != "" then "${rn} static" else null
          ) protectedReservationPublications
        );
        allZones = forwardZones ++ reverseZones;
      in
      allZones;
    localOnlyRootZoneSettings = lib.optional (recursionMode == "local-only") ". refuse";
    localZoneSettings = lib.unique (
      (map (zone: "${zone.name} ${zone.type or "static"}") localZones)
      ++ namespaceFallbackZoneSettings
      ++ protectedReservationLocalZoneSettings
      ++ localOnlyRootZoneSettings
    );
    localForwardZoneSettings = map (zone: {
      name = zone.name;
      "forward-addr" = zone.forwardTo;
      "forward-first" = zone.forwardFirst;
    }) localForwardZones;
    localDataSettings = lib.concatMap (
      record:
      let
        name = record.name;
        a = if builtins.isList (record.a or null) then lib.filter builtins.isString record.a else [ ];
        aaaa =
          if builtins.isList (record.aaaa or null) then lib.filter builtins.isString record.aaaa else [ ];
      in
      (map (addr: "\"${name} IN A ${addr}\"") a) ++ (map (addr: "\"${name} IN AAAA ${addr}\"") aaaa)
    ) localRecords;

    localDataPtrSettings = lib.concatMap (
      record:
      let
        name = record.name;
        a = if builtins.isList (record.a or null) then lib.filter builtins.isString record.a else [ ];
        aaaa =
          if builtins.isList (record.aaaa or null) then lib.filter builtins.isString record.aaaa else [ ];
      in
      (map (addr: "\"${addr} ${name}\"") a) ++ (map (addr: "\"${addr} ${name}\"") aaaa)
    ) localRecords;
    protectedReservationIncludes = map (
      publication: publication.configFile
    ) protectedReservationPublications;
    protectedReservationGeneratorUnits = map (
      publication: publication.generatorUnit
    ) protectedReservationPublications;
    nft = import ./dns-services/nft-rules.nix { inherit lib pkgs facts; };

    registeredUpstreamMaterializer = pkgs.writeShellApplication {
      name = "dns-registered-upstream-materializer";
      runtimeInputs = [
        pkgs.nftables
        pkgs.coreutils
      ];
      text = ''
        set -euo pipefail
        out=/run/unbound/registered-upstream.conf
        tmp="$(mktemp)"
        v4file="$(mktemp)"
        v6file="$(mktemp)"
        trap 'rm -f "$tmp" "$v4file" "$v6file"' EXIT
        printf 'forward-zone:\n  name: "."\n' > "$tmp"
        for sourceFile in "$@"; do
          while IFS= read -r addr; do
            addr="''${addr%%#*}"
            addr="''${addr//[[:space:]]/}"
            [ -n "$addr" ] || continue
            case "$addr" in
              *:*) printf '%s\n' "$addr" >> "$v6file" ;;
              *)   printf '%s\n' "$addr" >> "$v4file" ;;
            esac
            printf '  forward-addr: %s\n' "$addr" >> "$tmp"
          done < "$sourceFile"
        done
        install -m 0644 "$tmp" "$out"
        if [ -s "$v4file" ]; then
          ${pkgs.nftables}/bin/nft flush set inet router s88_dns_upstream4
          ${pkgs.nftables}/bin/nft add element inet router s88_dns_upstream4 "{ $(paste -sd, "$v4file") }"
        fi
        if [ -s "$v6file" ]; then
          ${pkgs.nftables}/bin/nft flush set inet router s88_dns_upstream6
          ${pkgs.nftables}/bin/nft add element inet router s88_dns_upstream6 "{ $(paste -sd, "$v6file") }"
        fi
      '';
    };

    registeredUpstreamSourceFiles = lib.concatStringsSep " " (
      map (entry: lib.escapeShellArg entry.sourceFile) registeredUpstreams
    );

    formatReproducibilityWarning =
      warning:
      let
        code = warning.code or "UNKNOWN";
        sourceLayer = warning.sourceLayer or "intent";
        enterprise = warning.enterprise or null;
        site = warning.site or null;
        requester = warning.requester or null;
        resolverService = warning.resolverService or null;
        relationId = warning.relationId or null;
        cpmMessage = warning.message or "";
        sitePath =
          if enterprise != null && site != null then
            "site \"${enterprise}/${site}\""
          else if site != null then
            "site \"${site}\""
          else
            null;
        relationPath =
          if requester != null && resolverService != null then
            "${requester} → ${resolverService}"
            + (if relationId != null then " (relation \"${relationId}\")" else "")
          else
            null;
        detailParts =
          lib.optional (sitePath != null) sitePath ++ lib.optional (relationPath != null) relationPath;
        detail = if detailParts != [ ] then " — ${lib.concatStringsSep "; " detailParts}" else "";
        body = if cpmMessage != "" then ": ${cpmMessage}" else "";
      in
      "network-renderer-nixos DNS reproducibility warning ${code} [${sourceLayer}]${body}${detail}; address material is intentionally omitted";
  in
  builtins.seq _providerDnsValid {
    warnings = map formatReproducibilityWarning reproducibilityWarnings;

    services.unbound = {
      enable = true;
      enableRootTrustAnchor = recursionMode == "iterative" && !controlledAuthority;
      settings = {
        server = {
          interface = listenAddresses;
          "access-control" = accessControl;
          "do-ip4" = true;
          "do-ip6" = true;

          "infra-host-ttl" = if infraHostTtl != null then infraHostTtl else 900;

          "msg-cache-size" = "128m";
          "rrset-cache-size" = "256m";
        }
        // lib.optionalAttrs (infraLameTtl != null) {
          "infra-lame-ttl" = infraLameTtl;
        }
        // lib.optionalAttrs controlledAuthority {
          "root-hints" = "${rootHintsFile}";
          "domain-insecure" = [ "." ];
        }
        // lib.optionalAttrs hasMixedForwarders {
          "prefer-ip4" = true;
        }
        // lib.optionalAttrs (localZoneSettings != [ ]) {
          "local-zone" = localZoneSettings;
        }
        // lib.optionalAttrs (localDataSettings != [ ]) {
          "local-data" = localDataSettings;
        }
        // lib.optionalAttrs (localDataPtrSettings != [ ]) {
          "local-data-ptr" = localDataPtrSettings;
        }
        // lib.optionalAttrs (outgoingInterfaces != [ ] || routeDerivedUpstreamSource) {
          include = [ "/run/unbound/outgoing-interfaces.conf" ];
        };
        forward-zone =
          lib.optional (forwarders != [ ]) {
            name = ".";
            "forward-addr" = forwarders;
          }
          ++ localForwardZoneSettings;
        remote-control = {
          "control-enable" = true;
          "control-interface" = [
            "127.0.0.1"
            "::1"
          ];
        };
      }
      // lib.optionalAttrs (registeredUpstreams != [ ]) {
        include = [ "/run/unbound/registered-upstream.conf" ];
      }
      // lib.optionalAttrs (dnsFile != null) {
        include = [ "/run/unbound/provider-forwarders.conf" ];
      }

      // lib.optionalAttrs (protectedReservationIncludes != [ ]) {
        "include-toplevel" = protectedReservationIncludes;
      };
    };

    systemd.services.unbound = {

      wants = [
        "network-online.target"
        "nft-dns-dynamic.service"
      ]
      ++ protectedReservationGeneratorUnits
      ++ (lib.optional (dnsFile != null) "dns-provider-forwarders.service")
      ++ (lib.optional (dnsEgressPolicy != null) "dns-egress-routing.service")
      ++ (lib.optional (outgoingInterfaces != [ ]) "dns-outgoing-interfaces.service");
      after = [
        "network-online.target"
        "nft-dns-dynamic.service"
      ]
      ++ protectedReservationGeneratorUnits
      ++ (lib.optional (dnsFile != null) "dns-provider-forwarders.service")
      ++ (lib.optional (dnsEgressPolicy != null) "dns-egress-routing.service")
      ++ (lib.optional (outgoingInterfaces != [ ]) "dns-outgoing-interfaces.service");
      requires = protectedReservationGeneratorUnits;
      serviceConfig.RuntimeDirectoryPreserve = true;
      preStart = lib.mkForce ''
        set -euo pipefail
        ${lib.optionalString routeDerivedUpstreamSource ''
          ${pkgs.writeShellScript "dns-outgoing-source-from-route" ''
            set -eu
            out=/run/unbound/outgoing-interfaces.conf
            mkdir -p "$(dirname "$out")"
            attempt=0












            while [ "$attempt" -lt 20 ]; do
              : > "$out"
              for forwarder in ${lib.concatStringsSep " " (map lib.escapeShellArg forwarders)}; do



                ${pkgs.iproute2}/bin/ip -o route get "$forwarder" 2>/dev/null \
                  | ${pkgs.gnused}/bin/sed -n 's/.* src \([0-9a-fA-F:.]*\).*/outgoing-interface: \1/p' >> "$out" || true
              done
              [ -s "$out" ] && break
              attempt=$((attempt + 1))
              sleep 1
            done
            ${pkgs.coreutils}/bin/cat "$out" >&2 || true
            if [ ! -s "$out" ]; then
              ${pkgs.coreutils}/bin/echo "dns-outgoing-source-from-route: no source; routes follow" >&2
              for forwarder in ${lib.concatStringsSep " " (map lib.escapeShellArg forwarders)}; do
                ${pkgs.iproute2}/bin/ip route get "$forwarder" >&2 2>&1 || true
              done
            fi
          ''}
        ''}



        ${pkgs.coreutils}/bin/timeout 3 ${pkgs.unbound}/bin/unbound-anchor -a /var/lib/unbound/root.key -f /run/wan-dns.conf || echo "Root anchor updated!"
        ${pkgs.unbound}/bin/unbound-control-setup -d /var/lib/unbound
        for _ in $(seq 1 15); do
          missing=0
          ${lib.optionalString (dnsFile != null) ''
            [ -f /run/unbound/provider-forwarders.conf ] || missing=1
          ''}
          [ "$missing" = 0 ] && exit 0
          sleep 1
        done
        ${lib.optionalString (outgoingInterfaces != [ ]) ''


          if [ -f /run/unbound/outgoing-interfaces.conf ]; then
            echo "[unbound] provider forwarders missing; starting with the route-derived include only" >&2
            exit 0
          fi
        ''}
        echo "[unbound] timeout waiting for the DNS include files" >&2
        exit 1
      '';
    };

    systemd.services.dns-registered-upstream = lib.optionalAttrs (registeredUpstreams != [ ]) {
      description = "Materialize registered DNS upstreams into unbound and nftables";
      wantedBy = [ "multi-user.target" ];
      wants = [
        "network-online.target"
        "nft-dns-dynamic.service"
      ];
      after = [
        "network-online.target"
        "nft-dns-dynamic.service"
      ];
      before = [ "unbound.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${registeredUpstreamMaterializer}/bin/dns-registered-upstream-materializer ${registeredUpstreamSourceFiles}";
      };
    };

    systemd.services.dns-outgoing-interfaces = lib.optionalAttrs (outgoingInterfaces != [ ]) {
      description = "Resolve the DNS outgoing adapters to their addresses";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      before = [ "unbound.service" ];
      path = [
        pkgs.iproute2
        pkgs.coreutils
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${dnsOutgoingInterfaceMaterializer}/bin/dns-outgoing-interface-materializer /run/unbound/outgoing-interfaces.conf ${lib.concatStringsSep " " (map lib.escapeShellArg outgoingInterfaces)}";
      };
    };

    systemd.services.dns-provider-forwarders = lib.optionalAttrs (dnsFile != null) {
      description = "Materialize provider DNS forwarders into unbound and the modeled egress sets";
      wantedBy = [ "multi-user.target" ];
      wants = [ "nftables.service" ];
      after = [ "nftables.service" ];
      before = [ "unbound.service" ];
      path = [
        pkgs.coreutils
        pkgs.gnused
        pkgs.gnugrep
        pkgs.nftables
        pkgs.systemd
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${dnsFileForwarderMaterializer}/bin/dns-file-forwarder-materializer ${lib.escapeShellArg dnsFile} /run/unbound/provider-forwarders.conf ${
          if providerDns.dynamic then "90" else "0"
        }";
        ExecStartPost = "${dnsProviderForwardersReload}/bin/dns-provider-forwarders-reload";
      };
    };

    systemd.services.dns-egress-routing = lib.optionalAttrs (dnsEgressPolicy != null) {
      description = "Materialize DNS runtime-origin egress policy routing";
      wantedBy = [ "multi-user.target" ];

      after = [ "network-online.target" ]
        ++ lib.optional (dnsEgressPolicy.runtimeIfName or null != null)
          "s88-provider-interface-${dnsEgressPolicy.runtimeIfName}.service";
      wants = [ "network-online.target" ];
      path = [
        pkgs.iproute2
        pkgs.coreutils
        pkgs.gnused
        pkgs.gawk
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart =
          "${dnsEgressRoutingMaterializer}/bin/dns-egress-routing-materializer ${toString dnsEgressPolicy.tableId} ${toString dnsEgressPolicy.firewallMark} ${toString dnsEgressPolicy.rulePriority} ${dnsEgressPolicy.runtimeIfName}"
          + lib.concatMapStrings (
            route:
            " '${route.family} ${route.destination}${
               lib.optionalString (route.via or null != null) " ${route.via}"
             }'"
          ) (dnsEgressPolicy.defaultRoutes or [ ]);
      };
    };

    systemd.network.networks =
      resolverUpstreamHostRoutes
      // lib.optionalAttrs (dnsEgressPolicy != null) {
        "10-${dnsEgressPolicy.runtimeIfName}" = {
          matchConfig.Name = dnsEgressPolicy.runtimeIfName;
          routingPolicyRules = [
            {
              Family = "ipv4";
              FirewallMark = dnsEgressPolicy.firewallMark;
              Priority = dnsEgressPolicy.rulePriority;
              Table = dnsEgressPolicy.tableId;
            }
            {
              Family = "ipv6";
              FirewallMark = dnsEgressPolicy.firewallMark;
              Priority = dnsEgressPolicy.rulePriority;
              Table = dnsEgressPolicy.tableId;
            }
            {
              Family = "ipv4";
              User = "unbound";
              IPProtocol = "udp";
              DestinationPort = 53;
              Priority = dnsEgressPolicy.rulePriority;
              Table = dnsEgressPolicy.tableId;
            }
            {
              Family = "ipv4";
              User = "unbound";
              IPProtocol = "tcp";
              DestinationPort = 53;
              Priority = dnsEgressPolicy.rulePriority;
              Table = dnsEgressPolicy.tableId;
            }
            {
              Family = "ipv6";
              User = "unbound";
              IPProtocol = "udp";
              DestinationPort = 53;
              Priority = dnsEgressPolicy.rulePriority;
              Table = dnsEgressPolicy.tableId;
            }
            {
              Family = "ipv6";
              User = "unbound";
              IPProtocol = "tcp";
              DestinationPort = 53;
              Priority = dnsEgressPolicy.rulePriority;
              Table = dnsEgressPolicy.tableId;
            }
          ];
        };
      };

    systemd.services.dns-upstream-health = {
      description = "Restart unbound when the DNS chain recovers";
      wantedBy = [ "multi-user.target" ];
      after = [ "unbound.service" ];
      path = with pkgs; [
        coreutils
        dnsutils
        gnugrep
        systemd
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = pkgs.writeShellScript "dns-upstream-health" ''
          set -euo pipefail
          flag=/run/unbound-upstream-down
          dig=${pkgs.dnsutils}/bin/dig

          up=1



          if ! "$dig" +short +time=2 +tries=1 localhost A @127.0.0.1 | ${pkgs.gnugrep}/bin/grep -q .; then
            up=0
          fi





          if [ "${if forwarders != [ ] then "1" else "0"}" = "1" ]; then
            probe="health-$(cat /proc/sys/kernel/random/uuid).invalid"
            if "$dig" +time=3 +tries=1 "$probe" @127.0.0.1 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q SERVFAIL; then
              up=0
            fi
          fi

          if [ "$up" = 0 ]; then
            : > "$flag"
            exit 0
          fi

          if [ -f "$flag" ]; then
            rm -f "$flag"
            systemctl restart unbound
            echo "[dns-upstream-health] DNS chain recovered; restarted unbound to drop stale failure cache" >&2
          fi
        '';
      };
    };

    systemd.timers.dns-upstream-health = {
      description = "Periodic DNS chain health check";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "45s";
        OnUnitActiveSec = "30s";
        AccuracySec = "5s";
        Unit = "dns-upstream-health.service";
      };
    };

    systemd.services.nft-dns-dynamic = {
      description = "Apply dynamic DNS firewall state (egress mark table)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "nftables.service" ];
      after = [ "nftables.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -euo pipefail

        ${nft.dynamicScript}
      '';
    };

    nftablesRuleset = nft.ruleset;
  }
