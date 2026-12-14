// The system VPN runs only in the separate VpnExtensionAbility process.
package main

/*
#cgo LDFLAGS: -lnet_connection -lhilog_ndk.z
#include <network/netmanager/net_connection.h>
#include <string.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <netdb.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <hilog/log.h>

static int physical(NetConn_NetHandle *net, int *rank) {
  NetConn_NetCapabilities caps = {0};
  if (OH_NetConn_GetNetCapabilities(net, &caps) != 0) return 0;
  int internet = 0, validated = 0, notVpn = 0, wifi = 0;
  for (int i = 0; i < caps.netCapsSize && i < NETCONN_MAX_CAP_SIZE; ++i) {
    switch (caps.netCaps[i]) {
      case NETCONN_NET_CAPABILITY_INTERNET: internet = 1; break;
      case NETCONN_NET_CAPABILITY_VALIDATED: validated = 1; break;
      case NETCONN_NET_CAPABILITY_NOT_VPN: notVpn = 1; break;
      default: break;
    }
  }
  for (int i = 0; i < caps.bearerTypesSize && i < NETCONN_MAX_BEARER_TYPE_SIZE; ++i) {
    if (caps.bearerTypes[i] == NETCONN_BEARER_VPN) return 0;
    if (caps.bearerTypes[i] == NETCONN_BEARER_WIFI || caps.bearerTypes[i] == NETCONN_BEARER_ETHERNET) wifi = 1;
  }
  *rank = validated * 2 + wifi;
  return internet && notVpn;
}

static int selectPhysical(NetConn_NetHandle *net, int32_t previous) {
  int rank = -1;
  if (OH_NetConn_GetDefaultNet(net) == 0 && physical(net, &rank)) return 1;
  NetConn_NetHandleList list = {0};
  int best = -1;
  if (OH_NetConn_GetAllNets(&list) != 0) list.netHandleListSize = 0;
  for (int i = 0; i < list.netHandleListSize && i < NETCONN_MAX_NET_SIZE; ++i) {
    if (physical(&list.netHandles[i], &rank) && rank > best) {
      *net = list.netHandles[i];
      best = rank;
    }
  }
  if (best >= 0) return 1;
  // Some systems stop listing the underlying network when TUN becomes the
  // default. Revalidate the known physical network before using it again.
  net->netId = previous;
  return previous > 0 && physical(net, &rank);
}

static int bindPhysical(int fd, int32_t previous, int32_t *chosen) {
  NetConn_NetHandle net = {0};
  if (!selectPhysical(&net, previous) || net.netId <= 0) return -1;
  int result = OH_NetConn_BindSocket(fd, &net);
  if (result == 0) *chosen = net.netId;
  return result;
}

static int checkPhysical(int32_t *chosen) {
  int fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
  if (fd < 0) return -2;
  // No packets are sent. Verify the VPN core can bind its outbound sockets
  // before asking the system to route traffic into the tunnel.
  int result = bindPhysical(fd, 0, chosen);
  close(fd);
  return result;
}

static int lookupPhysical(char *name, int family, int32_t previous, char *buffer, size_t max) {
  NetConn_NetHandle net = {0};
  if (max == 0 || !selectPhysical(&net, previous) || net.netId <= 0) return -1;
  buffer[0] = 0;
  struct addrinfo hint = {0};
  struct addrinfo *addresses = NULL;
  hint.ai_family = family;
  hint.ai_socktype = SOCK_STREAM;
  int code = OH_NetConn_GetAddrInfo(name, NULL, &hint, &addresses, net.netId);
  if (code != 0) {
    if (addresses != NULL) OH_NetConn_FreeDnsResult(addresses);
    return code;
  }
  size_t used = 0;
  for (struct addrinfo *a = addresses; a; a = a->ai_next) {
    if (!a->ai_addr || a->ai_family != family) continue;
    char text[INET6_ADDRSTRLEN];
    const void *ip = family == AF_INET
      ? (const void *)&((const struct sockaddr_in *)a->ai_addr)->sin_addr
      : (const void *)&((const struct sockaddr_in6 *)a->ai_addr)->sin6_addr;
    if (!inet_ntop(family, ip, text, sizeof(text))) continue;
    size_t length = strlen(text);
    if (used + length + 2 > max) break;
    memcpy(buffer + used, text, length);
    used += length;
    buffer[used++] = '\n';
    buffer[used] = 0;
  }
  if (addresses != NULL) OH_NetConn_FreeDnsResult(addresses);
  return 0;
}
static void vpnStage(const char *message) {
  OH_LOG_Print(LOG_APP, LOG_INFO, 0x0178, "HiddifyVPN", "%{public}s", message);
}
*/
import "C"

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	hcore "github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/sagernet/sing-box/experimental/libbox"
)

