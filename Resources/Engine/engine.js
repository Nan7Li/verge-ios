// Turns a subscription into the configuration that is sent to the core. Runs in JavaScriptCore, without
// network or files. The operations follow apps/verge/src/config/pipeline/compile.rs of zzzgydi/verge (GPL-3.0-or-later).
'use strict'
var engine = (() => {
  // A number is read as a number only if writing it back gives the same text, so a password like
  // 1e5 or 0123 stays what it was.
  const same = t => t !== null && /^-?(0|[1-9]\d*)(\.\d+)?$/.test(t) && String(Number(t)) === t
  const scalar = (name, test, make, is, write) => new jsyaml.Type('tag:yaml.org,2002:' + name, { kind: 'scalar', resolve: test, construct: make, predicate: is, represent: write })
  const implicit = [
    scalar('null', t => t === null || /^(~|null|Null|NULL|)$/.test(t), () => null, v => v === null, () => 'null'),
    scalar('bool', t => t !== null && /^(true|True|TRUE|false|False|FALSE)$/.test(t), t => /^t/i.test(t), v => typeof v === 'boolean', String),
    scalar('float', same, Number, v => typeof v === 'number', String),
    new jsyaml.Type('tag:yaml.org,2002:merge', { kind: 'scalar', resolve: t => t === '<<' || t === null }),
  ]
  const schema = jsyaml.FAILSAFE_SCHEMA.extend({ implicit })
  // The writer puts quotes around every text that a type claims. This one claims all texts
  // that the core's own parser could take for something else.
  const risky = /^(y|n|yes|no|on|off|[-+.]?[\d.][\d_.,:+\-eExXa-fA-FoO]*|[-+]?\.(inf|nan))$/i
  const writer = jsyaml.FAILSAFE_SCHEMA.extend({ implicit: [...implicit, scalar('risky', t => t !== null && risky.test(t), t => t, () => false)] })
  const isMap = v => v !== null && typeof v === 'object' && !Array.isArray(v)
  const fail = message => { throw new Error(message) }

  const load = text => jsyaml.load(text.replace(/^\uFEFF/, ''), { schema })
  function loadConfig(text) {
    const value = load(text)
    if (!isMap(value)) fail('not-a-configuration')
    return value
  }
  // JSON is valid YAML and leaves no doubt about types; it is what the core receives.
  const payload = config => JSON.stringify(config)
  const dump = config => jsyaml.dump(config, { schema: writer, lineWidth: -1, noRefs: true })

  // MARK: Rules

  function tokens(rule) {
    const out = []; let depth = 0, start = 0
    for (let i = 0; i < rule.length; i++) {
      if (rule[i] === '(') depth++
      else if (rule[i] === ')') depth = Math.max(0, depth - 1)
      else if (rule[i] === ',' && !depth) { out.push(rule.slice(start, i)); start = i + 1 }
    }
    return out.concat(rule.slice(start))
  }
  const isMatch = rule => typeof rule === 'string' && rule.split(',')[0].trim().toUpperCase() === 'MATCH'
  const noCase = ['DOMAIN', 'DOMAIN-SUFFIX', 'DOMAIN-KEYWORD', 'IP-CIDR', 'IP-CIDR6', 'SRC-IP-CIDR', 'GEOIP', 'GEOSITE']
  function ruleKey(rule) {
    if (typeof rule !== 'string') return rule
    const parts = tokens(rule).map(t => t.trim()), kind = parts[0].toUpperCase()
    return [kind, ...parts.slice(1).map((t, i) => (i === 0 && noCase.includes(kind)) || i >= 2 || (i >= 1 && /^(MATCH|FINAL)$/.test(kind)) ? t.toLowerCase() : t)].join(',')
  }
  function list(root, key) {
    if (root[key] === undefined || root[key] === null) return []
    return Array.isArray(root[key]) ? root[key] : fail(`'${key}' must be a list`)
  }
  function ruleList(value, name) {
    if (value === null || value === undefined) return []
    if (!Array.isArray(value)) fail(`'${name}' must be a list of rules`)
    for (const rule of value) if (typeof rule !== 'string' || !/^[^,]+,.+$/.test(rule)) fail(`'${name}': ${JSON.stringify(rule)}`)
    return value
  }
  function prependRules(root, rules) {
    if (!rules.length) return
    const seen = new Set(), merged = []
    for (const rule of [...rules, ...list(root, 'rules')]) { const key = ruleKey(rule); if (!seen.has(key)) { seen.add(key); merged.push(rule) } }
    root.rules = merged
  }
  function appendRules(root, rules) {
    if (!rules.length) return
    const now = list(root, 'rules').slice(), at = now.findIndex(isMatch), incoming = rules.findIndex(isMatch)
    if (at >= 0 && at !== now.length - 1) fail('append-rules: MATCH is not the last rule')
    if (incoming >= 0 && (at >= 0 || incoming !== rules.length - 1)) fail('append-rules: there can be only one MATCH, at the end')
    const seen = new Set(now.map(ruleKey))
    const fresh = rules.filter(r => !seen.has(ruleKey(r)) && seen.add(ruleKey(r)))
    now.splice(at < 0 ? now.length : at, 0, ...fresh)
    root.rules = now
  }
  function removeRules(root, op) {
    const exact = new Set(ruleList(op.rules, 'rules').map(ruleKey)), parts = op.contains || []
    if (!exact.size && !parts.length) fail('remove-rules needs rules or contains')
    if (!root.rules) return
    root.rules = list(root, 'rules').filter(rule => {
      if (typeof rule !== 'string' || !(exact.has(ruleKey(rule)) || parts.some(p => rule.includes(p)))) return true
      if (isMatch(rule) && op['allow-remove-match'] !== true) fail('remove-rules: MATCH needs allow-remove-match: true')
      return false
    })
  }

  // MARK: Merge

  function merge(base, patch, key) {
    if (isMap(base) && isMap(patch)) {
      for (const k of Object.keys(patch)) base[k] = Object.hasOwn(base, k) ? merge(base[k], patch[k], key) : patch[k]
      return base
    }
    if (Array.isArray(base) && Array.isArray(patch)) {
      for (const item of patch) {
        const at = isMap(item) && typeof item.name === 'string' ? base.findIndex(b => isMap(b) && b.name === item.name) : -1
        if (at < 0) base.push(item); else base[at] = merge(base[at], item, key)
      }
      return base
    }
    if ((base !== null && typeof base === 'object') || (patch !== null && typeof patch === 'object')) fail(`'${key}' has a different type here`)
    return patch
  }
  const reserved = ['external-controller', 'external-controller-unix', 'external-controller-pipe', 'external-controller-tls', 'secret', 'mitm', 'mesh']
  function rawYaml(root, patch) {
    if (patch === null || patch === undefined) return
    if (!isMap(patch)) fail('the override must be a mapping')
    const later = []
    for (const [key, value] of Object.entries(patch)) {
      if (reserved.includes(key)) fail(`'${key}' cannot be changed here`)
      if (key === 'rules' || key === 'prepend-rules') later.push(() => prependRules(root, ruleList(value, key)))
      else if (key === 'append-rules') later.push(() => appendRules(root, ruleList(value, key)))
      else if (/^(prepend|append)-(proxies|proxy-groups)$/.test(key)) {
        const target = key.replace(/^(prepend|append)-/, ''), items = value === null ? [] : Array.isArray(value) ? value : fail(`'${key}' must be a list`)
        later.push(() => { root[target] = key[0] === 'p' ? [...items, ...list(root, target)] : [...list(root, target), ...items] })
      } else root[key] = isMap(value) && Object.hasOwn(root, key) ? merge(root[key], value, key) : value
    }
    later.forEach(run => run())
  }

  // MARK: Groups and nodes

  const named = (items, name) => items.find(i => isMap(i) && i.name === name)
  const dynamic = g => ['use'].some(k => Array.isArray(g[k]) && g[k].length) || ['include-all', 'include-all-proxies', 'include-all-providers'].some(k => g[k] === true)
  const healthTypes = ['url-test', 'fallback', 'load-balance', 'smart']
  function upsertGroup(root, op) {
    if (!['select', 'relay', ...healthTypes].includes(op.type)) fail(`unknown group type '${op.type}'`)
    const groups = list(root, 'proxy-groups')
    let group = named(groups, op.group)
    if (!group) groups.push(group = { name: op.group })
    if (!healthTypes.includes(op.type)) for (const k of ['url', 'interval', 'lazy', 'timeout', 'max-failed-times', 'expected-status']) delete group[k]
    if (op.type !== 'url-test') delete group.tolerance
    if (op.type !== 'load-balance') delete group.strategy
    if (op.type !== 'smart') for (const k of ['uselightgbm', 'collectdata', 'policy-priority', 'sample-rate', 'prefer-asn']) delete group[k]
    group.type = op.type
    for (const [from, to] of [['proxies', 'proxies'], ['use', 'use'], ['include-regex', 'filter'], ['exclude-regex', 'exclude-filter'], ['url', 'url'], ['interval', 'interval']]) {
      if (op[from] === undefined) continue
      if (op[from] === null || op[from].length === 0) delete group[to]; else group[to] = op[from]
    }
    if (!(group.proxies || []).length && !dynamic(group)) fail(`group '${op.group}' would be empty`)
    root['proxy-groups'] = groups
  }
  // The core accepts a leading (?i), which JavaScript writes as a flag.
  const regex = p => /^\(\?i\)/.test(p) ? new RegExp(p.slice(4), 'iu') : new RegExp(p, 'u')
  function filterGroup(root, op, missing) {
    const group = named(list(root, 'proxy-groups'), op.group)
    if (!group) return missing(`group '${op.group}' not found`)
    let members = (group.proxies || []).slice()
    if (op['include-regex']) { const r = regex(op['include-regex']); members = members.filter(m => r.test(m)) }
    if (op['exclude-regex']) { const r = regex(op['exclude-regex']); members = members.filter(m => !r.test(m)) }
    if (op.remove) members = members.filter(m => !op.remove.includes(m))
    for (const name of op.add || []) if (!members.includes(name)) members.push(name)
    if (members.length) group.proxies = members
    else if (dynamic(group)) delete group.proxies
    else fail(`group '${op.group}' would be empty`)
  }
  const builtIn = ['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE', 'GLOBAL']
  const exists = (root, name) => builtIn.includes(name) || !!named(list(root, 'proxies'), name) || !!named(list(root, 'proxy-groups'), name)
  const autoName = p => `${String(p.type || 'PROXY').toUpperCase()} · ${p.server || 'unknown'}${p.port === undefined ? '' : ':' + p.port}`
  function proxyNode(root, op, missing) {
    const target = op.target || {}, proxies = list(root, 'proxies')
    let node
    if (target.proxy !== undefined) {
      const found = named(proxies, target.proxy)
      if (!found) return missing(`proxy '${target.proxy}' not found`)
      node = op.alias && op.alias !== target.proxy ? { ...found, name: op.alias } : found
    } else if (target.uri !== undefined || target.inline !== undefined) {
      node = target.uri !== undefined ? parseLink(target.uri) : { ...target.inline }
      node.name = op.alias || node.name || autoName(node)
    } else fail("proxy-node: 'node-id' belongs to the desktop node pool; use uri, inline or proxy here")
    if (op.dialer) {
      if (!exists(root, op.dialer)) return missing(`dialer '${op.dialer}' not found`)
      if (op.dialer === node.name) fail('a proxy cannot dial through itself')
      node['dialer-proxy'] = op.dialer
    }
    const at = proxies.findIndex(p => p.name === node.name)
    if (at < 0) proxies.push(node); else proxies[at] = node
    root.proxies = proxies
    for (const name of op.groups || []) {
      const group = named(list(root, 'proxy-groups'), name)
      if (!group) { missing(`group '${name}' not found`); continue }
      if (group['include-all'] === true || group['include-all-proxies'] === true) continue
      group.proxies = (group.proxies || []).filter(m => m !== node.name)
      op.position === 'append' ? group.proxies.push(node.name) : group.proxies.unshift(node.name)
    }
  }
  function chainProvider(root, op, missing) {
    const provider = (root['proxy-providers'] || {})[op.provider]
    if (!provider) return missing(`provider '${op.provider}' not found`)
    if (!op.dialer && !op['override-expr']) fail('chain-provider needs dialer or override-expr')
    provider.override = provider.override || {}
    if (op.dialer) { if (!exists(root, op.dialer)) return missing(`dialer '${op.dialer}' not found`); provider.override['dialer-proxy'] = op.dialer }
    if (op['override-expr']) provider.override['override-expr'] = op['override-expr']
  }

  // MARK: Scripts

  function plain(value, depth = 0) {
    if (depth > 64) fail('script: the result is nested too deeply')
    if (value === null || typeof value === 'string' || typeof value === 'boolean') return value
    if (typeof value === 'number') return Number.isFinite(value) ? value : fail('script: the result has a number that is not finite')
    if (Array.isArray(value)) return value.map(v => plain(v, depth + 1))
    if (typeof value !== 'object' || typeof value.then === 'function') return fail('script: main must return plain data')
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, v === undefined ? fail(`script: '${k}' is undefined`) : plain(v, depth + 1)]))
  }
  function script(code, config, context, log) {
    const write = (...a) => { if (log.length < 256) log.push(a.map(v => typeof v === 'string' ? v : JSON.stringify(v)).join(' ').slice(0, 2000)) }
    const console = { log: write, info: write, warn: write, error: write, debug: write }
    const main = new Function('console', 'engine', 'jsyaml', `${code}\n;return typeof main === 'function' ? main : null`)(console)
    if (!main) fail('script: define function main(config)')
    const result = plain(main(JSON.parse(JSON.stringify(config)), context.name, { profileId: context.id, apiVersion: 1 }))
    return isMap(result) ? result : fail('script: main must return the configuration')
  }

  // MARK: Compile

  function pipeline(root, text, context, log, warnings) {
    const layer = text && text.trim() ? load(text) : null
    if (!isMap(layer) || layer.version === undefined || !Array.isArray(layer.steps)) { rawYaml(root, layer); return root }
    if (layer.version !== 1) fail(`pipeline version ${layer.version} is not supported`)
    for (const step of layer.steps) {
      if (step.enabled === false) continue
      const op = step.with || {}
      const missing = message => { if (step['on-missing'] === 'warn') warnings.push(`${step.name || step.id}: ${message}`); else fail(message) }
      try {
        switch (step.op) {
          case 'raw-yaml': rawYaml(root, load(op.yaml || '')); break
          case 'prepend-rules': prependRules(root, ruleList(op.rules, 'rules')); break
          case 'append-rules': appendRules(root, ruleList(op.rules, 'rules')); break
          case 'remove-rules': removeRules(root, op); break
          case 'upsert-group': upsertGroup(root, op); break
          case 'filter-group': filterGroup(root, op, missing); break
          case 'proxy-node': proxyNode(root, op, missing); break
          case 'chain-provider': chainProvider(root, op, missing); break
          case 'js': root = script(op.code || fail("js: only 'code' works here"), root, context, log); break
          default: fail(`unknown operation '${step.op}'`)
        }
      } catch (error) { fail(`${step.name || step.id}: ${error.message}`) }
    }
    return root
  }

  // A chain such as A → B → A would make the core call itself for ever.
  function checkGraph(root) {
    const edges = new Map()
    for (const g of list(root, 'proxy-groups')) edges.set(g.name, [...(g.proxies || []), ...(g['dialer-proxy'] ? [g['dialer-proxy']] : [])])
    for (const p of list(root, 'proxies')) if (p['dialer-proxy']) edges.set(p.name, [p['dialer-proxy']])
    const state = new Map()
    const visit = (name, path) => {
      if (state.get(name) === 2 || !edges.has(name)) return
      if (state.get(name) === 1) fail(`loop: ${[...path.slice(path.indexOf(name)), name].join(' → ')}`)
      state.set(name, 1)
      for (const next of edges.get(name)) visit(next, [...path, name])
      state.set(name, 2)
    }
    for (const name of edges.keys()) visit(name, [])
  }

  // What the app itself adds, after the user's own overrides.
  function addSets(root, sets, warnings) {
    const rules = [], providers = root['rule-providers'] = root['rule-providers'] || {}
    for (const set of sets) {
      if (!exists(root, set.target)) { warnings.push(`rule set '${set.name}': '${set.target}' not found`); continue }
      const id = `verge-${set.id}`
      const payload = (set.payload || '').split('\n').map(line => line.trim()).filter(line => line && !line.startsWith('#'))
      if (!set.url && !payload.length) continue
      providers[id] = set.url
        ? { type: 'http', behavior: set.behavior, format: set.format, url: set.url, interval: 86400 }
        : { type: 'inline', behavior: set.behavior, payload }
      rules.push(`RULE-SET,${id},${set.target}${set.behavior === 'ipcidr' ? ',no-resolve' : ''}`)
    }
    prependRules(root, rules)
  }
  function addDNS(root, dns) {
    const old = isMap(root.dns) ? root.dns : {}
    // The names of the servers themselves need a server that is known by its address.
    root.dns = { ...old, enable: true, nameserver: dns.servers, 'default-nameserver': ['223.5.5.5', '1.1.1.1'], 'enhanced-mode': dns.realIP ? 'redir-host' : 'fake-ip' }
    for (const key of ['fallback', 'nameserver-policy', 'proxy-server-nameserver', 'direct-nameserver']) delete root.dns[key]
  }
  // The core itself sends the addresses and names of the network there.
  function addTailscale(root, t) {
    root.mesh = { tailscale: { enable: true, hostname: t.hostname || 'verge-iphone', 'state-dir': 'verge-tailscale', 'accept-routes': t.subnets.length > 0, ...(t.exitNode ? { 'exit-node': t.exitNode } : {}) } }
    prependRules(root, t.subnets.map(subnet => `${subnet.includes(':') ? 'IP-CIDR6' : 'IP-CIDR'},${subnet},TAILSCALE,no-resolve`))
  }
  function addExtra(root, x, warnings) {
    if (x.sniff) root.sniffer = { ...(isMap(root.sniffer) ? root.sniffer : {}), enable: true, sniff: { HTTP: { ports: [80, '8080-8880'] }, TLS: { ports: [443, 8443] }, QUIC: { ports: [443, 8443] } } }
    if (x.blockQUIC) prependRules(root, ['AND,((NETWORK,UDP),(DST-PORT,443)),REJECT'])
    if (x.realIP.length) {
      const dns = isMap(root.dns) ? root.dns : {}
      if (dns['fake-ip-filter-mode'] && dns['fake-ip-filter-mode'] !== 'blacklist') warnings.push('the list of names with real addresses does not work with the fake-ip-filter-mode of this configuration')
      else root.dns = { ...dns, 'fake-ip-filter': [...x.realIP, ...list(dns, 'fake-ip-filter')] }
    }
    for (const line of x.hosts) {
      const [name, ...values] = line.trim().split(/[\s,=]+/).filter(Boolean)
      if (!name || !values.length) fail(`'${line}' needs a name and an address`)
      root.hosts = { ...(isMap(root.hosts) ? root.hosts : {}), [name]: values.length > 1 ? values : values[0] }
    }
  }
  function addMitm(root, m) {
    const modules = (m.modules || []).filter(x => x.on), names = new Set()
    const last = [...list(root, 'rules')].reverse().find(r => /^MATCH,/i.test(r)), target = last && last.split(',')[1].trim()
    root.mitm = {
      enable: true, 'decrypt-tls': true, 'auto-quic-block': m.blockQUIC,
      // The first entry that matches decides.
      hostname: m.all ? [...m.hosts.map(h => '-' + h), '*'] : m.hosts,
      modules: modules.map(x => { let name = x.name; for (let i = 2; names.has(name); i++) name = `${x.name} ${i}`; names.add(name); return { name, text: x.text, enabled: true, arguments: x.arguments || {} } }),
      // Modules call the proxy of their app by this name.
      ...(target ? { 'module-policy': { PROXY: target, Proxy: target } } : {}),
    }
  }

  /** input: { source, name, id, pipelines: [text], scripts: [text], pins: [rule], sets, dns, tailscale, mitm, extra, keep: {key: value} } */
  function compile(input) {
    const log = [], warnings = [], context = { name: input.name, id: input.id }
    let root = loadConfig(input.source)
    for (const text of input.pipelines || []) root = pipeline(root, text, context, log, warnings)
    for (const code of input.scripts || []) if (code.trim()) root = script(code, root, context, log)
    for (const key of reserved) delete root[key]
    addSets(root, input.sets || [], warnings)
    if (input.dns) addDNS(root, input.dns)
    if (input.tailscale) addTailscale(root, input.tailscale)
    if (input.extra) addExtra(root, input.extra, warnings)
    prependRules(root, ruleList(input.pins || [], 'pins'))
    // How the core can be reached is not up to a subscription: it keeps what it has now.
    if (input.mitm && input.mitm.on) addMitm(root, input.mitm)
    for (const [key, value] of Object.entries(input.keep || {})) if (value === null) delete root[key]; else root[key] = value
    checkGraph(root)
    return { payload: payload(root), yaml: dump(root), log, warnings, ...count(root) }
  }
  const count = root => ({ nodes: list(root, 'proxies').length, providers: Object.keys(root['proxy-providers'] || {}).length, groups: list(root, 'proxy-groups').length, rules: list(root, 'rules').length })

  // MARK: Links

  function utf8(base64) {
    const text = base64.replace(/[\s=]/g, '').replace(/-/g, '+').replace(/_/g, '/')
    if (!text || /[^A-Za-z0-9+/]/.test(text)) return null
    const bytes = [], digits = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
    let bits = 0, size = 0
    for (const c of text) { bits = (bits << 6 | digits.indexOf(c)) & 0xffffff; size += 6; if (size >= 8) { size -= 8; bytes.push(bits >> size & 255) } }
    try { return decodeURIComponent(bytes.map(b => '%' + b.toString(16).padStart(2, '0')).join('')) } catch { return null }
  }
  const decode = t => { try { return decodeURIComponent(t) } catch { return t } }
  function address(text) {
    const m = /^(\[[0-9a-fA-F:.]+\]|[^:\/\s]+):(\d{1,5})\/?$/.exec(text)
    if (!m || +m[2] < 1 || +m[2] > 65535) fail('the link has no valid server and port')
    return { server: m[1].replace(/^\[|\]$/g, ''), port: +m[2] }
  }
  function parseLink(link) {
    link = link.trim()
    const head = /^([a-z0-9+.-]+):\/\/(.*)$/i.exec(link) || fail('not a node link')
    const scheme = head[1].toLowerCase(); let rest = head[2], name = ''
    const hash = rest.indexOf('#'); if (hash >= 0) { name = decode(rest.slice(hash + 1)).trim(); rest = rest.slice(0, hash) }
    if (scheme === 'vmess') {
      const v = JSON.parse(utf8(rest) || fail('the vmess link cannot be read'))
      const p = { name: v.ps || name, type: 'vmess', ...address(`${v.add}:${v.port}`), uuid: v.id, alterId: +v.aid || 0, cipher: v.scy || 'auto', udp: true }
      if (v.tls === 'tls') { p.tls = true; if (v.sni || v.host) p.servername = v.sni || v.host; if (v.fp) p['client-fingerprint'] = v.fp; if (v.alpn) p.alpn = v.alpn.split(',') }
      transport(p, v.net, { path: v.path, host: v.host, serviceName: v.path })
      p.name = p.name || autoName(p); return p
    }
    const mark = rest.indexOf('?'), q = {}
    if (mark >= 0) { for (const pair of rest.slice(mark + 1).split('&')) if (pair) { const i = pair.indexOf('='); q[decode(i < 0 ? pair : pair.slice(0, i))] = i < 0 ? '' : decode(pair.slice(i + 1)) } rest = rest.slice(0, mark) }
    if (scheme === 'ss' && !rest.includes('@')) rest = utf8(rest) || fail('the ss link cannot be read')
    const at = rest.lastIndexOf('@'), user = at < 0 ? '' : rest.slice(0, at), p = { name, type: scheme, ...address(rest.slice(at + 1)), udp: true }
    const yes = v => v === '1' || v === 'true'
    const need = v => v || fail('the link has no password or ID')
    const security = () => {
      const sni = q.sni || q.peer; if (sni) p[scheme === 'vless' ? 'servername' : 'sni'] = sni
      if (q.fp) p['client-fingerprint'] = q.fp
      if (q.alpn) p.alpn = q.alpn.split(',')
      if (yes(q.allowInsecure) || yes(q.insecure)) p['skip-cert-verify'] = true
      if (q.security === 'reality' || q.pbk) p['reality-opts'] = { 'public-key': need(q.pbk), ...(q.sid ? { 'short-id': q.sid } : {}) }
    }
    switch (scheme) {
      case 'ss': {
        const pair = (user.includes(':') ? decode(user) : utf8(decode(user))) || fail('the ss link cannot be read'), i = pair.indexOf(':')
        if (i < 1) fail('the ss link cannot be read')
        p.cipher = pair.slice(0, i); p.password = pair.slice(i + 1)
        if (q.plugin) {
          const [plugin, ...options] = q.plugin.split(';'), o = Object.fromEntries(options.map(x => x.includes('=') ? [x.slice(0, x.indexOf('=')), x.slice(x.indexOf('=') + 1)] : [x, true]))
          if (/obfs/.test(plugin)) { p.plugin = 'obfs'; p['plugin-opts'] = { mode: o.obfs || 'http', ...(o['obfs-host'] ? { host: o['obfs-host'] } : {}) } }
          else if (plugin === 'v2ray-plugin') { p.plugin = plugin; p['plugin-opts'] = { mode: o.mode || 'websocket', ...(o.tls ? { tls: true } : {}), ...(o.host ? { host: o.host } : {}), ...(o.path ? { path: o.path } : {}) } }
          else fail(`the ss plugin '${plugin}' is not supported`)
        }
        break
      }
      case 'vless':
        p.uuid = need(decode(user)); if (q.flow) p.flow = q.flow
        if (q.encryption && q.encryption !== 'none') p.encryption = q.encryption
        if (['tls', 'reality'].includes(q.security)) { p.tls = true; security() }
        transport(p, q.type, q); break
      case 'trojan': p.password = need(decode(user)); security(); transport(p, q.type, q); break
      case 'hysteria2': case 'hy2':
        p.type = 'hysteria2'; p.password = need(decode(user)); security()
        if (q.obfs) { p.obfs = q.obfs; p['obfs-password'] = q['obfs-password'] || '' }
        if (q.mport) p.ports = q.mport
        break
      case 'socks5': case 'socks': {
        p.type = 'socks5'
        if (user) { const pair = user.includes(':') ? user : utf8(user) || user, i = pair.indexOf(':'); p.username = decode(i < 0 ? pair : pair.slice(0, i)); if (i >= 0) p.password = decode(pair.slice(i + 1)) }
        break
      }
      default: fail(`'${scheme}' links are not supported`)
    }
    p.name = p.name || autoName(p)
    return p
  }
  function transport(p, kind, q) {
    if (!kind || kind === 'tcp' || kind === 'raw') return
    if (kind === 'ws' || kind === 'httpupgrade') { p.network = 'ws'; p['ws-opts'] = { path: q.path || '/', ...(q.host ? { headers: { Host: q.host } } : {}), ...(kind === 'httpupgrade' ? { 'v2ray-http-upgrade': true } : {}) } }
    else if (kind === 'grpc') { p.network = 'grpc'; p['grpc-opts'] = { 'grpc-service-name': q.serviceName || '' } }
    else if (kind === 'h2' || kind === 'http') { p.network = 'h2'; p['h2-opts'] = { path: q.path || '/', ...(q.host ? { host: q.host.split(',') } : {}) } }
    else if (kind === 'xhttp') { p.network = 'xhttp'; p['xhttp-opts'] = { path: q.path || '/', ...(q.host ? { host: q.host } : {}), ...(q.mode ? { mode: q.mode } : {}) } }
    else fail(`the transport '${kind}' is not supported`)
  }

  /** Accepts a full configuration, a list of nodes, or node links (also in base64). Returns a configuration as text. */
  function importText(text) {
    text = text.replace(/^\uFEFF/, '').trim()
    if (!text) fail('not-a-configuration')
    const isLinks = t => /^[a-z0-9+.-]+:\/\/\S/i.test(t)
    let links = isLinks(text) ? text : null
    if (!links) { const decoded = /^[\w+\/=\s-]+$/.test(text) ? utf8(text) : null; if (decoded && isLinks(decoded.trim())) links = decoded }
    let proxies, skipped = 0
    if (links) {
      proxies = []
      for (const line of links.split(/\r?\n/).map(l => l.trim()).filter(Boolean)) { try { proxies.push(parseLink(line)) } catch (e) { skipped++; if (links.trim() === line) throw e } }
      if (!proxies.length) fail('none of the links can be used')
    } else {
      const value = load(text)
      if (Array.isArray(value) && value.every(p => isMap(p) && p.type && p.server)) proxies = value
      else if (!isMap(value)) fail('not-a-configuration')
      else if (value['proxy-groups'] || value.rules || value['proxy-providers']) return { text, skipped, ...count(value) }
      else if (Array.isArray(value.proxies)) proxies = value.proxies
      else fail('not-a-configuration')
    }
    unique(proxies)
    const config = simpleConfig(proxies, 'china')
    return { text: dump(config), skipped, ...count(config) }
  }

  function unique(proxies) {
    const used = new Set(builtIn.concat('Proxy', 'Auto'))
    for (const p of proxies) { const base = p.name || autoName(p); let n = 2; p.name = base; while (used.has(p.name)) p.name = `${base} ${n++}`; used.add(p.name) }
  }
  function simpleConfig(proxies, rules) {
    const names = proxies.map(p => p.name)
    return {
      proxies,
      'proxy-groups': [
        { name: 'Proxy', type: 'select', proxies: ['Auto', ...names, 'DIRECT'] },
        { name: 'Auto', type: 'url-test', proxies: names, url: 'https://www.gstatic.com/generate_204', interval: 300 },
      ],
      rules: ['GEOIP,private,DIRECT,no-resolve', ...(rules === 'china' ? ['GEOSITE,cn,DIRECT', 'GEOIP,CN,DIRECT'] : []), 'MATCH,Proxy'],
    }
  }

  // MARK: Node pool

  /** The static nodes of a configuration, a list of nodes or links. Nodes of providers are only known to the core. */
  function nodes(text) {
    const value = load(importText(text).text)
    return { nodes: (value.proxies || []).filter(p => isMap(p) && p.name && p.type).map(p => ({
      name: String(p.name), type: String(p.type), address: p.server === undefined ? '' : p.port === undefined ? String(p.server) : `${p.server}:${p.port}`, definition: JSON.stringify(p) })) }
  }
  /** input: { items: [{ definition, name, dialer: index or null }], rules: 'china' | 'all' } */
  function compose(input) {
    if (!input.items.length) fail('choose at least one node')
    const proxies = input.items.map(item => { const p = JSON.parse(item.definition); p.name = item.name; delete p['dialer-proxy']; return p })
    unique(proxies)
    input.items.forEach((item, at) => { if (typeof item.dialer === 'number') proxies[at]['dialer-proxy'] = (proxies[item.dialer] || fail('the relay is missing')).name })
    const config = simpleConfig(proxies, input.rules)
    checkGraph(config)
    return { text: dump(config), skipped: 0, ...count(config) }
  }

  // Swift calls these with JSON text and gets JSON text back; an error becomes { error }.
  const bridge = f => input => { try { return JSON.stringify(f(JSON.parse(input))) } catch (e) { return JSON.stringify({ error: String(e && e.message || e).slice(0, 600) }) } }
  return { compile: bridge(compile), importText: bridge(i => importText(i.text)), nodes: bridge(i => nodes(i.text)), compose: bridge(compose), raw: { compile, importText, parseLink, load, dump } }
})()
if (typeof module !== 'undefined') module.exports = engine
