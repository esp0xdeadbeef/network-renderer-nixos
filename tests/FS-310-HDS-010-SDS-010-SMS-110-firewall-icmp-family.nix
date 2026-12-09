let
  repoRoot = toString ./..;
  flake = builtins.getFlake repoRoot;
  lib = flake.inputs.nixpkgs.lib;
  render = import (repoRoot + "/s88/ControlModule/firewall/emission/render-ruleset.nix") {
    inherit lib;
  };

  ruleLines =
    comment: text:
    lib.filter (line: lib.hasInfix "comment \"${comment}\"" line) (lib.splitString "\n" text);

  renderPair =
    comment: extra:
    render {
      forwardPairs = [
        ({
          iifname = "ens24";
          oifname = "ens37";
          action = "accept";
          inherit comment;
        }
        // extra)
      ];
    };

  icmpAny = [{ family = "any"; proto = "icmp"; }];
in
{
  # A pair may state both families for the same protocol match. Each source
  # prefix must then get the ICMP spelling for its own family -- not one
  # spelling chosen independently of the prefix.
  mixed = ruleLines "icmp-mixed" (renderPair "icmp-mixed" {
    matches = icmpAny;
    sourcePrefixes = [
      {
        family = 4;
        prefix = "10.20.70.0/24";
      }
      {
        family = 6;
        prefix = "fd42:dead:beef:70::/64";
      }
    ];
  });

  # A stated IPv6 scope is enough to choose the IPv6 spelling when the model's
  # match says only `family = "any"`.
  ipv6Only = ruleLines "icmp-ipv6-only" (renderPair "icmp-ipv6-only" {
    matches = icmpAny;
    sourcePrefixes = [
      {
        family = 6;
        prefix = "fd42:dead:beef:70::/64";
      }
    ];
  });

  # The IPv4 spelling, and its family-neutral default, remain unchanged.
  ipv4Only = ruleLines "icmp-ipv4-only" (renderPair "icmp-ipv4-only" {
    matches = icmpAny;
    sourcePrefixes = [
      {
        family = 4;
        prefix = "10.20.70.0/24";
      }
    ];
  });
}