type vpnPlatform struct {
	tunQueue
	networkMonitor
	once         sync.Once
	failed       atomic.Bool
	physicalID   atomic.Int32
	bindWarning  atomic.Bool
	dnsWarning   atomic.Bool
	monitorMu    sync.Mutex
	monitorStops []chan struct{}
}

var vpn struct {
	control  sync.Mutex
	state    sync.Mutex
	platform *vpnPlatform
}

func currentVPN() *vpnPlatform {
	vpn.state.Lock()
	defer vpn.state.Unlock()
	return vpn.platform
}
func (p *vpnPlatform) cancel() { p.once.Do(func() { close(p.done) }) }

func (p *vpnPlatform) UsePlatformAutoDetectInterfaceControl() bool { return true }
func (p *vpnPlatform) AutoDetectInterfaceControl(fd int32) error {
	var chosen C.int32_t
	if r := C.bindPhysical(C.int(fd), C.int32_t(p.physicalID.Load()), &chosen); r != 0 {
		if p.bindWarning.CompareAndSwap(false, true) {
			vpnStage(fmt.Sprintf("outbound socket bind failed (%d)", int(r)))
		}
		return fmt.Errorf("no usable physical network for the VPN socket (%d)", int(r))
	}
	p.physicalID.Store(int32(chosen))
	return nil
}
func (p *vpnPlatform) physicalNetwork() (*physicalNetwork, error) {
	var net C.NetConn_NetHandle
	if C.selectPhysical(&net, C.int32_t(p.physicalID.Load())) == 0 {
		return nil, errors.New("no physical network available for HarmonyOS VPN")
	}
	var props C.NetConn_ConnectionProperties
	if code := C.OH_NetConn_GetConnectionProperties(&net, &props); code != 0 {
		return nil, fmt.Errorf("HarmonyOS network properties unavailable (%d)", int(code))
	}
	var caps C.NetConn_NetCapabilities
	if code := C.OH_NetConn_GetNetCapabilities(&net, &caps); code != 0 {
		return nil, fmt.Errorf("HarmonyOS network capabilities unavailable (%d)", int(code))
	}
	n := &physicalNetwork{
		id: int32(net.netId), name: C.GoString(&props.ifaceName[0]), mtu: int32(props.mtu),
		kind: libbox.InterfaceTypeOther, metered: true,
	}
	for i := 0; i < int(caps.bearerTypesSize) && i < len(caps.bearerTypes); i++ {
		switch caps.bearerTypes[i] {
		case C.NETCONN_BEARER_WIFI:
			n.kind = libbox.InterfaceTypeWIFI
		case C.NETCONN_BEARER_CELLULAR:
			n.kind = libbox.InterfaceTypeCellular
		case C.NETCONN_BEARER_ETHERNET:
			n.kind = libbox.InterfaceTypeEthernet
		case C.NETCONN_BEARER_VPN:
			return nil, errors.New("cannot use a VPN as its own physical network")
		}
	}
	for i := 0; i < int(caps.netCapsSize) && i < len(caps.netCaps); i++ {
		if caps.netCaps[i] == C.NETCONN_NET_CAPABILITY_NOT_METERED {
			n.metered = false
		}
	}
	for i := 0; i < int(props.netAddrListSize) && i < len(props.netAddrList); i++ {
		addr := &props.netAddrList[i]
		n.addAddress(C.GoString(&addr.address[0]), int(addr.prefixlen))
	}
	p.physicalID.Store(n.id)
	return n, nil
}

