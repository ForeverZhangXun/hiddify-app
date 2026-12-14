package main

import (
	"syscall"
	"testing"

	"github.com/sagernet/sing-box/experimental/libbox"
)

type networkListener struct {
	t       *testing.T
	monitor *networkMonitor
	updates []int32
}

func (l *networkListener) UpdateNetworkPath(string) {}

func (l *networkListener) UpdateDefaultInterface(name string, id int32, metered, constrained bool) {
	l.t.Helper()
	l.updates = append(l.updates, id)
	for range 2 {
		interfaces, err := l.monitor.GetInterfaces()
		if err != nil {
			l.t.Fatal(err)
		}
		if id == -1 {
			if interfaces.HasNext() {
				l.t.Fatal("stale interface after network loss")
			}
			continue
		}
		if !interfaces.HasNext() {
			l.t.Fatal("default interface published before network list")
		}
		n := interfaces.Next()
		if n.Name != name || n.Index != id || n.Metered != metered || n.Flags&syscall.IFF_UP == 0 || interfaces.HasNext() {
			l.t.Fatalf("inconsistent default: %+v", n)
		}
		if n.Addresses.Len() != 1 || n.Addresses.Next() != "192.0.2.3/24" {
			l.t.Fatal("incorrect prefix or reused address cursor")
		}
	}
}

func TestHarmonyPhysicalNetworkChanges(t *testing.T) {
	var monitor networkMonitor
	l := &networkListener{t: t, monitor: &monitor}
	wifi := &physicalNetwork{id: 100, name: "wlan0", kind: libbox.InterfaceTypeWIFI}
	wifi.addAddress("192.0.2.3", 24)
	wifi.addAddress("invalid", 24)
	wifi.addAddress("::1", 128)
	wifi.addAddress("192.0.2.3", 64)
	cell := &physicalNetwork{id: 101, name: "cell0", kind: libbox.InterfaceTypeCellular, metered: true, addresses: wifi.addresses}
	for _, next := range []*physicalNetwork{wifi, wifi, cell, nil, nil, wifi} {
		if err := monitor.publish(l, next); err != nil {
			t.Fatal(err)
		}
	}
	want := []int32{100, 101, -1, 100}
	if len(l.updates) != len(want) {
		t.Fatal(l.updates)
	}
	for i, id := range want {
		if l.updates[i] != id {
			t.Fatal(l.updates)
		}
	}
}

func TestHarmonyRejectInvalidPhysicalNetwork(t *testing.T) {
	var monitor networkMonitor
	l := &networkListener{t: t, monitor: &monitor}
	for _, n := range []physicalNetwork{{id: 5}, {name: "wlan0"}, {id: 3, name: "vpn-tun"}, {id: 4, name: "lo"}} {
		if monitor.publish(l, &n) == nil || len(l.updates) != 0 {
			t.Fatalf("published invalid interface: %+v", n)
		}
	}
}
