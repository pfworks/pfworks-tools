package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"io/ioutil"
	"math/rand"
	"net"
	"os"
	"regexp"
	"strings"
	"syscall"
	"time"
)

const (
	bootRequest    = 1
	hTypeEthernet  = 1
	hLenEthernet   = 6
	dhcpMagic      = 0x63825363
	dhcpServerPort = 67
	dhcpClientPort = 68
	dhcpTimeout    = 10 * time.Second

	msgDiscover = 1
	msgOffer    = 2

	optSubnetMask    = 1
	optRouter        = 3
	optDNS           = 6
	optHostname      = 12
	optDomainName    = 15
	optBroadcast     = 28
	optNTP           = 42
	optLeaseTime     = 51
	optMsgType       = 53
	optServerID      = 54
	optParamRequest  = 55
	optRenewalTime   = 58
	optRebindingTime = 59
	optEnd           = 255
)

// dhcpInfo holds all parsed fields from a DHCP Offer.
type dhcpInfo struct {
	MsgType       byte
	OfferedIP     string
	ServerID      string
	SubnetMask    string
	Router        []string
	DNS           []string
	Hostname      string
	DomainName    string
	Broadcast     string
	NTP           []string
	LeaseTime     uint32
	RenewalTime   uint32
	RebindingTime uint32
}

type dhcpPacket struct {
	Op     byte
	HType  byte
	HLen   byte
	Hops   byte
	XID    uint32
	Secs   uint16
	Flags  uint16
	CIAddr [4]byte
	YIAddr [4]byte
	SIAddr [4]byte
	GIAddr [4]byte
	CHAddr [16]byte
	SName  [64]byte
	File   [128]byte
}

func main() {
	testMode := false
	var ifaces []string

	for _, arg := range os.Args[1:] {
		switch arg {
		case "--test", "-t":
			testMode = true
		case "--help", "-h":
			fmt.Fprintf(os.Stderr, "Usage: %s [-t|--test] [-h|--help] [INTERFACE...]\n\n", os.Args[0])
			fmt.Fprintf(os.Stderr, "Retrieve DNS nameservers via DHCP Discover on statically-configured\ninterfaces and update /etc/resolv.conf without accepting a lease.\n\n")
			fmt.Fprintf(os.Stderr, "Options:\n")
			fmt.Fprintf(os.Stderr, "  -t, --test    Print DHCP offer details and resolv.conf content without writing\n")
			fmt.Fprintf(os.Stderr, "  -h, --help    Show this help message\n\n")
			fmt.Fprintf(os.Stderr, "If no interfaces are specified, defaults to eth0.\n")
			os.Exit(0)
		default:
			ifaces = append(ifaces, arg)
		}
	}
	if len(ifaces) == 0 {
		ifaces = []string{"eth0"}
	}

	var allNameservers []string
	for _, iface := range ifaces {
		fmt.Fprintf(os.Stderr, "Interface: %s\n", iface)

		if isDHCP(iface) {
			fmt.Fprintf(os.Stderr, "%s appears DHCP-managed — skipping\n", iface)
			continue
		}
		fmt.Fprintf(os.Stderr, "%s is statically configured, performing DHCP discover...\n", iface)

		info, err := dhcpDiscover(iface)
		if err != nil {
			fmt.Fprintf(os.Stderr, "DHCP discover on %s: %v — skipping\n", iface, err)
			continue
		}

		if testMode {
			printDHCPInfo(iface, info)
		}

		fmt.Fprintf(os.Stderr, "Nameservers from %s: %v\n", iface, info.DNS)
		allNameservers = append(allNameservers, info.DNS...)
	}

	if len(allNameservers) == 0 {
		fatal("no nameservers retrieved from any interface")
	}

	preserved := parseResolvConf("/etc/resolv.conf")
	if len(preserved) > 0 {
		fmt.Fprintf(os.Stderr, "Preserving: %v\n", preserved)
	}

	content := buildResolvConf(preserved, allNameservers)

	if testMode {
		fmt.Fprintf(os.Stderr, "\n--- resolv.conf output ---\n")
		fmt.Print(content)
	} else {
		if err := writeResolvConf("/etc/resolv.conf", content); err != nil {
			fatal("writing resolv.conf: %v", err)
		}
	}
}

