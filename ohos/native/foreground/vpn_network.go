package main

import (
	"errors"
	"net/netip"
	"slices"
	"sync/atomic"
	"syscall"

	"github.com/sagernet/sing-box/experimental/libbox"
)

// The only candidate exposed to sing-box is the physical network selected
// for NetworkKit socket binding. Its netId identifies the network in both
// callbacks. No Linux interface lookup or SO_BINDTODEVICE is needed.
type physicalNetwork struct {
	id        int32
	name      string
	mtu       int32
	kind      int32
	metered   bool
	addresses []string
}

func (n *physicalNetwork) addAddress(text string, bits int) {
	ip, err := netip.ParseAddr(text)
	if err != nil || ip.IsUnspecified() || ip.IsLoopback() {
		return
	}
	prefix := netip.PrefixFrom(ip.WithZone(""), bits)
	if prefix.IsValid() {
		n.addresses = append(n.addresses, prefix.String())
	}
}

type stringList []string

func (i *stringList) Len() int32    { return int32(len(*i)) }
func (i *stringList) HasNext() bool { return len(*i) > 0 }
func (i *stringList) Next() string {
	v := (*i)[0]
	*i = (*i)[1:]
	return v
}

type interfaceList []*libbox.NetworkInterface

func (i *interfaceList) HasNext() bool { return len(*i) > 0 }
func (i *interfaceList) Next() *libbox.NetworkInterface {
	v := (*i)[0]
	*i = (*i)[1:]
	return v
}

type networkMonitor struct {
	current atomic.Pointer[physicalNetwork]
}

func (m *networkMonitor) GetInterfaces() (libbox.NetworkInterfaceIterator, error) {
	var list interfaceList
	if n := m.current.Load(); n != nil {
		// libbox consumes its iterators, so each call needs its own cursor.
		addresses := stringList(n.addresses)
		list = append(list, &libbox.NetworkInterface{
			Index: n.id, Name: n.name, MTU: n.mtu, Type: n.kind, Metered: n.metered,
			Flags: syscall.IFF_UP | syscall.IFF_RUNNING, Addresses: &addresses,
		})
	}
	return &list, nil
}

func (m *networkMonitor) publish(listener libbox.InterfaceUpdateListener, next *physicalNetwork) error {
	if next != nil && (next.id <= 0 || next.name == "" || next.name == "vpn-tun" || next.name == "lo") {
		return errors.New("invalid HarmonyOS physical network identity")
	}
	prev := m.current.Load()
	if next == nil {
		if prev != nil {
			m.current.Store(nil)
			listener.UpdateDefaultInterface("", -1, false, false)
		}
		return nil
	}
	if prev != nil && prev.id == next.id && prev.name == next.name && prev.kind == next.kind &&
		prev.mtu == next.mtu && prev.metered == next.metered && slices.Equal(prev.addresses, next.addresses) {
		return nil
	}

	// UpdateDefaultInterface synchronously calls GetInterfaces and looks up
	// this index. Publish the complete snapshot before the callback.
	m.current.Store(next)
	listener.UpdateDefaultInterface(next.name, next.id, next.metered, false)
	return nil
}
