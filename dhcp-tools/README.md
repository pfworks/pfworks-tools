Usage: ./bridge-dhcp-test.sh [-t|--tui] <MAC_ADDRESS> <BRIDGE_NAME>
       ./bridge-dhcp-test.sh -p|--probe [-g <GATEWAY_IP>] [-w <SECONDS>] <BRIDGE_NAME>
  -t, --tui      Run in TUI mode with split-screen display
  -p, --probe    VLAN reachability probe (no MAC or DHCP reservation needed)
  -g, --gateway  Gateway IP to ARP-probe in --probe mode
  -w, --wait     Seconds to listen in --probe mode (default 15)

Both modes must run as root on the host that owns the bridge. Each run creates a
temporary network namespace and veth pair on the bridge and removes them on exit.

DHCP test (default and --tui)
  Gives the namespace end the MAC you pass and runs dhclient for up to 30s. Passes
  when it gets a lease, then tests the gateway, internet and DNS. The MAC must have
  a DHCP reservation, and no running machine may use it (that would put a
  duplicate MAC on the network).

  Example: ./bridge-dhcp-test.sh 00:18:3e:42:0c:1e br314

VLAN probe (--probe)
  Checks that the bridge is receiving traffic from its VLAN, before any DHCP
  reservation exists. It uses a random locally administered MAC (02:...), so it
  can't collide with a real NIC, and:
    1. listens for frames that aren't its own (default 15s)
    2. ARP-probes the gateway with sender IP 0.0.0.0, if -g is given
    3. sends one DHCPDISCOVER and reports any reply (none is expected without
       a reservation, so it isn't required)
  Pass rule:
    with -g:    the gateway must answer ARP. Traffic alone isn't enough: a trunk can
                carry the VLAN tag for a different network (e.g. the same VLAN number
                at another site, with another subnet), or only keepalive frames.
    without -g: ARP or IPv4 frames must arrive (other frame types don't count).
  Exits 0 on pass, 1 on fail. Always give -g when you know the expected gateway.
  Nothing received usually means the switch port isn't trunking that VLAN.
  Needs tcpdump, arping (iputils) and dhclient.

  Example: ./bridge-dhcp-test.sh -p -g 172.19.34.1 br334
