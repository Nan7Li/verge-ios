// What keeps working while the app is closed: failover and network scenes.
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/component/profile/cachefile"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
)

type options struct {
	Failover struct {
		On bool `json:"on"`
		// Empty follows the group that the last rule uses.
		Group     string `json:"group"`
		Threshold int    `json:"threshold"`
		Cooldown  int    `json:"cooldown"`
		Interval  int    `json:"interval"`
	} `json:"failover"`
	Scenes []scene `json:"scenes"`
}

type scene struct {
	Network string `json:"network"` // wifi or cellular
	Mode    string `json:"mode"`
	Group   string `json:"group"`
	Node    string `json:"node"`
}

type event struct {
	ID       string `json:"id"`
	Time     int64  `json:"time"`
	Group    string `json:"group"`
	Previous string `json:"previous"`
	Selected string `json:"selected"`
	Failures int    `json:"failures"`
	Reverted bool   `json:"reverted"`
}

var (
	automation struct {
		sync.Mutex
		options
		events   []event
		failures int
		node     string
		switched time.Time
		cursor   int
		wake     chan struct{}
		network  string
		timer    *time.Timer
		scene    string // what the last scene could not do, for the app
	}
	probeURLs = []string{"https://www.gstatic.com/generate_204", "https://cp.cloudflare.com/generate_204"}
)

func randomText() string {
	var key [16]byte
	_, _ = rand.Read(key[:])
	return hex.EncodeToString(key[:])
}

func homeFile(name string) string { return filepath.Join(constant.Path.HomeDir(), name) }

func setOptions(data []byte, keep bool) error {
	var next options
	if err := json.Unmarshal(data, &next); err != nil {
		return err
	}
	f := &next.Failover
	f.Threshold, f.Cooldown = min(max(f.Threshold, 2), 10), min(max(f.Cooldown, 60), 3600)
	if f.Interval <= 0 {
		f.Interval = 60
	}
	automation.Lock()
	defer automation.Unlock()
	if keep {
		if err := write(homeFile("options.json"), data); err != nil {
			return err
		}
	}
	automation.options = next
	automation.failures = 0
	select {
	case automation.wake <- struct{}{}:
	default:
	}
	return nil
}

func startAutomation() {
	automation.wake = make(chan struct{}, 1)
	if data, err := os.ReadFile(homeFile("failover.json")); err == nil {
		_ = json.Unmarshal(data, &automation.events)
	}
	if data, err := os.ReadFile(homeFile("options.json")); err == nil {
		_ = setOptions(data, false)
	}
	go func() {
		for {
			automation.Lock()
			on, wait := automation.Failover.On, time.Duration(automation.Failover.Interval)*time.Second
			if automation.failures > 0 && wait > 10*time.Second {
				wait = 10 * time.Second // look again soon after a first failure
			}
			automation.Unlock()
			if !on {
				<-automation.wake
				continue
			}
			select {
			case <-automation.wake:
			case <-time.After(wait):
				checkNode()
			}
		}
	}()
}

// The group the user's choice sits in: groups in between are followed.
func targetGroup(name string) (string, outboundgroup.ProxyGroup, constant.Proxy) {
	proxies := tunnel.Proxies()
	if name == "" {
		switch tunnel.Mode() {
		case tunnel.Global:
			name = "GLOBAL"
		case tunnel.Rule:
			rules := tunnel.Rules()
			if len(rules) == 0 {
				return "", nil, nil
			}
			name = rules[len(rules)-1].Adapter()
		default:
			return "", nil, nil
		}
	}
	for range 8 {
		proxy := proxies[name]
		if proxy == nil || proxy.Type() != constant.Selector {
			return "", nil, nil
		}
		group, ok := proxy.Adapter().(outboundgroup.ProxyGroup)
		if !ok {
			return "", nil, nil
		}
		for _, member := range group.Proxies() {
			if member.Name() != group.Now() {
				continue
			}
			if member.Type() != constant.Selector {
				return name, group, member
			}
		}
		name = group.Now()
	}
	return "", nil, nil
}

// Zero means that no address answered.
func measure(proxy constant.Proxy, all bool) uint16 {
	var total, passed uint32
	for _, url := range probeURLs {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		delay, err := proxy.URLTest(ctx, url, nil)
		cancel()
		if err != nil || delay == 0 {
			if all {
				return 0
			}
			continue
		}
		if !all {
			return delay
		}
		total, passed = total+uint32(delay), passed+1
	}
	if passed == 0 {
		return 0
	}
	return uint16(total / passed)
}

