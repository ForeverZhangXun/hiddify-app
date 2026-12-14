#!/usr/bin/env python3
"""Build-only changes for a system-managed HarmonyOS TUN, all other targets untouched."""
import json
import sys
from pathlib import Path

if len(sys.argv) not in (3, 4) or (len(sys.argv) == 4 and sys.argv[3] != "--test"):
    sys.exit("usage: prepare-harmony-tun-overlay.py CORE EXISTING_OUTPUT [--test]")
core = Path(sys.argv[1]).resolve()
out = Path(sys.argv[2]).resolve() / "tun-overlay"
out.mkdir()
replace = {}


def write_overlay(relative, old, new):
    original = core / relative
    source = Path(replace.get(str(original), original)).read_text(encoding="utf-8")
    if source.count(old) != 1:
        sys.exit(f"Unexpected pinned Core source: {relative}")
    path = out / original.name
    path.write_text(source.replace(old, new, 1), encoding="utf-8")
    replace[str(original)] = str(path)


write_overlay(
    "hiddify-sing-box/experimental/libbox/service.go",
    """	options.Name, err = getTunnelName(tunFd)
	if err != nil {
		return nil, E.Cause(err, "query tun name")
	}""",
    """	if err = configurePlatformTunIdentity(options, w.iif, tunFd, getTunnelName); err != nil {
		return nil, E.Cause(err, "query tun name")
	}""",
)
service = out / "service.go"
with service.open("a", encoding="utf-8") as f:
    f.write("""

// A system VPN extension may know the interface name without being allowed
// to query Linux TUN metadata. Only an explicit platform provider opts in.
func configurePlatformTunIdentity(options *tun.Options, platform any, fd int32, query func(int32) (string, error)) error {
	if named, ok := platform.(interface{ SystemTunName() string }); ok {
		name := named.SystemTunName()
		if name == "" || fd <= 0 {
			return E.New("invalid system TUN descriptor or name")
		}
		options.Name = name
		options.EXP_ExternalConfiguration = true
		// System supplies plain packets. Do not probe privileged GSO flags.
		options.GSO = false
		return nil
	}
	name, err := query(fd)
	if err != nil {
		return err
	}
	options.Name = name
	return nil
}
""")
write_overlay(
    "hiddify-sing-box/replace/sing-tun/tun_linux.go",
    "func (t *NativeTun) Name() (string, error) {\n",
    """func (t *NativeTun) Name() (string, error) {
	if t.options.FileDescriptor > 0 && t.options.EXP_ExternalConfiguration && t.options.Name != "" {
		return t.options.Name, nil
	}
""",
)
# The Go packet stack also probes VNET_HDR independently of the GSO option.
write_overlay(
    "hiddify-sing-box/replace/sing-tun/tun_linux.go",
    "func (t *NativeTun) vnetHeaderEnabled() (bool, error) {\n",
    """func (t *NativeTun) vnetHeaderEnabled() (bool, error) {
	if t.options.FileDescriptor > 0 && t.options.EXP_ExternalConfiguration && t.options.Name == "vpn-tun" {
		return false, nil
	}
""",
)
if len(sys.argv) == 4:
    write_overlay(
        "hiddify-sing-box/experimental/libbox/h_libbox_test.go",
        '\t"github.com/sagernet/sing-box/adapter"',
        '\t"github.com/sagernet/sing-box/adapter"\n\ttun "github.com/sagernet/sing-tun"',
    )
    with (out / "h_libbox_test.go").open("a", encoding="utf-8") as f:
        f.write("""

type systemNamedTun string
func (n systemNamedTun) SystemTunName() string { return string(n) }

func TestHarmonySystemTunIdentity(t *testing.T) {
	query := func(int32) (string, error) {
		t.Fatal("a system-owned TUN must not use the Linux ioctl")
		return "", nil
	}
	options := tun.Options{Name: "placeholder", GSO: true, AutoRoute: true, StrictRoute: true}
	require.NoError(t, configurePlatformTunIdentity(&options, systemNamedTun("vpn-tun"), 7, query))
	require.Equal(t, "vpn-tun", options.Name)
	require.True(t, options.EXP_ExternalConfiguration)
	require.False(t, options.GSO)
	require.True(t, options.AutoRoute)
	require.True(t, options.StrictRoute)
	require.Error(t, configurePlatformTunIdentity(&options, systemNamedTun(""), 7, query))
	require.Error(t, configurePlatformTunIdentity(&options, systemNamedTun("vpn-tun"), -1, query))
}

func TestOrdinaryPlatformTunIdentity(t *testing.T) {
	options := tun.Options{GSO: true}
	require.NoError(t, configurePlatformTunIdentity(&options, struct{}{}, 11, func(fd int32) (string, error) {
		require.Equal(t, int32(11), fd)
		return "test-linux-tun", nil
	}))
	require.Equal(t, "test-linux-tun", options.Name)
	require.True(t, options.GSO)
	require.False(t, options.EXP_ExternalConfiguration)
}
""")
path = out / "overlay.json"
path.write_text(json.dumps({"Replace": replace}, indent=2) + "\n", encoding="utf-8")
print(path)