func printDHCPInfo(iface string, info *dhcpInfo) {
	fmt.Fprintf(os.Stderr, "\n--- DHCP Offer from %s ---\n", iface)
	fmt.Fprintf(os.Stderr, "  Offered IP:      %s\n", info.OfferedIP)
	if info.ServerID != "" {
		fmt.Fprintf(os.Stderr, "  DHCP Server:     %s\n", info.ServerID)
	}
	if info.SubnetMask != "" {
		fmt.Fprintf(os.Stderr, "  Subnet Mask:     %s\n", info.SubnetMask)
	}
	if len(info.Router) > 0 {
		fmt.Fprintf(os.Stderr, "  Router(s):       %s\n", strings.Join(info.Router, ", "))
	}
	if info.Broadcast != "" {
		fmt.Fprintf(os.Stderr, "  Broadcast:       %s\n", info.Broadcast)
	}
	if len(info.DNS) > 0 {
		fmt.Fprintf(os.Stderr, "  DNS Server(s):   %s\n", strings.Join(info.DNS, ", "))
	}
	if info.DomainName != "" {
		fmt.Fprintf(os.Stderr, "  Domain Name:     %s\n", info.DomainName)
	}
	if info.Hostname != "" {
		fmt.Fprintf(os.Stderr, "  Hostname:        %s\n", info.Hostname)
	}
	if len(info.NTP) > 0 {
		fmt.Fprintf(os.Stderr, "  NTP Server(s):   %s\n", strings.Join(info.NTP, ", "))
	}
	if info.LeaseTime > 0 {
		fmt.Fprintf(os.Stderr, "  Lease Time:      %s (%ds)\n", (time.Duration(info.LeaseTime) * time.Second), info.LeaseTime)
	}
	if info.RenewalTime > 0 {
		fmt.Fprintf(os.Stderr, "  Renewal Time:    %s (%ds)\n", (time.Duration(info.RenewalTime) * time.Second), info.RenewalTime)
	}
	if info.RebindingTime > 0 {
		fmt.Fprintf(os.Stderr, "  Rebinding Time:  %s (%ds)\n", (time.Duration(info.RebindingTime) * time.Second), info.RebindingTime)
	}
}

func fatal(format string, args ...interface{}) {
	fmt.Fprintf(os.Stderr, format+"\n", args...)
	os.Exit(1)
}

func isDHCP(iface string) bool {
	if data, err := ioutil.ReadFile("/etc/network/interfaces"); err == nil {
		re := regexp.MustCompile(`(?m)iface\s+` + regexp.QuoteMeta(iface) + `\s+inet\s+dhcp`)
		if re.Match(data) {
			return true
		}
	}
	if files, err := ioutil.ReadDir("/var/lib/dhcp"); err == nil {
		for _, f := range files {
			if strings.Contains(f.Name(), "dhclient") && strings.HasSuffix(f.Name(), ".leases") {
				if data, err := ioutil.ReadFile("/var/lib/dhcp/" + f.Name()); err == nil {
					if strings.Contains(string(data), iface) {
						return true
					}
				}
			}
		}
	}
	if files, err := ioutil.ReadDir("/run/systemd/netif/leases"); err == nil {
		if len(files) > 0 {
			return true
		}
	}
	return false
}

func getHWAddr(iface string) (net.HardwareAddr, error) {
	ifi, err := net.InterfaceByName(iface)
	if err != nil {
		return nil, err
	}
	return ifi.HardwareAddr, nil
}

