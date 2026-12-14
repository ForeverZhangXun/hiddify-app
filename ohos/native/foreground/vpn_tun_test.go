package main

import (
	"encoding/json"
	"net/netip"
	"testing"
	"time"
)

type tunResult struct {
	fd  int32
	err error
}

func issue(queue *tunQueue) <-chan tunResult {
	done := make(chan tunResult, 1)
	go func() {
		fd, err := queue.exchange(tunConfig{
			Addresses: []prefix{{"172.19.0.1", 28}, {"fdfe:dcba:9876::1", 126}},
			Routes:    []prefix{{"0.0.0.0", 0}, {"::", 0}},
			DNS:       []string{"172.19.0.2"}, MTU: 1500,
		})
		done <- tunResult{fd, err}
	}()
	return done
}

func request(t *testing.T, q *tunQueue) tunConfig {
	t.Helper()
	until := time.Now().Add(time.Second)
	for time.Now().Before(until) {
		if text := q.take(); text != "" {
			var config tunConfig
			if err := json.Unmarshal([]byte(text), &config); err != nil {
				t.Fatal(err)
			}
			return config
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("request not delivered")
	return tunConfig{}
}

func TestHarmonyTunDescriptorHandoff(t *testing.T) {
	q := &tunQueue{done: make(chan struct{}), timeout: time.Second}
	done := issue(q)
	config := request(t, q)
	if len(config.Routes) != 2 || config.Routes[0].Address != "0.0.0.0" || config.Routes[1].Address != "::" || len(config.DNS) != 1 {
		t.Fatalf("routes and DNS lost in handoff: %+v", config)
	}
	if q.take() != "" {
		t.Fatal("request was delivered twice")
	}
	if q.send(config.ID+1, 22) {
		t.Fatal("accepted wrong request ID")
	}
	if !q.send(config.ID, 23) {
		t.Fatal("did not accept the TUN descriptor")
	}
	if q.send(config.ID, 24) {
		t.Fatal("accepted duplicate descriptor")
	}
	if got := <-done; got.fd != 23 || got.err != nil {
		t.Fatalf("wrong result: %+v", got)
	}
}

func TestHarmonyTunCancellationAndTimeout(t *testing.T) {
	t.Run("cancel", func(t *testing.T) {
		q := &tunQueue{done: make(chan struct{}), timeout: time.Second}
		done := issue(q)
		config := request(t, q)
		close(q.done)
		if got := <-done; got.err == nil || got.fd >= 0 {
			t.Fatalf("cancel ignored: %+v", got)
		}
		if q.send(config.ID, 23) {
			t.Fatal("accepted descriptor after cancellation")
		}
	})
	t.Run("timeout", func(t *testing.T) {
		q := &tunQueue{done: make(chan struct{}), timeout: 30 * time.Millisecond}
		done := issue(q)
		config := request(t, q)
		if got := <-done; got.err == nil || got.fd >= 0 {
			t.Fatalf("timeout ignored: %+v", got)
		}
		if q.send(config.ID, 23) {
			t.Fatal("accepted descriptor after timeout")
		}
	})
}

func TestHarmonyVpnRoutesKeepOnlyLocalControlOut(t *testing.T) {
	routes, err := routeWithoutLoopback([]prefix{{"0.0.0.0", 0}, {"::", 0}})
	if err != nil {
		t.Fatal(err)
	}
	got := make([]netip.Prefix, 0, len(routes))
	hasIPv6Default := false
	for _, r := range routes {
		target := netip.PrefixFrom(netip.MustParseAddr(r.Address), int(r.Length)).Masked()
		if target == netip.MustParsePrefix("::/0") {
			hasIPv6Default = true
		}
		got = append(got, target)
	}
	if !hasIPv6Default {
		t.Fatal("IPv6 default route was lost")
	}
	for _, a := range []string{"1.1.1.1", "126.255.255.255", "128.0.0.0", "172.19.0.2", "192.0.2.1", "2001:db8::1", "127.0.0.1", "127.255.255.255"} {
		ip := netip.MustParseAddr(a)
		covered := false
		for _, r := range got {
			if r.Contains(ip) {
				covered = true
				break
			}
		}
		if covered == ip.IsLoopback() {
			t.Errorf("wrong tunnel route for %s", a)
		}
	}
	private, err := routeWithoutLoopback([]prefix{{"10.0.0.0", 8}})
	if err != nil || len(private) != 1 || private[0] != (prefix{"10.0.0.0", 8}) {
		t.Fatalf("specific route changed: %v %v", private, err)
	}
}