func (p *vpnPlatform) StartDefaultInterfaceMonitor(l libbox.InterfaceUpdateListener) error {
	// The first dial can run as soon as Start returns.
	initial, err := p.physicalNetwork()
	if err != nil {
		return err
	}
	if err := p.publish(l, initial); err != nil {
		return err
	}
	p.monitorMu.Lock()
	stop := make(chan struct{})
	p.monitorStops = append(p.monitorStops, stop)
	p.monitorMu.Unlock()
	go func() {
		timer := time.NewTicker(3 * time.Second)
		defer timer.Stop()
		for {
			select {
			case <-p.done:
				return
			case <-stop:
				return
			case <-timer.C:
			}
			next, err := p.physicalNetwork()
			if err == nil {
				err = p.publish(l, next)
			}
			if err != nil && p.current.Load() != nil {
				vpnStage(err.Error())
				p.publish(l, nil)
			}
		}
	}()
	return nil
}

func (p *vpnPlatform) CloseDefaultInterfaceMonitor(libbox.InterfaceUpdateListener) error {
	p.monitorMu.Lock()
	defer p.monitorMu.Unlock()
	for _, stop := range p.monitorStops {
		close(stop)
	}
	p.monitorStops = nil
	return nil
}
func (*vpnPlatform) UnderNetworkExtension() bool                   { return true }
func (*vpnPlatform) IncludeAllNetworks() bool                      { return false }
func (p *vpnPlatform) LocalDNSTransport() libbox.LocalDNSTransport { return physicalDNS{p} }

type physicalDNS struct{ p *vpnPlatform }

func (physicalDNS) Raw() bool                                      { return false }
func (physicalDNS) Exchange(*libbox.ExchangeContext, []byte) error { return errors.ErrUnsupported }
func (d physicalDNS) Lookup(ctx *libbox.ExchangeContext, network, domain string) error {
	var family C.int
	switch network {
	case "ip4":
		family = C.AF_INET
	case "ip6":
		family = C.AF_INET6
	default:
		return errors.ErrUnsupported
	}
	var buffer [4096]C.char
	host := C.CString(domain)
	defer C.free(unsafe.Pointer(host))
	result := C.lookupPhysical(host, family, C.int32_t(d.p.physicalID.Load()), &buffer[0], C.size_t(len(buffer)))
	if result != 0 {
		if d.p.dnsWarning.CompareAndSwap(false, true) {
			vpnStage(fmt.Sprintf("physical local DNS failed (%d)", int(result)))
		}
		return fmt.Errorf("HarmonyOS physical DNS lookup failed (%d)", int(result))
	}
	ctx.Success(C.GoString(&buffer[0]))
	return nil
}
func (*vpnPlatform) FindConnectionOwner(int32, string, int32, string, int32) (*libbox.ConnectionOwner, error) {
	return nil, errors.ErrUnsupported
}
func (*vpnPlatform) ReadWIFIState() *libbox.WIFIState                         { return nil }
func (*vpnPlatform) SystemCertificates() libbox.StringIterator                { return nil }
func (*vpnPlatform) ClearDNSCache()                                           {}
func (*vpnPlatform) SendNotification(*libbox.Notification) error              { return nil }
func (*vpnPlatform) CancelNotification(string, int32) error                   { return nil }
func (*vpnPlatform) StartNeighborMonitor(libbox.NeighborUpdateListener) error { return nil }
func (*vpnPlatform) CloseNeighborMonitor(libbox.NeighborUpdateListener) error { return nil }
func (*vpnPlatform) RegisterMyInterface(string)                               {}
func (*vpnPlatform) UsePlatformShell() bool                                   { return false }
func (*vpnPlatform) CheckPlatformShell() error                                { return errors.ErrUnsupported }
func (*vpnPlatform) OpenShellSession(*libbox.PlatformUser, string, libbox.StringIterator, string, int32, int32) (libbox.ShellSession, error) {
	return nil, errors.ErrUnsupported
}
func (*vpnPlatform) LookupUser(string) (*libbox.PlatformUser, error) {
	return nil, errors.ErrUnsupported
}
func (*vpnPlatform) LookupSFTPServer() (string, error)     { return "", errors.ErrUnsupported }
func (*vpnPlatform) ReadSystemSSHHostKey() (string, error) { return "", errors.ErrUnsupported }
func (*vpnPlatform) TailscaleHostname() string             { return "" }
func (*vpnPlatform) UsePlatformBridge() bool               { return false }
func (*vpnPlatform) CreateBridge(*libbox.BridgeOptions) (libbox.BridgeSession, error) {
	return nil, errors.ErrUnsupported
}
func (*vpnPlatform) UsePlatformAutoRedirect() bool { return false }
func (*vpnPlatform) CreateAutoRedirect([]byte, libbox.AutoRedirectHandler) (libbox.AutoRedirectSession, error) {
	return nil, errors.ErrUnsupported
}

