# dhcp-resolv — Development History

## Overview

A standalone, statically-compiled Go program for Linux that:
1. Detects if a network interface is statically configured (not DHCP)
2. Performs a DHCP Discover→Offer transaction to retrieve DNS nameservers (without accepting a lease)
3. Regenerates `/etc/resolv.conf` with the DHCP-provided nameservers, preserving existing `domain` and `search` fields

## Key Design Decisions

- **Go** was chosen over Python to produce a single static binary with zero runtime dependencies
- **No external Go modules** — only stdlib is used; DHCP packet construction/parsing is done by hand (fixed 236-byte BOOTP header + TLV options over UDP 67/68)
- Only performs Discover→Offer (not full DORA handshake), so the static IP is never disrupted
- Uses `SO_REUSEADDR` and `SO_BINDTODEVICE` on the UDP socket so it can coexist with an existing dhclient bound to port 68
- Reads `/proc/net/route` directly instead of shelling out to `ip route`
- DHCP detection checks: `/etc/network/interfaces`, dhclient lease files, systemd-networkd leases
- Broadcast flag (`0x8000`) is set so the DHCP server sends the Offer as broadcast

## Build

```bash
# Static binary, no dependencies
CGO_ENABLED=0 go build -o dhcp-resolv .
```

## Usage

```bash
# Run against specific interfaces (defaults to eth0 if none given)
sudo ./dhcp-resolv enp1s0
sudo ./dhcp-resolv enp1s0 eth1

# Test mode — prints all DHCP offer info + resolv.conf content to stdout, changes nothing
sudo ./dhcp-resolv --test enp1s0
sudo ./dhcp-resolv -t enp1s0
```

## CLI Arguments

- `-t` / `--test` — Test mode: prints full DHCP offer details to stderr and the would-be resolv.conf content to stdout; does not write `/etc/resolv.conf`
- Any other arguments are treated as interface names
- If no interfaces specified, defaults to `eth0`

## Test Mode Output

In test mode, all DHCP offer fields are printed to stderr:
- Offered IP, DHCP Server, Subnet Mask, Router(s), Broadcast
- DNS Server(s), Domain Name, Hostname
- NTP Server(s)
- Lease Time, Renewal Time, Rebinding Time

The resolv.conf content goes to stdout for clean piping.

## DHCP Options Requested

The Discover packet requests: Subnet Mask (1), Router (3), DNS (6), Hostname (12), Domain Name (15), Broadcast (28), NTP (42), Lease Time (51), Server ID (54).

## Iteration History

1. **Initial version** — Python with scapy dependency
2. **Rewrite to Go** — Standalone static binary, hand-rolled DHCP packet handling
3. **Static build** — `CGO_ENABLED=0 go build`
4. **SO_REUSEADDR fix** — Port 68 was already in use by dhclient; added `SO_REUSEADDR` + `SO_BINDTODEVICE`
5. **Interface selection** — Added CLI args for specifying interfaces, default to `eth0`
6. **Test mode** — `--test`/`-t` flag prints resolv.conf to stdout without writing; also dumps all DHCP offer fields to stderr

## Files

- `main.go` — All source code
- `go.mod` — Go module definition (no external dependencies)
- `dhcp-resolv` — Compiled static binary
