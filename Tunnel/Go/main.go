// Mihomo inside the app's VPN extension. tools/core.sh compiles this file in a checkout of Mihomo:
// for iOS as a C archive, and for the computer as a small program that the tests talk to.
package main

// #include <stdlib.h>
import "C"

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"runtime/debug"
	"runtime/metrics"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/metacubex/chi"
	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/component/geodata"
	"github.com/metacubex/mihomo/component/geodata/memconservative"
	"github.com/metacubex/mihomo/component/iface"
	"github.com/metacubex/mihomo/component/mmdb"
	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/hub/route"
	"github.com/metacubex/mihomo/listener"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel/statistic"
	"golang.org/x/sys/unix"
)

var (
	lock   sync.Mutex
	tun    LC.Tun
	loaded bool // false while nothing but the placeholder runs
)

// Nothing may leave the phone unproxied between the start of the tunnel and the arrival of the configuration.
const placeholder = "mode: rule\nrules: [\"MATCH,REJECT\"]\n"

func saved() string { return filepath.Join(constant.Path.HomeDir(), "config.json") }

func apply(data []byte) error {
	raw, err := config.UnmarshalRawConfig(data)
	if err != nil {
		return err
	}
	// The app decides how the core is reached; a subscription does not.
	raw.ExternalController, raw.ExternalControllerTLS, raw.ExternalControllerUnix, raw.ExternalControllerPipe = "", "", "", ""
	raw.ExternalUI, raw.ExternalUIURL, raw.ExternalDohServer, raw.Secret = "", "", "", ""
	raw.Listeners, raw.Tunnels, raw.ShadowSocksConfig, raw.VmessConfig, raw.TuicServer.Enable = nil, nil, "", "", false
	raw.Interface, raw.RoutingMark, raw.NTP.WriteToSystem = "", 0, false
	raw.FindProcessMode = process.FindProcessOff // iOS does not tell which app a connection belongs to
	raw.GeodataMode, raw.GeoAutoUpdate, raw.GeodataLoader = false, false, "memconservative"
	raw.Profile.StoreSelected = true
	raw.Tun.Enable = false
	// The tunnel sends every DNS query here, so the core must answer them.
	if !raw.DNS.Enable {
		raw.DNS.Enable = true
		raw.DNS.EnhancedMode = constant.DNSFakeIP
		raw.DNS.NameServer = []string{"https://223.5.5.5/dns-query", "https://1.12.12.12/dns-query"}
		raw.DNS.FakeIPFilter = append(raw.DNS.FakeIPFilter, "*.lan", "*.local", "+.push.apple.com", "captive.apple.com", "time.*.com", "+.stun.*.*")
	}
	raw.DNS.Listen = ""
	if capture != nil {
		if err := capture.inject(raw); err != nil {
			return err
		}
	}
	cfg, err := config.ParseRawConfig(raw)
	if err != nil {
		return err
	}
	cfg.General.Tun = tun
	executor.ApplyConfig(cfg, true)
	debug.FreeOSMemory()
	if tun.Enable && !listener.GetTunConf().Enable {
		return errors.New("the core could not open the tunnel")
	}
	return nil
}

// Runs the saved configuration again, after something around it changed.
func reload() error {
	data, err := os.ReadFile(saved())
	if err != nil {
		return err
	}
	return apply(data)
}

func answer(w http.ResponseWriter, r *http.Request, err error) {
	if err != nil {
		render.Status(r, http.StatusBadRequest)
		render.JSON(w, r, render.M{"message": err.Error()})
		return
	}
	render.NoContent(w, r)
}

