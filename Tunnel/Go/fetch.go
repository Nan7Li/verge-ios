package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"time"

	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

// fetch reads a small page through one node, for the network test: the app's own requests always follow the rules.
func fetch(ctx context.Context, via, url string) (map[string]any, error) {
	proxy := tunnel.Proxies()[via]
	if proxy == nil {
		return nil, errors.New("no node " + via)
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", "curl/8")
	transport := &http.Transport{DisableKeepAlives: true, DialContext: func(ctx context.Context, _, address string) (net.Conn, error) {
		host, text, err := net.SplitHostPort(address)
		if err != nil {
			return nil, err
		}
		port, err := strconv.ParseUint(text, 10, 16)
		if err != nil {
			return nil, err
		}
		return proxy.DialContext(ctx, &constant.Metadata{NetWork: constant.TCP, Host: host, DstPort: uint16(port)})
	}}
	start := time.Now()
	response, err := (&http.Client{Transport: transport}).Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, 64<<10))
	if err != nil {
		return nil, err
	}
	return map[string]any{"status": response.StatusCode, "ms": time.Since(start).Milliseconds(), "body": string(body)}, nil
}

func tailscaleStatus(ctx context.Context) (map[string]any, error) {
	proxy := tunnel.Proxies()["Verge-Tailscale"]
	if proxy == nil {
		return nil, errors.New("Tailscale is not part of the configuration")
	}
	node, ok := outbound.VergeUnwrap(proxy.Adapter()).(interface {
		VergeStatus(context.Context) (map[string]any, error)
	})
	if !ok {
		return nil, fmt.Errorf("this core was built without Tailscale")
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	return node.VergeStatus(ctx)
}
