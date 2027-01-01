// Writes the .strings files from tools/texts.tsv: Traditional Chinese, Simplified Chinese, English.
import { readFileSync, writeFileSync } from 'node:fs'
const rows = readFileSync('tools/texts.tsv', 'utf8').split(/\r?\n/).filter(Boolean).map(l => l.split('\t'))
for (const r of rows) if (r.length !== 3) throw Error(`needs 3 columns: ${r[0]}`)
for (const [lang, n] of [['zh-Hans', 1], ['en', 2]])
  writeFileSync(`Resources/${lang}.lproj/Localizable.strings`, rows.map(r => `"${r[0]}" = "${r[n]}";\n`).join(''))