// Takes a newer country or site list from the app. It goes to the disk in pieces, because the memory is small.
func takeList(name string, body io.Reader) error {
	if name != "geoip.metadb" && name != "geosite.dat" {
		return errors.New("unknown list")
	}
	path := homeFile(name)
	file, err := os.Create(path + ".new")
	if err != nil {
		return err
	}
	defer os.Remove(path + ".new")
	_, err = io.Copy(file, body)
	if err = errors.Join(err, file.Close()); err != nil {
		return err
	}
	// The core ends the whole process over a broken list, so it is checked first.
	// Reading a list takes a lot for a moment, so what the step before left behind is returned to the system.
	debug.FreeOSMemory()
	defer debug.FreeOSMemory()
	if name == "geoip.metadb" {
		if !mmdb.Verify(path + ".new") {
			return errors.New("the list is damaged")
		}
	} else {
		loader, err := geodata.GetGeoDataLoader("memconservative")
		if err == nil {
			_, err = loader.LoadSiteByPath(name+".new", "private")
		}
		if err != nil {
			return err
		}
	}
	lock.Lock()
	defer lock.Unlock()
	if err := os.Rename(path+".new", path); err != nil {
		return err
	}
	mmdb.ReloadIP()
	geodata.ClearGeoSiteCache()
	debug.FreeOSMemory()
	if !loaded {
		return nil
	}
	return reload()
}

func routes(r chi.Router) {
	r.Put("/verge/lists/{name}", func(w http.ResponseWriter, r *http.Request) {
		answer(w, r, takeList(chi.URLParam(r, "name"), http.MaxBytesReader(w, r.Body, 64<<20)))
	})
	r.Get("/verge/automation", func(w http.ResponseWriter, r *http.Request) { render.JSON(w, r, automationStatus()) })
	r.Put("/verge/automation", func(w http.ResponseWriter, r *http.Request) {
		data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 1<<20))
		if err == nil {
			err = setOptions(data, true)
		}
		answer(w, r, err)
	})
	r.Post("/verge/automation/{id}/revert", func(w http.ResponseWriter, r *http.Request) { answer(w, r, revert(chi.URLParam(r, "id"))) })
	r.Get("/verge/fetch", func(w http.ResponseWriter, r *http.Request) {
		result, err := fetch(r.Context(), r.URL.Query().Get("via"), r.URL.Query().Get("url"))
		if err != nil {
			answer(w, r, err)
			return
		}
		render.JSON(w, r, result)
	})
	r.Get("/verge/tailscale", func(w http.ResponseWriter, r *http.Request) {
		result, err := tailscaleStatus(r.Context())
		if err != nil {
			answer(w, r, err)
			return
		}
		render.JSON(w, r, result)
	})
	r.Get("/verge/capture", func(w http.ResponseWriter, r *http.Request) {
		lock.Lock()
		defer lock.Unlock()
		render.JSON(w, r, captureStatus())
	})
	r.Put("/verge/capture", func(w http.ResponseWriter, r *http.Request) {
		var next captureOptions
		err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&next)
		if err == nil {
			lock.Lock()
			defer lock.Unlock()
			err = startCapture(next)
		}
		answer(w, r, err)
	})
	r.Delete("/verge/capture", func(w http.ResponseWriter, r *http.Request) {
		lock.Lock()
		defer lock.Unlock()
		stopCapture()
		render.NoContent(w, r)
	})
	r.Get("/verge/config", func(w http.ResponseWriter, r *http.Request) {
		lock.Lock()
		defer lock.Unlock()
		render.JSON(w, r, render.M{"loaded": loaded})
	})
	// Checks the configuration, runs it, and keeps it for starts without the app.
	// With ?run=false it is only kept, for a change that the core already has.
	r.Put("/verge/config", func(w http.ResponseWriter, r *http.Request) {
		data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 32<<20))
		if err == nil {
			lock.Lock()
			defer lock.Unlock()
			if r.URL.Query().Get("run") != "false" {
				if err = apply(data); err == nil {
					loaded = true
				}
			}
			if err == nil {
				err = write(saved(), data)
			}
		}
		if err != nil {
			render.Status(r, http.StatusBadRequest)
			render.JSON(w, r, render.M{"message": err.Error()})
			return
		}
		render.NoContent(w, r)
	})
}

func write(path string, data []byte) error {
	if err := os.WriteFile(path+".new", data, 0o600); err != nil {
		return err
	}
	return os.Rename(path+".new", path)
}

