package tap

import (
	"bytes"
	"context"
	"io"
	"net"
	"net/http"
	"strings"
	"time"
)

// plain tells whether the client does not speak TLS. A core sends ordinary HTTP through CONNECT too.
func (c *bufferedConn) plain() bool {
	first := make([]byte, 1)
	_ = c.SetReadDeadline(time.Now().Add(10 * time.Second))
	_, err := io.ReadFull(c.reader, first)
	_ = c.SetReadDeadline(time.Time{})
	if err != nil {
		return false
	}
	c.reader = io.MultiReader(bytes.NewReader(first), c.reader)
	return first[0] != 0x16
}

func (p *Proxy) servePlain(r *http.Request, client net.Conn, target string) {
	host, _, _ := net.SplitHostPort(target)
	byAddress := net.ParseIP(host) != nil // the client looked the name up itself
	handler := http.HandlerFunc(func(w http.ResponseWriter, inner *http.Request) {
		if !p.enter() {
			http.Error(w, "proxy shutting down", http.StatusServiceUnavailable)
			return
		}
		defer p.workers.Done()
		supplied := inner.Host
		if _, _, err := net.SplitHostPort(supplied); err != nil {
			supplied = net.JoinHostPort(hostOnly(supplied), "80")
		}
		if !byAddress && !strings.EqualFold(supplied, target) || inner.Method == http.MethodConnect || inner.URL.IsAbs() {
			http.Error(w, "request does not match CONNECT authority", http.StatusMisdirectedRequest)
			return
		}
		p.forward(w, inner, target, "http", nil)
	})
	listener := &connListener{conn: client, done: make(chan struct{})}
	server := &http.Server{Handler: handler, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 90 * time.Second, MaxHeaderBytes: 64 << 10, BaseContext: func(net.Listener) context.Context { return r.Context() }}
	_ = server.Serve(listener)
}
