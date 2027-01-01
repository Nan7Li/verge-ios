import { readFileSync } from 'node:fs'
import vm from 'node:vm'
import test from 'node:test'
import assert from 'node:assert/strict'
// The same way the app loads it: two plain scripts in one context.
const box = vm.createContext({})
for (const f of ['js-yaml.min.js', 'engine.js']) vm.runInContext(readFileSync(new URL(`../Resources/Engine/${f}`, import.meta.url), 'utf8'), box)
const call = (name, input) => { const r = JSON.parse(box.out = vm.runInContext(`engine.${name}`, box)(JSON.stringify(input))); if (r.error) throw Error(r.error); return r }
const source = `
mixed-port: 1
secret: evil
external-controller: 0.0.0.0:1
base: &b {udp: true}
proxies:
  - {name: HK, type: ss, server: a.test, port: 1, password: 1e5, cipher: x, <<: *b}
  - {name: JP, type: ss, server: b.test, port: 2, password: "0123", cipher: x}
proxy-groups:
  - {name: Main, type: select, proxies: [HK, JP]}
dns: {enable: true, nameserver: [1.1.1.1]}
rules: ["DOMAIN,a.com,Main", "MATCH,Main"]
`
const run = (pipelines = [], more = {}) => { const r = call('compile', { source, name: 'n', id: 'i', pipelines, ...more }); return { ...r, config: JSON.parse(r.payload) } }

