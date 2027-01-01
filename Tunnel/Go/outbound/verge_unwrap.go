package outbound

// VergeUnwrap returns the node itself: the core puts every node into a wrapper that closes it.
func VergeUnwrap(adapter ProxyAdapter) ProxyAdapter {
	if wrapper, ok := adapter.(*autoCloseProxyAdapter); ok {
		return wrapper.ProxyAdapter
	}
	return adapter
}
