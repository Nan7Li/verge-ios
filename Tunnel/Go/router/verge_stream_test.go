package router_test

import (
	"os"
	"testing"

	"github.com/metacubex/mihomo/component/geodata/memconservative"
	"github.com/metacubex/mihomo/component/geodata/router"

	"google.golang.org/protobuf/proto"
)

// The compact matcher must answer exactly as the original one, for the lists that the app ships.
func TestVergeMatcher(t *testing.T) {
	file := os.Getenv("GEOSITE")
	var names []string
	lists := map[string]*router.GeoSite{}
	raw := map[string][]byte{}
	for _, name := range []string{"cn", "geolocation-!cn", "category-ads-all", "private", "google", "apple"} {
		data, err := memconservative.Decode(file, name)
		if err != nil {
			t.Fatal(err)
		}
		var site router.GeoSite
		if err := proto.Unmarshal(data, &site); err != nil {
			t.Fatal(err)
		}
		lists[name], raw[name] = &site, data
		for i, domain := range site.Domain {
			if i%5 == 0 {
				names = append(names, domain.Value, "www."+domain.Value, "x"+domain.Value)
			}
		}
	}
	for name, site := range lists {
		old, err := router.NewSuccinctMatcherGroup(site.Domain)
		if err != nil {
			t.Fatal(err)
		}
		next, err := router.NewVergeMatcher(raw[name])
		if err != nil {
			t.Fatal(err)
		}
		hits := 0
		for _, domain := range names {
			a := old.ApplyDomain(domain)
			if a != next.ApplyDomain(domain) {
				t.Fatalf("%s: %s is %v in the original", name, domain, a)
			}
			if a {
				hits++
			}
		}
		if old.Count() != next.Count() || hits == 0 {
			t.Fatalf("%s: %d and %d entries, %d hits", name, old.Count(), next.Count(), hits)
		}
		t.Logf("%s: %d entries, %d of %d names match", name, next.Count(), hits, len(names))
	}
	if _, err := router.NewVergeMatcher([]byte{0x12, 0x7f, 1}); err == nil {
		t.Fatal("a damaged list was accepted")
	}
}