func selectNode(name, node string) error {
	proxy := tunnel.Proxies()[name]
	if proxy == nil {
		return errors.New("no group " + name)
	}
	group, ok := proxy.Adapter().(outboundgroup.SelectAble)
	if !ok {
		return errors.New(name + " cannot be switched")
	}
	if err := group.Set(node); err != nil {
		return err
	}
	cachefile.Cache().SetSelected(name, node)
	return nil
}

func checkNode() {
	automation.Lock()
	policy := automation.Failover
	automation.Unlock()
	name, group, active := targetGroup(policy.Group)
	if active == nil || active.Type() == constant.Direct || active.Type() == constant.Reject {
		return
	}
	alive := measure(active, false) > 0
	automation.Lock()
	if automation.node != active.Name() {
		automation.node, automation.failures = active.Name(), 0
	}
	if alive {
		automation.failures = 0
	} else {
		automation.failures++
	}
	failures := automation.failures
	waiting := failures < policy.Threshold || time.Since(automation.switched) < time.Duration(policy.Cooldown)*time.Second
	var candidates []constant.Proxy
	for _, proxy := range group.Proxies() {
		switch proxy.Type() {
		case constant.Direct, constant.Reject, constant.RejectDrop, constant.Compatible, constant.Pass, constant.Dns, constant.Tailscale:
			continue
		}
		if proxy.Name() != active.Name() && proxy.Name() != tapName {
			candidates = append(candidates, proxy)
		}
	}
	// Four at a time, the next four in the next round.
	var round []constant.Proxy
	if !waiting && len(candidates) > 0 {
		for i := range min(4, len(candidates)) {
			round = append(round, candidates[(automation.cursor+i)%len(candidates)])
		}
		automation.cursor = (automation.cursor + len(round)) % len(candidates)
	}
	automation.Unlock()
	var best constant.Proxy
	var bestDelay uint16
	for _, proxy := range round {
		if delay := measure(proxy, true); delay > 0 && (best == nil || delay < bestDelay) {
			best, bestDelay = proxy, delay
		}
	}
	// When nothing answers, the network is down rather than the node. And the user may have chosen in the meantime.
	if best == nil || group.Now() != active.Name() || selectNode(name, best.Name()) != nil {
		return
	}
	log.Infoln("[Failover] %s: %s -> %s", name, active.Name(), best.Name())
	automation.Lock()
	defer automation.Unlock()
	automation.failures, automation.switched = 0, time.Now()
	automation.events = append([]event{{ID: randomText(), Time: time.Now().Unix(), Group: name, Previous: active.Name(), Selected: best.Name(), Failures: failures}}, automation.events...)
	automation.events = automation.events[:min(len(automation.events), 24)]
	saveEvents()
}

func saveEvents() {
	data, _ := json.Marshal(automation.events)
	_ = write(homeFile("failover.json"), data)
}

func revert(id string) error {
	automation.Lock()
	defer automation.Unlock()
	for i := range automation.events {
		e := &automation.events[i]
		if e.ID != id || e.Reverted {
			continue
		}
		proxy := tunnel.Proxies()[e.Group]
		if proxy == nil {
			return errors.New("no group " + e.Group)
		}
		if group, ok := proxy.Adapter().(outboundgroup.ProxyGroup); !ok || group.Now() != e.Selected {
			return errors.New("the group was changed since")
		}
		if err := selectNode(e.Group, e.Previous); err != nil {
			return err
		}
		e.Reverted = true
		saveEvents()
		return nil
	}
	return errors.New("no such event")
}

func automationStatus() map[string]any {
	automation.Lock()
	defer automation.Unlock()
	events := automation.events
	if events == nil {
		events = []event{}
	}
	return map[string]any{"events": events, "failures": automation.failures, "network": automation.network, "sceneProblem": automation.scene}
}

// Runs a scene when the kind of network really changed, never against what the user chose since.
func networkIs(kind string) {
	automation.Lock()
	defer automation.Unlock()
	if kind == "" || kind == automation.network {
		if automation.timer != nil {
			automation.timer.Stop()
		}
		return
	}
	if automation.network == "" { // the start of the tunnel is not a change
		automation.network = kind
		return
	}
	if automation.timer != nil {
		automation.timer.Stop()
	}
	automation.timer = time.AfterFunc(3*time.Second, func() {
		automation.Lock()
		defer automation.Unlock()
		automation.network = kind
		var problems []string
		for _, s := range automation.Scenes {
			if s.Network != kind {
				continue
			}
			if mode, ok := tunnel.ModeMapping[s.Mode]; ok {
				tunnel.SetMode(mode)
			}
			if s.Group != "" && s.Node != "" {
				if err := selectNode(s.Group, s.Node); err != nil {
					problems = append(problems, err.Error())
				}
			}
			log.Infoln("[Scene] %s", kind)
		}
		automation.scene = strings.Join(problems, "; ")
	})
}
