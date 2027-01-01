// Finds every Chinese text in the app. `--wrap` puts new ones in L(...), `--list` prints the keys,
// `--check` fails when a key has no translation or a translation lost one of its {0} values.
import { readFileSync, writeFileSync, readdirSync } from 'node:fs'

const files = ['Sources/App', 'Sources/Core'].flatMap(d => readdirSync(d).map(f => `${d}/${f}`))
  .filter(f => f.endsWith('.swift') && !/Demo|\/Text\.swift/.test(f))
const han = /[\u4e00-\u9fff]/

// Walks one string literal starting at the opening quote; code inside \( ) is handled recursively.
function literal(src, i, keys, wrap) {
  let key = '', out = '"', n = 0
  for (i++; src[i] !== '"'; ) {
    if (src[i] === '\\' && src[i + 1] === '(') {
      const [code, end] = code_(src, i + 2, keys, wrap, true)
      out += '\\(' + code + ')'; key += `{${n++}}`; i = end + 1
    } else if (src[i] === '\\') { out += src.slice(i, i + 2); key += src.slice(i, i + 2); i += 2 }
    else { out += src[i]; key += src[i]; i++ }
  }
  return [out + '"', i + 1, key]
}
function code_(src, i, keys, wrap, nested) {
  let out = '', depth = 0
  while (i < src.length) {
    if (src.startsWith('//', i)) { const e = src.indexOf('\n', i); out += src.slice(i, e); i = e; continue }
    const c = src[i]
    if (c === '"') {
      const wrapped = out.endsWith('L(') && !/\w/.test(out.at(-3) ?? ' ')
      const [text, end, key] = literal(src, i, keys, wrap)
      if (han.test(key)) { keys.add(key); if (!wrapped && !wrap && !plain) throw Error(`not in L(): ${key}`) }
      out += han.test(key) && !wrapped && !plain ? `L(${text})` : text; i = end; continue
    }
    if (c === '(') depth++
    if (c === ')') { if (nested && depth === 0) return [out, i]; depth-- }
    out += c; i++
  }
  return [out, i]
}

const keys = new Set(), wrap = process.argv.includes('--wrap')
let plain = false
for (const f of files) {
  plain = f.endsWith('Shortcuts.swift')
  const src = readFileSync(f, 'utf8'), [out] = code_(src, 0, keys, wrap, false)
  if (wrap && out !== src) writeFileSync(f, out)
}
if (process.argv.includes('--list')) console.log([...keys].join('\n'))
if (process.argv.includes('--check')) {
  let bad = 0
  for (const lang of ['en', 'zh-Hans']) {
    const text = readFileSync(`Resources/${lang}.lproj/Localizable.strings`, 'utf8')
    const table = new Map([...text.matchAll(/^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$/gm)].map(m => [m[1], m[2]]))
    const values = s => (s.match(/\{\d\}/g) ?? []).sort().join()
    for (const k of keys) if (!table.has(k) || values(k) !== values(table.get(k))) { bad++; console.log(`${lang}: ${k}`) }
    for (const k of table.keys()) if (!keys.has(k)) { bad++; console.log(`${lang}, unused: ${k}`) }
  }
  console.log(bad ? `${bad} problems` : `${keys.size} texts, all translated`)
  process.exit(bad ? 1 : 0)
}
