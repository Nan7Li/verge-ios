//go:build !no_tailscale

package outbound

import (
	"context"
	"sort"
)

// VergeStatus starts the node if needed and says what the app shows about it.
func (t *Tailscale) VergeStatus(ctx context.Context) (map[string]any, error) {
	if err := t.ensureStarted(ctx); err != nil {
		return nil, err
	}
	client, err := t.server.LocalClient()
	if err != nil {
		return nil, err
	}
	status, err := client.Status(ctx)
	if err != nil {
		return nil, err
	}
	type device struct {
		Name   string   `json:"name"`
		IPs    []string `json:"ips"`
		Online bool     `json:"online"`
		Exit   bool     `json:"exit"`
	}
	devices := []device{}
	for _, peer := range status.Peer {
		d := device{Name: peer.HostName, Online: peer.Online, Exit: peer.ExitNodeOption, IPs: []string{}}
		for _, ip := range peer.TailscaleIPs {
			d.IPs = append(d.IPs, ip.String())
		}
		devices = append(devices, d)
	}
	sort.Slice(devices, func(a, b int) bool { return devices[a].Name < devices[b].Name })
	ips := []string{}
	for _, ip := range status.TailscaleIPs {
		ips = append(ips, ip.String())
	}
	return map[string]any{"state": status.BackendState, "login": status.AuthURL, "ips": ips, "devices": devices}, nil
}
