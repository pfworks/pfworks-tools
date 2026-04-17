# dhcp-resolv

A standalone Go tool that retrieves DNS nameservers via DHCP Discover on statically-configured Linux interfaces and updates `/etc/resolv.conf` — without accepting a lease or disrupting the existing static IP.

## Build

```bash
CGO_ENABLED=0 go build -o dhcp-resolv .
```

Produces a single static binary with no external dependencies.

## Usage

```bash
# Default (eth0)
sudo ./dhcp-resolv

# Specific interface(s)
sudo ./dhcp-resolv enp1s0
sudo ./dhcp-resolv enp1s0 eth1

# Test mode — prints DHCP offer details and resolv.conf content without writing anything
sudo ./dhcp-resolv -t enp1s0
sudo ./dhcp-resolv --test enp1s0
```

## Options

| Flag | Description |
|------|-------------|
| `-t`, `--test` | Test mode: prints full DHCP offer info to stderr and resolv.conf content to stdout; does not modify `/etc/resolv.conf` |

All other arguments are treated as interface names. Defaults to `eth0` if none specified.

## How It Works

1. Checks if the interface is DHCP-managed (via `/etc/network/interfaces`, dhclient leases, systemd-networkd leases) — skips if so
2. Sends a DHCP Discover (broadcast) on the interface and waits for an Offer (10s timeout)
3. Parses DNS nameservers from the Offer (does **not** complete the DORA handshake)
4. Rewrites `/etc/resolv.conf` with the DHCP-provided nameservers, preserving existing `domain` and `search` lines

## Test Mode Output

Prints all DHCP offer fields to stderr: Offered IP, DHCP Server, Subnet Mask, Router(s), Broadcast, DNS, Domain, Hostname, NTP, Lease/Renewal/Rebinding times. The generated resolv.conf content goes to stdout.

## Requirements

- Linux (uses `SO_BINDTODEVICE`)
- Root privileges
- Go 1.13+ to build