test('keeps how the core is reached, drops the rest', () => {
  const { config } = run([], { keep: { 'mixed-port': 7897, tun: null } })
  assert.equal(config['mixed-port'], 7897); assert.equal(config.secret, undefined); assert.equal(config['external-controller'], undefined)
  assert.throws(() => run(['secret: x']), /secret/)
})
test('numbers that are really texts stay texts', () => {
  const { config, yaml } = run()
  assert.equal(config.proxies[0].password, '1e5'); assert.equal(config.proxies[1].password, '0123'); assert.equal(config.proxies[0].udp, true)
  assert.match(yaml, /password: ['"]1e5['"]/); assert.match(yaml, /password: ['"]0123['"]/)
  const again = JSON.parse(call('compile', { source: yaml, name: '', id: '' }).payload)
  assert.deepEqual(again, config)
})
test('plain override merges', () => {
  const { config } = run(['dns: {ipv6: false}\nproxy-groups: {}\n'.replace('proxy-groups: {}\n', '') + 'rules: ["domain,A.COM,Main", "DOMAIN,b.com,DIRECT"]\nappend-rules: ["DOMAIN,c.com,DIRECT"]\nappend-proxies: [{name: X, type: direct}]'])
  assert.deepEqual(config.dns, { enable: true, nameserver: ['1.1.1.1'], ipv6: false })
  assert.deepEqual(config.rules, ['domain,A.COM,Main', 'DOMAIN,b.com,DIRECT', 'DOMAIN,c.com,DIRECT', 'MATCH,Main'])
  assert.equal(config.proxies.length, 3)
  assert.throws(() => run(['dns: {nameserver: 1}']), /dns/)
})
const step = (op, w, more = '') => `version: 1\nsteps:\n  - {id: s, name: Step, op: ${op}, ${more} with: ${JSON.stringify(w)}}`
test('pipeline operations', () => {
  assert.deepEqual(run([step('filter-group', { group: 'Main', 'include-regex': '(?i)hk', add: ['DIRECT'] })]).config['proxy-groups'][0].proxies, ['HK', 'DIRECT'])
  assert.throws(() => run([step('filter-group', { group: 'No', add: ['a'] })]), /Step.*No/)
  assert.equal(run([step('filter-group', { group: 'No', add: ['a'] }, 'on-missing: warn,')]).warnings.length, 1)
  assert.deepEqual(run([step('upsert-group', { group: 'Auto', type: 'url-test', proxies: ['HK'], interval: 60 })]).config['proxy-groups'][1], { name: 'Auto', type: 'url-test', proxies: ['HK'], interval: 60 })
  assert.throws(() => run([step('upsert-group', { group: 'E', type: 'select' })]), /empty/)
  assert.deepEqual(run([step('remove-rules', { contains: ['a.com'] })]).config.rules, ['MATCH,Main'])
  assert.throws(() => run([step('remove-rules', { contains: ['MATCH'] })]), /allow-remove-match/)
  const node = run([step('proxy-node', { target: { uri: 'socks5://u:p@1.2.3.4:5' }, alias: 'Home', dialer: 'HK', groups: ['Main'] })]).config
  assert.equal(node.proxies[2]['dialer-proxy'], 'HK'); assert.equal(node['proxy-groups'][0].proxies[0], 'Home')
  assert.equal(run([step('js', { code: 'function main(c){ c.mode = "x"; return c }' })]).config.mode, 'x')
})
test('loops are refused', () => assert.throws(() => run([step('proxy-node', { target: { proxy: 'HK' }, dialer: 'Main' })]), /loop/))
test('scripts', () => {
  const r = run([], { scripts: ['function main(config, name, ctx){ console.log(name, ctx); config.rules.unshift("DOMAIN,z.com,DIRECT"); return config }'], pins: ['DOMAIN,p.com,DIRECT'] })
  assert.deepEqual(r.config.rules.slice(0, 2), ['DOMAIN,p.com,DIRECT', 'DOMAIN,z.com,DIRECT']); assert.match(r.log[0], /^n .*"i"/)
  for (const [code, why] of [['var a', /main/], ['function main(){}', /plain data/], ['async function main(c){return c}', /plain data/], ['function main(c){c.a=undefined;return c}', /undefined/], ['function main(){throw Error("boom")}', /boom/]]) assert.throws(() => run([], { scripts: [code] }), why)
})
test('links', () => {
  const b = t => Buffer.from(t).toString('base64'), one = l => { const r = call('importText', { text: l }); return JSON.parse(call('compile', { source: r.text, name: '', id: '' }).payload).proxies[0] }
  assert.deepEqual(one(`ss://${b('aes-128-gcm:pa:ss')}@h.test:8388#%E9%A6%99%E6%B8%AF`), { name: '香港', type: 'ss', server: 'h.test', port: 8388, udp: true, cipher: 'aes-128-gcm', password: 'pa:ss' })
  const v = one('vless://id@h.test:443?security=reality&pbk=K&sid=0123&sni=s.test&flow=xtls-rprx-vision&fp=chrome&type=tcp#V')
  assert.deepEqual([v.tls, v.servername, v['reality-opts'], v.flow], [true, 's.test', { 'public-key': 'K', 'short-id': '0123' }, 'xtls-rprx-vision'])
  assert.equal(one('hy2://p%40w@[fd00::1]:443?insecure=1&sni=a').password, 'p@w')
  assert.equal(one('trojan://p@h.test:443?type=ws&path=%2Fa&host=b').network, 'ws')
  assert.equal(one('vmess://' + b(JSON.stringify({ ps: 'M', add: 'h.test', port: '443', id: 'u', aid: '0', net: 'grpc', path: 'svc', tls: 'tls' })))['grpc-opts']['grpc-service-name'], 'svc')
  const many = call('importText', { text: b('trojan://a@h.test:1#A\nfoo://x\ntrojan://b@h.test:2#A') })
  assert.deepEqual([many.nodes, many.skipped, many.groups], [2, 1, 2]); assert.match(many.text, /A 2/)
  for (const bad of ['', 'hello', '<html>', 'foo://x']) assert.throws(() => call('importText', { text: bad }), undefined, bad)
  assert.equal(call('importText', { text: source }).rules, 2)
})
test('node pool', () => {
  const pool = call('nodes', { text: source }).nodes
  assert.deepEqual(pool.map(n => [n.name, n.type, n.address]), [['HK', 'ss', 'a.test:1'], ['JP', 'ss', 'b.test:2']])
  const items = [{ definition: pool[0].definition, name: 'In', dialer: null }, { definition: pool[1].definition, name: 'Out', dialer: 0 }, { definition: pool[1].definition, name: 'Out', dialer: null }]
  const made = JSON.parse(call('compile', { source: call('compose', { items, rules: 'all' }).text, name: '', id: '' }).payload)
  assert.deepEqual(made.proxies.map(p => [p.name, p['dialer-proxy'], p.password]), [['In', undefined, '1e5'], ['Out', 'In', '0123'], ['Out 2', undefined, '0123']])
  assert.equal(made.rules.length, 2)
  items[0].dialer = 1
  assert.throws(() => call('compose', { items, rules: 'all' }), /loop/)
  assert.throws(() => call('compose', { items: [], rules: 'all' }), /at least one/)
})

test('what the app adds: rule sets, DNS and Tailscale', () => {
  const r = run([], {
    sets: [{ id: 'a', name: 'A', behavior: 'domain', format: 'mrs', url: 'https://x.test/a.mrs', target: 'Main', on: true }, { id: 'b', name: 'B', behavior: 'ipcidr', payload: '10.0.0.0/8\n# note\n', target: 'DIRECT', on: true }, { id: 'c', name: 'C', behavior: 'domain', payload: 'x', target: 'Gone', on: true }],
    dns: { servers: ['tls://9.9.9.9'], realIP: false }, tailscale: { hostname: 'h', exitNode: '', subnets: ['192.168.9.0/24'] }, pins: ['DOMAIN,p.test,DIRECT'],
    mitm: { on: true, all: true, hosts: ['bank.test'], blockQUIC: true, modules: [{ name: 'M', text: 'a', on: true }, { name: 'M', text: 'b', on: true }, { name: 'Off', text: 'c', on: false }] },
  })
  assert.deepEqual(r.config.rules.slice(0, 4), ['DOMAIN,p.test,DIRECT', 'IP-CIDR,192.168.9.0/24,TAILSCALE,no-resolve', 'RULE-SET,verge-a,Main', 'RULE-SET,verge-b,DIRECT,no-resolve'])
  assert.deepEqual(r.config['rule-providers']['verge-b'], { type: 'inline', behavior: 'ipcidr', payload: ['10.0.0.0/8'] })
  assert.deepEqual(r.config.dns.nameserver, ['tls://9.9.9.9']); assert.equal(r.config.mesh.tailscale.hostname, 'h')
  assert.deepEqual(r.config.mitm.hostname, ['-bank.test', '*']); assert.deepEqual(r.config.mitm.modules.map(m => m.name), ['M', 'M 2'])
  assert.match(r.warnings.join(), /Gone/)
})

test('single switches: names with real addresses, hosts, sniffing and QUIC', () => {
  const extra = { closeOnSwitch: false, sniff: true, blockQUIC: true, realIP: ['+.game.test'], hosts: ['nas.test 192.168.1.2', 'two.test = 1.1.1.1, 1.0.0.1'] }
  const { config } = run([], { extra })
  assert.equal(config.rules[0], 'AND,((NETWORK,UDP),(DST-PORT,443)),REJECT'); assert.equal(config.sniffer.enable, true)
  assert.equal(config.dns['fake-ip-filter'][0], '+.game.test')
  assert.equal(config.hosts['nas.test'], '192.168.1.2'); assert.deepEqual(config.hosts['two.test'], ['1.1.1.1', '1.0.0.1'])
  assert.throws(() => run([], { extra: { ...extra, hosts: ['alone.test'] } }), /alone/)
})