var _ libbox.PlatformInterface = (*vpnPlatform)(nil)

func vpnStage(stage string) {
	value := C.CString(stage)
	C.vpnStage(value)
	C.free(unsafe.Pointer(value))
}

//export ohosVpnSetup
func ohosVpnSetup(base, work, temp, client *C.char, port C.int) *C.char {
	vpn.control.Lock()
	defer vpn.control.Unlock()
	if currentVPN() != nil {
		return ownedError(errors.New("VPN core already initialized"))
	}
	if port < 1024 || port > 65535 {
		return ownedError(errors.New("invalid VPN control port"))
	}
	vpnStage("checking physical socket binding")
	var chosen C.int32_t
	if code := C.checkPhysical(&chosen); code != 0 {
		return ownedError(fmt.Errorf("HarmonyOS VPN could not bind an outbound socket to a physical network (%d).", int(code)))
	}
	vpnStage("initializing Go VPN core")
	workDir := C.GoString(work)
	if err := os.MkdirAll(filepath.Join(workDir, "data"), 0700); err != nil {
		vpnStage("VPN core storage unavailable")
		return ownedError(errors.New("The VPN core could not open its private working directory."))
	}
	p := &vpnPlatform{tunQueue: tunQueue{done: make(chan struct{}), timeout: 15 * time.Second}}
	p.physicalID.Store(int32(chosen))
	mode := hcore.SetupMode_GRPC_BACKGROUND
	if err := hcore.Setup(&hcore.SetupRequest{BasePath: C.GoString(base), WorkingDir: workDir, TempDir: C.GoString(temp), Listen: "127.0.0.1:" + strconv.Itoa(int(port)), Mode: mode}, p); err != nil {
		p.cancel()
		hcore.CloseGrpcServer(mode)
		vpnStage("Go VPN setup failed")
		return ownedError(errors.New("The authenticated VPN core could not initialize."))
	}
	if err := hcore.AddGrpcClientPublicKey([]byte(C.GoString(client))); err != nil {
		p.cancel()
		hcore.CloseGrpcServer(mode)
		vpnStage("VPN client certificate registration failed")
		return ownedError(errors.New("The VPN core could not register its control certificate."))
	}
	vpnStage("Go VPN control server ready")
	vpn.state.Lock()
	hcore.SetCoreStoppedHandler(func(_ hcore.MessageType, _ string) { p.failed.Store(true) })
	vpn.platform = p
	vpn.state.Unlock()
	return ownedError(nil)
}

//export ohosVpnCertificate
func ohosVpnCertificate() *C.char {
	if currentVPN() == nil {
		return C.CString("")
	}
	return C.CString(string(hcore.GetGrpcServerPublicKey()))
}

//export ohosVpnTakeRequest
func ohosVpnTakeRequest() *C.char {
	p := currentVPN()
	if p == nil {
		return C.CString("")
	}
	return C.CString(p.take())
}

//export ohosVpnAnswer
func ohosVpnAnswer(id, fd C.int) C.int {
	p := currentVPN()
	if p == nil {
		return 0
	}
	if p.send(int(id), int(fd)) {
		return 1
	}
	return 0
}

//export ohosVpnStop
func ohosVpnStop() *C.char {
	vpn.control.Lock()
	defer vpn.control.Unlock()
	p := currentVPN()
	if p == nil {
		return ownedError(nil)
	}
	p.cancel()
	hcore.SetCoreStoppedHandler(nil)
	_, err := hcore.Stop()
	hcore.CloseGrpcServer(hcore.SetupMode_GRPC_BACKGROUND)
	vpn.state.Lock()
	vpn.platform = nil
	vpn.state.Unlock()
	return ownedError(err)
}

func (p *vpnPlatform) OpenTun(options libbox.TunOptions) (int32, error) {
	return p.openTun(options)
}

//export ohosVpnFailed
func ohosVpnFailed() C.int {
	p := currentVPN()
	if p != nil && p.failed.Load() {
		return 1
	}
	return 0
}

// SystemTunName is the fixed vNIC name documented by HarmonyOS NetworkKit.
// The descriptor comes from VpnConnection.create, not from opening /dev/net/tun.
func (*vpnPlatform) SystemTunName() string { return "vpn-tun" }