func start(home string, fd, port int, secret string, fresh bool) error {
	lock.Lock()
	defer lock.Unlock()
	constant.SetHomeDir(home)
	// The extension is killed near 50 MB, Swift and the system included.
	debug.SetMemoryLimit(34 << 20)
	debug.SetGCPercent(40)
	geodata.VergeSite = func(list string) ([]byte, error) {
		return memconservative.Decode(constant.Path.GetAssetLocation("geosite.dat"), list)
	}
	// The tests open a tunnel of their own, which needs root.
	test := os.Getenv("VERGE_TUN")
	if fd > 0 || test != "" {
		stack, mtu := constant.TunGvisor, uint32(4064)
		if test != "" {
			_, _ = fmt.Sscan(os.Getenv("VERGE_MTU"), &mtu)
			stack = constant.StackTypeMapping[test]
		}
		tun = LC.Tun{
			Enable: true, Device: os.Getenv("VERGE_TUN_NAME"), FileDescriptor: fd, Stack: stack, MTU: mtu, RecvMsgX: os.Getenv("VERGE_RECV") != "", // SendMsgX can freeze the system
			DNSHijack:    []string{"0.0.0.0:53"},
			Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.19.0.1/30")},
			Inet6Address: []netip.Prefix{netip.MustParsePrefix("fdfe:dcba:9876::1/126")},
			ProcessorsPerChannel: 1,
		}
	}
	data := []byte(placeholder)
	if !fresh {
		old, err := os.ReadFile(saved())
		if err != nil {
			return errors.New("open the app and connect once first")
		}
		data = old
	}
	if err := apply(data); err != nil {
		return err
	}
	loaded = !fresh
	go giveBack()
	startAutomation()
	route.Register(routes)
	route.ReCreateServer(&route.Config{Addr: fmt.Sprintf("127.0.0.1:%d", port), Secret: secret})
	return nil
}

// After many connections the runtime keeps what they used for a long time. iOS counts that as used, so it goes back.
func giveBack() {
	sample := []metrics.Sample{{Name: "/memory/classes/heap/free:bytes"}, {Name: "/memory/classes/heap/unused:bytes"}}
	for range time.Tick(10 * time.Second) {
		metrics.Read(sample)
		if sample[0].Value.Uint64()+sample[1].Value.Uint64() > 6<<20 {
			debug.FreeOSMemory()
		}
	}
}

// The system gives the extension a tunnel but no official way to its descriptor.
func tunnelDescriptor() (int, error) {
	for fd := 0; fd < 1024; fd++ {
		if name, err := unix.GetsockoptString(fd, 2, 2); err == nil && strings.HasPrefix(name, "utun") {
			return syscall.Dup(fd) // the core closes its own copy
		}
	}
	return 0, errors.New("the system gave no tunnel")
}

// VergeStart returns nil, or a message the caller must free.
//
//export VergeStart
func VergeStart(home *C.char, port C.int, secret *C.char, fresh C.int) *C.char {
	fd, err := tunnelDescriptor()
	if err == nil {
		err = start(C.GoString(home), fd, int(port), C.GoString(secret), fresh != 0)
	}
	if err != nil {
		return C.CString(err.Error())
	}
	return nil
}

//export VergeStop
func VergeStop() { executor.Shutdown() }

// VergeNetworkChanged drops what was opened through the previous network, which no longer answers.
//
//export VergeNetworkChanged
func VergeNetworkChanged() {
	iface.FlushCache()
	resolver.ResetConnection()
	statistic.DefaultManager.Range(func(c statistic.Tracker) bool { _ = c.Close(); return true })
}

// VergeNetworkIs tells the kind of network: 1 is Wi-Fi, 2 is cellular.
//
//export VergeNetworkIs
func VergeNetworkIs(kind C.int) { networkIs(map[int]string{1: "wifi", 2: "cellular"}[int(kind)]) }

//export VergeTrim
func VergeTrim() { debug.FreeOSMemory() }

var probe func(string) bool

// Only for tests: verge-core <home> <port> <secret> [fresh]
func main() {
	if len(os.Args) < 4 {
		log.Fatalln("usage: verge-core <home> <port> <secret> [fresh]")
	}
	var port int
	_, _ = fmt.Sscan(os.Args[2], &port)
	if err := start(os.Args[1], 0, port, os.Args[3], len(os.Args) > 4); err != nil {
		log.Fatalln("%s", err)
	}
	// The tests type the kind of network.
	lines := bufio.NewScanner(os.Stdin)
	for lines.Scan() {
		if probe == nil || !probe(lines.Text()) {
			networkIs(lines.Text())
		}
	}
	select {}
}
