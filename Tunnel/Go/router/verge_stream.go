package router

import (
	"errors"

	"github.com/metacubex/mihomo/component/geodata/strmatcher"
	"github.com/metacubex/mihomo/component/trie"

	"google.golang.org/protobuf/encoding/protowire"
)

// How many domains go into one compact set. Building a set takes many times its final size, so a long list becomes several.
const vergeChunk = 16384

type vergeMatcher struct {
	sets   []*trie.DomainSet
	others []strmatcher.Matcher
	count  int
}

// NewVergeMatcher does what NewSuccinctMatcherGroup does, straight from the bytes of a GeoSite message and without
// an object for every domain: the list for China has more than 100 000.
func NewVergeMatcher(site []byte) (DomainMatcher, error) {
	m := &vergeMatcher{}
	var builder trie.DomainSetBuilder
	pending := 0
	flush := func() {
		if set := builder.Build(); set != nil {
			m.sets = append(m.sets, set)
		}
		pending = 0
	}
	err := vergeFields(site, func(number protowire.Number, _ uint64, domain []byte) error {
		if number != 2 {
			return nil
		}
		kind, value := Domain_Plain, ""
		if err := vergeFields(domain, func(number protowire.Number, n uint64, data []byte) error {
			switch number {
			case 1:
				kind = Domain_Type(n)
			case 2:
				value = string(data)
			}
			return nil
		}); err != nil {
			return err
		}
		m.count++
		switch kind {
		case Domain_Plain, Domain_Regex:
			matcher, err := matcherTypeMap[kind].New(value)
			if err != nil {
				return err
			}
			m.others = append(m.others, matcher)
			return nil
		case Domain_Domain:
			value = "+." + value
		case Domain_Full:
		default:
			return nil
		}
		if err := builder.Insert(value); err != nil {
			return err
		}
		if pending++; pending == vergeChunk {
			flush()
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	flush()
	return m, nil
}

func vergeFields(data []byte, each func(number protowire.Number, n uint64, bytes []byte) error) error {
	for len(data) > 0 {
		number, kind, size := protowire.ConsumeTag(data)
		if size < 0 {
			return errors.New("the site list is damaged")
		}
		data = data[size:]
		var n uint64
		var value []byte
		switch kind {
		case protowire.VarintType:
			n, size = protowire.ConsumeVarint(data)
		case protowire.BytesType:
			value, size = protowire.ConsumeBytes(data)
		default:
			size = protowire.ConsumeFieldValue(number, kind, data)
		}
		if size < 0 {
			return errors.New("the site list is damaged")
		}
		data = data[size:]
		if err := each(number, n, value); err != nil {
			return err
		}
	}
	return nil
}

func (m *vergeMatcher) ApplyDomain(domain string) bool {
	for _, set := range m.sets {
		if set.Has(domain) {
			return true
		}
	}
	for _, matcher := range m.others {
		if matcher.Match(domain) {
			return true
		}
	}
	return false
}

func (m *vergeMatcher) Count() int { return m.count }