func dhcpDiscover(iface string) (*dhcpInfo, error) {
	mac, err := getHWAddr(iface)
	if err != nil {
		return nil, fmt.Errorf("get MAC: %v", err)
	}

	rand.Seed(time.Now().UnixNano())
	xid := rand.Uint32()

	pkt := dhcpPacket{
		Op:    bootRequest,
		HType: hTypeEthernet,
		HLen:  hLenEthernet,
		XID:   xid,
		Flags: 0x8000,
	}
	copy(pkt.CHAddr[:], mac)

	var buf bytes.Buffer
	binary.Write(&buf, binary.BigEndian, &pkt)
	binary.Write(&buf, binary.BigEndian, uint32(dhcpMagic))
	buf.Write([]byte{optMsgType, 1, msgDiscover})
	// Request all the interesting options
	buf.Write([]byte{optParamRequest, 9,
		optSubnetMask, optRouter, optDNS, optHostname, optDomainName,
		optBroadcast, optNTP, optLeaseTime, optServerID,
	})
	buf.WriteByte(optEnd)

	for buf.Len() < 300 {
		buf.WriteByte(0)
	}

	laddr := &net.UDPAddr{IP: net.IPv4zero, Port: dhcpClientPort}
	raddr := &net.UDPAddr{IP: net.IPv4bcast, Port: dhcpServerPort}

	lc := net.ListenConfig{
		Control: func(network, address string, c syscall.RawConn) error {
			var opErr error
			c.Control(func(fd uintptr) {
				opErr = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_REUSEADDR, 1)
				if opErr == nil {
					opErr = syscall.SetsockoptString(int(fd), syscall.SOL_SOCKET, syscall.SO_BINDTODEVICE, iface)
				}
			})
			return opErr
		},
	}
	pc, err := lc.ListenPacket(context.Background(), "udp4", laddr.String())
	if err != nil {
		return nil, fmt.Errorf("listen: %v", err)
	}
	defer pc.Close()
	conn := pc.(*net.UDPConn)
	conn.SetDeadline(time.Now().Add(dhcpTimeout))

	_, err = conn.WriteTo(buf.Bytes(), raddr)
	if err != nil {
		return nil, fmt.Errorf("send discover: %v", err)
	}
	fmt.Fprintf(os.Stderr, "Sent DHCP Discover (xid=0x%08x), waiting up to %v...\n", xid, dhcpTimeout)

	resp := make([]byte, 1500)
	for {
		n, _, err := conn.ReadFromUDP(resp)
		if err != nil {
			return nil, fmt.Errorf("no DHCP Offer received: %v", err)
		}
		if n < 240 {
			continue
		}
		if binary.BigEndian.Uint32(resp[4:8]) != xid {
			continue
		}
		if binary.BigEndian.Uint32(resp[236:240]) != dhcpMagic {
			continue
		}

		info := parseOptions(resp[240:n])
		// Offered IP is in YIAddr (bytes 16-19)
		info.OfferedIP = fmt.Sprintf("%d.%d.%d.%d", resp[16], resp[17], resp[18], resp[19])

		if info.MsgType != msgOffer {
			continue
		}
		if len(info.DNS) == 0 {
			return nil, fmt.Errorf("DHCP Offer contained no nameservers")
		}
		return info, nil
	}
}

func parseIPList(val []byte) []string {
	var ips []string
	for j := 0; j+3 < len(val); j += 4 {
		ips = append(ips, fmt.Sprintf("%d.%d.%d.%d", val[j], val[j+1], val[j+2], val[j+3]))
	}
	return ips
}

func parseOptions(data []byte) *dhcpInfo {
	info := &dhcpInfo{}
	i := 0
	for i < len(data) {
		opt := data[i]
		if opt == optEnd {
			break
		}
		if opt == 0 {
			i++
			continue
		}
		if i+1 >= len(data) {
			break
		}
		length := int(data[i+1])
		if i+2+length > len(data) {
			break
		}
		val := data[i+2 : i+2+length]

		switch opt {
		case optMsgType:
			if length >= 1 {
				info.MsgType = val[0]
			}
		case optSubnetMask:
			if length >= 4 {
				info.SubnetMask = fmt.Sprintf("%d.%d.%d.%d", val[0], val[1], val[2], val[3])
			}
		case optRouter:
			info.Router = parseIPList(val)
		case optDNS:
			info.DNS = parseIPList(val)
		case optHostname:
			info.Hostname = string(val)
		case optDomainName:
			info.DomainName = string(val)
		case optBroadcast:
			if length >= 4 {
				info.Broadcast = fmt.Sprintf("%d.%d.%d.%d", val[0], val[1], val[2], val[3])
			}
		case optNTP:
			info.NTP = parseIPList(val)
		case optLeaseTime:
			if length >= 4 {
				info.LeaseTime = binary.BigEndian.Uint32(val)
			}
		case optServerID:
			if length >= 4 {
				info.ServerID = fmt.Sprintf("%d.%d.%d.%d", val[0], val[1], val[2], val[3])
			}
		case optRenewalTime:
			if length >= 4 {
				info.RenewalTime = binary.BigEndian.Uint32(val)
			}
		case optRebindingTime:
			if length >= 4 {
				info.RebindingTime = binary.BigEndian.Uint32(val)
			}
		}
		i += 2 + length
	}
	return info
}

func parseResolvConf(path string) []string {
	data, err := ioutil.ReadFile(path)
	if err != nil {
		return nil
	}
	var preserved []string
	for _, line := range strings.Split(string(data), "\n") {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "domain ") || strings.HasPrefix(trimmed, "search ") {
			preserved = append(preserved, trimmed)
		}
	}
	return preserved
}

func buildResolvConf(preserved []string, nameservers []string) string {
	var lines []string
	lines = append(lines, "# Generated by dhcp-resolv")
	lines = append(lines, preserved...)
	for _, ns := range nameservers {
		lines = append(lines, "nameserver "+ns)
	}
	return strings.Join(lines, "\n") + "\n"
}

func writeResolvConf(path string, content string) error {
	if err := ioutil.WriteFile(path, []byte(content), 0644); err != nil {
		return err
	}
	fmt.Fprintf(os.Stderr, "Wrote %s\n", path)
	return nil
}
