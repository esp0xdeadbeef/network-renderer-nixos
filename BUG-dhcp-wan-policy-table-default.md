# BUG: with a udhcpc WAN the policy lane gets a gateway-less default and the tenant's traffic is never emitted

Cobalt's tenant reaches every fabric hop and dies silently on the core's WAN: no ICMP error, and
`tcpdump` on that interface sees **zero packets**.

## Measured (cobalt HAT, renderer d6d465a8)

```
tenant-client # traceroute -n -w1 -q1 -m8 1.1.1.1
 1  10.2.30.1   0.067 ms
 2  10.1.0.1    0.076 ms
 3  10.1.0.25   0.095 ms
 4  10.1.0.41   0.100 ms
 5  10.1.0.16   0.106 ms      <- core answers TTL-exceeded, so it forwarded
 6  *  7  *  8  *

core # tcpdump -ni wan -c 6 icmp        (while the tenant pings)
0 packets captured

core # ping 1.1.1.1                     (from the core's own stack)
0% packet loss

core # ip route get 1.1.1.1 from 10.2.30.100 iif ens3
1.1.1.1 ... dev wan table 1002          <- no `via`
```

## Cause

`container-networks/dynamic-wan.nix` moves the DHCP-provided routes into the lane's policy table
with `RouteTable = tableId`, but only when the client is systemd-networkd:

```nix
noClientId = dhcpClient != "systemd";
...
if isWan && ipv4Dhcp && !noClientId then ... // lib.optionalAttrs (tableId != null) { RouteTable = tableId; }
```

Cobalt's WAN uses `udhcpc`, so `RouteTable` is never applied: the lease's real default (with the
ISP gateway) lands in **main**, and the policy table holds the renderer's own gateway-less
`default dev wan`. A gateway-less default on an Ethernet segment makes the kernel ARP for the
*destination* (1.1.1.1), which of course never answers, so the packet is dropped before it is
ever transmitted -- exactly the zero-packet tcpdump above. The core's own ping works because it
uses main, where the DHCP gateway is present.

## Fix options, in order of preference

1. udhcpc path: a lease hook that installs `ip route replace default via $router dev wan table
   <tableId>` when the lease arrives (the same shape as the delegated-prefix units), so the
   policy table gets a default with a usable gateway.
2. Or set `RouteTable` for udhcpc as well (the option exists in the renderer already; it is just
   gated behind the systemd branch) and let the client install the route itself.
3. Not acceptable: adding `onlink` to the gateway-less default. That makes the node ARP for a
   destination that is two routed hops away.

Nothing in the fabric is wrong: every hop routes, the core's forward chain accepts the tenant
subnet, and the masquerade covers it. The only missing piece is a default route with a next hop
in the table the tenant's packets select.
