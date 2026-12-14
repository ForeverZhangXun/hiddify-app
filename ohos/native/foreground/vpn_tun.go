package main

import (
	"encoding/json"
	"errors"
	"net/netip"
	"strconv"
	"sync"
	"time"

	"github.com/sagernet/sing-box/experimental/libbox"
	"go4.org/netipx"
)

type prefix struct {
	Address string `json:"address"`
	Length  int32  `json:"length"`
}
type tunConfig struct {
	ID        int      `json:"id"`
	Addresses []prefix `json:"addresses"`
	Routes    []prefix `json:"routes"`
	DNS       []string `json:"dns"`
	MTU       int32    `json:"mtu"`
	Include   []string `json:"include"`
	Exclude   []string `json:"exclude"`
}
type tunExchange struct {
	id       int
	json     string
	answer   chan int
	answered bool
}

type tunQueue struct {
	lock     sync.Mutex
	tun      *tunExchange
	sequence int
	done     chan struct{}
	timeout  time.Duration
}

func (p *tunQueue) take() string {
	p.lock.Lock()
	defer p.lock.Unlock()
	if p.tun == nil {
		return ""
	}
	value := p.tun.json
	p.tun.json = ""
	return value
}

func (p *tunQueue) send(id, fd int) bool {
	p.lock.Lock()
	defer p.lock.Unlock()
	if p.tun == nil || p.tun.id != id || p.tun.answered {
		return false
	}
	select {
	case <-p.done:
		return false
	default:
	}
	select {
	case p.tun.answer <- fd:
		p.tun.answered = true
		return true
	default:
		return false
	}
}

func prefixes(iter libbox.RoutePrefixIterator) []prefix {
	values := []prefix{}
	for iter != nil && iter.HasNext() {
		v := iter.Next()
		values = append(values, prefix{v.Address(), v.Prefix()})
	}
	return values
}
func stringsFrom(iter libbox.StringIterator) []string {
	values := []string{}
	for iter != nil && iter.HasNext() {
		values = append(values, iter.Next())
	}
	return values
}

// routeWithoutLoopback preserves configured routes except IPv4 loopback. In particular, the foreground and VPN cores' mTLS
// control sockets must stay on loopback, not enter the system's default TUN route.
func routeWithoutLoopback(routes []prefix) ([]prefix, error) {
	var set netipx.IPSetBuilder
	for _, r := range routes {
		route, err := netip.ParsePrefix(r.Address + "/" + strconv.Itoa(int(r.Length)))
		if err != nil {
			return nil, errors.New("invalid VPN route")
		}
		set.AddPrefix(route.Masked())
	}
	set.RemovePrefix(netip.MustParsePrefix("127.0.0.0/8"))

	result, err := set.IPSet()
	if err != nil {
		return nil, err
	}
	out := make([]prefix, 0, len(routes))
	for _, r := range result.Prefixes() {
		out = append(out, prefix{r.Addr().String(), int32(r.Bits())})
	}
	return out, nil
}

func (p *tunQueue) openTun(o libbox.TunOptions) (int32, error) {
	if !o.GetAutoRoute() {
		return -1, errors.New("HarmonyOS VPN requires automatic routing")
	}
	addr4, addr6 := prefixes(o.GetInet4Address()), prefixes(o.GetInet6Address())
	route4, route6 := prefixes(o.GetInet4RouteRange()), prefixes(o.GetInet6RouteRange())
	if len(addr4) == 0 || len(addr6) == 0 || len(route4) == 0 || len(route6) == 0 {
		return -1, errors.New("HarmonyOS VPN requires both IPv4 and IPv6 routes")
	}
	inc, exc := stringsFrom(o.GetIncludePackage()), stringsFrom(o.GetExcludePackage())
	if len(inc) > 0 && len(exc) > 0 {
		return -1, errors.New("cannot use both app allow and deny lists")
	}
	if o.IsHTTPProxyEnabled() {
		return -1, errors.New("system HTTP proxy is not supported by this VPN")
	}
	mtu := o.GetMTU()
	if mtu < 1280 || mtu > 1500 {
		return -1, errors.New("HarmonyOS VPN MTU must be between 1280 and 1500")
	}
	dns, err := o.GetDNSServerAddress()
	if err != nil {
		return -1, err
	}
	routes, err := routeWithoutLoopback(append(route4, route6...))
	if err != nil {
		return -1, err
	}
	var routed4, routed6 bool
	for _, route := range routes {
		addr, _ := netip.ParseAddr(route.Address)
		if addr.Is4() {
			routed4 = true
		} else if addr.Is6() {
			routed6 = true
		}
	}
	if !routed4 || !routed6 {
		return -1, errors.New("HarmonyOS VPN requires non-loopback routes for both address families")
	}
	return p.exchange(tunConfig{Addresses: append(addr4, addr6...), Routes: routes, DNS: stringsFrom(dns), MTU: mtu, Include: inc, Exclude: exc})
}
func (p *tunQueue) exchange(config tunConfig) (int32, error) {
	select {
	case <-p.done:
		return -1, errors.New("HarmonyOS VPN stopped")
	default:
	}
	p.lock.Lock()
	if p.tun != nil {
		p.lock.Unlock()
		return -1, errors.New("another TUN request is in progress")
	}
	p.sequence++
	config.ID = p.sequence
	data, err := json.Marshal(config)
	if err != nil {
		p.lock.Unlock()
		return -1, err
	}
	req := &tunExchange{id: p.sequence, json: string(data), answer: make(chan int, 1)}
	p.tun = req
	p.lock.Unlock()
	defer func() {
		p.lock.Lock()
		if p.tun == req {
			p.tun = nil
		}
		p.lock.Unlock()
	}()
	timer := time.NewTimer(p.timeout)
	defer timer.Stop()
	select {
	case fd := <-req.answer:
		if fd < 0 {
			return -1, errors.New("HarmonyOS rejected the TUN configuration")
		}
		// The extension owns this descriptor; libbox duplicates it.
		return int32(fd), nil
	case <-p.done:
		return -1, errors.New("HarmonyOS VPN stopped")
	case <-timer.C:
		p.lock.Lock()
		if p.tun == req {
			p.tun = nil
		}
		p.lock.Unlock()
		// Accept an answer that won just before expiration; reject every late reply.
		select {
		case fd := <-req.answer:
			if fd >= 0 {
				return int32(fd), nil
			}
			return -1, errors.New("HarmonyOS rejected the TUN configuration")
		default:
			return -1, errors.New("timed out waiting for the HarmonyOS TUN descriptor")
		}
	}
}
