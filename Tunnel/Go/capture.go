// Capture: zzzgydi/verge-tap (MIT) inside the extension. tools/core.sh copies its source next to this file.
// It runs only while the app asked for it and is never part of the saved configuration.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/verge/tap"
)

type captureOptions struct {
	// All takes every HTTPS connection except Hosts, otherwise only Hosts are taken.
	All   bool     `json:"all"`
	Hosts []string `json:"hosts"`
	// QUIC cannot be read. Without it, apps fall back to TCP.
	BlockQUIC bool `json:"blockQUIC"`
}

type capturing struct {
	captureOptions
	stop         context.CancelFunc
	done         chan error
	proxy, api   string
	token        string
	back         int
	password     string
	certificates net.Listener
}

var capture *capturing

const tapName, returnName = "Verge-Tap", "verge-tap-return"

var hostPattern = regexp.MustCompile(`^(\*\.|\+\.|\.)?[\p{L}\p{N}_-]+(\.[\p{L}\p{N}_-]+)*$`)

func hostRule(host string) (string, error) {
	host = strings.ToLower(strings.TrimSpace(host))
	if ip, err := netip.ParseAddr(host); err == nil {
		if ip.Is4() {
			return fmt.Sprintf("(IP-CIDR,%s/32,no-resolve)", ip), nil
		}
		return fmt.Sprintf("(IP-CIDR6,%s/128,no-resolve)", ip), nil
	}
	if !hostPattern.MatchString(host) {
		return "", fmt.Errorf("invalid host %q", host)
	}
	for _, prefix := range []string{"*.", "+.", "."} {
		if name, ok := strings.CutPrefix(host, prefix); ok {
			return "(DOMAIN-SUFFIX," + name + ")", nil
		}
	}
	return "(DOMAIN," + host + ")", nil
}

func (o captureOptions) rules() ([]string, error) {
	var hosts []string
	for _, host := range o.Hosts {
		rule, err := hostRule(host)
		if err != nil {
			return nil, err
		}
		hosts = append(hosts, rule)
	}
	own := "(NOT,((IN-NAME," + returnName + ")))"
	remote := "(NOT,((IP-CIDR,127.0.0.0/8,no-resolve))),(NOT,((IP-CIDR6,::1/128,no-resolve)))"
	var quic, tcp []string
	if o.All {
		for _, host := range hosts {
			remote += ",(NOT,(" + host + "))"
		}
		quic = []string{fmt.Sprintf("AND,(%s,(NETWORK,udp),(DST-PORT,443),%s),REJECT", own, remote)}
		tcp = []string{fmt.Sprintf("AND,(%s,(NETWORK,tcp),(OR,((DST-PORT,443),(DST-PORT,8443))),%s),%s", own, remote, tapName)}
	} else {
		if len(hosts) == 0 {
			return nil, errors.New("no hosts to capture")
		}
		for _, host := range hosts {
			quic = append(quic, fmt.Sprintf("AND,(%s,(NETWORK,udp),(DST-PORT,443),%s),REJECT", own, host))
			tcp = append(tcp, fmt.Sprintf("AND,(%s,(NETWORK,tcp),%s,%s),%s", own, remote, host, tapName))
		}
	}
	if !o.BlockQUIC {
		quic = nil
	}
	return append(quic, tcp...), nil
}

func (c *capturing) inject(raw *config.RawConfig) error {
	rules, err := c.rules()
	if err != nil {
		return err
	}
	for _, proxy := range raw.Proxy {
		if proxy["name"] == tapName {
			return errors.New(tapName + " is already used in the profile")
		}
	}
	host, port, _ := net.SplitHostPort(c.proxy)
	raw.Proxy = append(raw.Proxy, map[string]any{"name": tapName, "type": "http", "server": host, "port": port})
	for _, group := range raw.ProxyGroup {
		if group["include-all"] == true || group["include-all-proxies"] == true {
			filter := "^" + tapName + "$"
			if old, ok := group["exclude-filter"].(string); ok && old != "" {
				filter += "`" + old
			}
			group["exclude-filter"] = filter
		}
	}
	raw.Listeners = []map[string]any{{"name": returnName, "type": "http", "listen": "127.0.0.1", "port": c.back,
		"users": []map[string]any{{"username": "tap", "password": c.password}}}}
	raw.Rule = append(rules, raw.Rule...)
	return nil
}

func startCapture(options captureOptions) error {
	if !loaded {
		return errors.New("no configuration is running")
	}
	if tunnel.Mode() != tunnel.Rule {
		return errors.New("capture needs rule mode")
	}
	if _, err := options.rules(); err != nil {
		return err
	}
	stopCapture()
	reserve, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	c := &capturing{captureOptions: options, done: make(chan error, 1), back: reserve.Addr().(*net.TCPAddr).Port, password: randomText()}
	_ = reserve.Close()
	var ctx context.Context
	ctx, c.stop = context.WithCancel(context.Background())
	reader, writer := io.Pipe()
	dir := filepath.Join(constant.Path.HomeDir(), "tap")
	go func() {
		err := tap.Run(ctx, tap.Config{Dir: dir, Upstream: fmt.Sprintf("http://tap:%s@127.0.0.1:%d", c.password, c.back), NoRuntimeFile: true, ReadyJSON: writer, Version: "ios"})
		_ = writer.CloseWithError(errors.Join(err, io.ErrUnexpectedEOF))
		c.done <- err
	}()
	var ready struct {
		Proxy string `json:"proxy_addr"`
		API   string `json:"api_addr"`
		Token string `json:"ui_token"`
		CA    string `json:"ca_cert_path"`
	}
	if err = json.NewDecoder(reader).Decode(&ready); err != nil {
		c.stop()
		return err
	}
	c.proxy, c.api, c.token = ready.Proxy, ready.API, ready.Token
	// Safari installs the certificate from here. It is the public half only.
	if c.certificates, err = net.Listen("tcp", "127.0.0.1:0"); err == nil {
		server := &http.Server{ReadHeaderTimeout: 5 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			data, err := os.ReadFile(ready.CA)
			if r.URL.Path != "/verge.crt" || err != nil {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Content-Type", "application/x-x509-ca-cert")
			_, _ = w.Write(data)
		})}
		go func() { _ = server.Serve(c.certificates) }()
	}
	capture = c
	if err == nil {
		err = reload()
	}
	if err != nil {
		stopCapture()
	}
	return err
}

func stopCapture() {
	c := capture
	if c == nil {
		return
	}
	capture = nil
	// First the rules go, so that nothing is sent to a proxy that is gone.
	_ = reload()
	if c.certificates != nil {
		_ = c.certificates.Close()
	}
	c.stop()
	select {
	case <-c.done:
	case <-time.After(8 * time.Second):
	}
}

func captureStatus() map[string]any {
	c := capture
	if c == nil {
		return map[string]any{"running": false}
	}
	return map[string]any{"running": true, "all": c.All, "hosts": c.Hosts, "blockQUIC": c.BlockQUIC, "api": c.api, "token": c.token, "certificate": "http://" + c.certificates.Addr().String() + "/verge.crt"}
}
