'use strict'

const fs = require('node:fs')
const path = require('node:path')
const crypto = require('node:crypto')
const zlib = require('node:zlib')
const assert = require('node:assert/strict')
const root = path.resolve(__dirname, '..')
const work = path.join(root, '$Trash')
const original = process.argv[2]
const strings = path.join(root, 'translations', 'Touchline.ko.jsonl')

function digest(algorithm, bytes) {
  return crypto.createHash(algorithm).update(bytes).digest()
}

function u32(value) {
  const b = Buffer.alloc(4)
  b.writeUInt32LE(value)
  return b
}

function u64(value) {
  const b = Buffer.alloc(8)
  b.writeBigUInt64LE(BigInt(value))
  return b
}

function parsePO(source) {
  const lines = source.replace(/\r\n/g, '\n').trim().split(/\n\n+/).slice(1)
  return lines.filter(block => /^msgid /m.test(block)).map(block => {
    const entry = {}
    let key
    for (const line of block.split('\n')) {
      const field = /^(?:(msg\S+) )?(".*")$/.exec(line)
      if (!field) continue
      key = field[1] || key
      entry[key] = (entry[key] || '') + JSON.parse(field[2])
    }
    const sourceKey = [entry.msgctxt, entry.msgid, entry.msgid_plural]
    entry.id = digest('sha256', JSON.stringify(sourceKey)).toString('hex').slice(0, 24)
    return entry
  })
}

function tokens(text) {
  return (text.match(/\{[^{}\n]+\}|\[\/?(?:b|i|u|color|font_size|center|url|img|cell|br|right|left|s)(?:=[^\]]*)?\]|\n/g) || []).sort()
}

function localize(source) {
  const messages = parsePO(source.toString('utf8'))
  const translated = new Map(fs.readFileSync(strings, 'utf8').trim().split(/\r?\n/).map(line => JSON.parse(line)))
  assert.equal(messages.length, 15426)
  assert.equal(translated.size, messages.length)
  const lines = [
    'msgid ""', 'msgstr ""', '"Project-Id-Version: Touchline\\n"', '"Language: ko\\n"',
    '"MIME-Version: 1.0\\n"', '"Content-Type: text/plain; charset=UTF-8\\n"',
    '"Content-Transfer-Encoding: 8bit\\n"', '"Plural-Forms: nplurals=1; plural=0;\\n"', ''
  ]
  for (const msg of messages) {
    const text = translated.get(msg.id)
    assert(text && text.trim(), msg.id)
    translated.delete(msg.id)
    assert.deepEqual(tokens(text), tokens(msg.msgid_plural || msg.msgid), msg.id)
    for (const field of ['msgctxt', 'msgid', 'msgid_plural']) {
      if (msg[field]) lines.push(field + ' ' + JSON.stringify(msg[field]))
    }
    lines.push((msg.msgid_plural ? 'msgstr[0] ' : 'msgstr ') + JSON.stringify(text), '')
  }
  return Buffer.from(lines.join('\r\n'))
}

function readPack(file) {
  function read(at, size) {
    const bytes = Buffer.alloc(size)
    assert.equal(fs.readSync(file, bytes, 0, size, at), size)
    return bytes
  }
  const header = read(0, 40)
  assert.equal(header.toString('ascii', 0, 4), 'GDPC')
  assert.equal(header.readUInt32LE(4), 3)
  const base = Number(header.readBigUInt64LE(24))
  const index = Number(header.readBigUInt64LE(32))
  assert.equal(index, 1082011568)
  assert.equal(fs.fstatSync(file).size, 1082736560)
  const dir = read(index, fs.fstatSync(file).size - index)
  const count = dir.readUInt32LE()
  assert.equal(count, 7772)
  const records = new Map()
  let at = 4
  for (let i = 0; i < count; i++) {
    const end = at + 4 + dir.readUInt32LE(at)
    const name = dir.toString('utf8', at + 4, end).replace(/\0+$/, '')
    records.set(name, dir.subarray(at, end + 36))
    at = end + 36
  }
  assert.equal(at, dir.length)
  assert.equal(records.size, count)
  assert(!records.has('locale/ko.po'))
  function fetch(name) {
    const rec = records.get(name)
    const offset = Number(rec.readBigUInt64LE(rec.length - 36)) + base
    const size = Number(rec.readBigUInt64LE(rec.length - 28))
    const bytes = read(offset, size)
    assert(digest('md5', bytes).equals(rec.subarray(-20, -4)), name)
    return bytes
  }
  return { base, index, records, fetch }
}

function tokenize(source) {
  assert.equal(source.toString('ascii', 0, 4), 'GDSC')
  assert.equal(source.readUInt32LE(4), 101)
  const data = zlib.zstdDecompressSync(source.subarray(12))
  assert.equal(data.length, source.readUInt32LE(8))
  const ids = [], constants = []
  const lineCount = data.readUInt32LE(8)
  const tokenCount = data.readUInt32LE(12)
  let at = 16
  for (let i = 0; i < data.readUInt32LE(); i++) {
    const length = data.readUInt32LE(at)
    at += 4
    let name = ''
    for (let j = 0; j < length; j++, at += 4) {
      name += String.fromCodePoint((data.readUInt32LE(at) ^ 0xb6b6b6b6) >>> 0)
    }
    ids.push(name)
  }
  for (let i = 0; i < data.readUInt32LE(4); i++) {
    const type = data.readUInt32LE(at)
    at += 4
    const kind = type & 65535
    if (kind === 4 || kind === 21 || kind === 22) {
      const len = data.readUInt32LE(at)
      at += 4
      constants.push(data.toString('utf8', at, at + len))
      at += (len + 3) & ~3
    } else {
      assert(kind <= 3)
      constants.push(null)
      if (kind) at += (kind !== 1 && type >> 16) ? 8 : 4
    }
  }
  const start = at + lineCount * 16
  assert.equal(data.length, start + tokenCount * 8)
  return { data, ids, constants, tokenCount, start, at }
}

function edit(source, modify) {
  const { data, ids, constants, tokenCount, start, at } = tokenize(source)
  const rows = Array.from({length: tokenCount}, (_, index) => ({
    value: data.readUInt32LE(start + 8 * index),
    line: data.readUInt32LE(start + 8 * index + 4),
    index
  }))
  const added = [], inserts = new Map()
  function token(symbol) {
    if (typeof symbol === 'number') return symbol | 128
    if (symbol.startsWith('$')) {
      const slot = ids.indexOf(symbol.slice(1))
      assert(slot >= 0, symbol)
      return (slot << 8) | 130
    }
    let slot = constants.indexOf(symbol)
    if (slot < 0) {
      slot = constants.push(symbol) - 1
      const bytes = Buffer.from(symbol)
      added.push(u32(4), u32(bytes.length), bytes, Buffer.alloc(-bytes.length & 3))
    }
    return (slot << 8) | 131
  }
  function insert(line, anchor, occurrence, values) {
    const target = rows.filter(r => r.line === line && r.value === token(anchor)).at(occurrence)
    assert(target && !inserts.has(target.index), 'GDScript line ' + line)
    inserts.set(target.index, values.map(token))
  }
  modify(insert)
  const sequence = [], offsets = []
  for (const row of rows) {
    offsets.push(sequence.length)
    for (const v of inserts.get(row.index) || []) sequence.push([v, row.line])
    sequence.push([row.value, row.line])
  }
  offsets.push(sequence.length)
  const head = data.subarray(0, at), lines = data.subarray(at, start)
  head.writeUInt32LE(constants.length, 4)
  head.writeUInt32LE(sequence.length, 12)
  for (let k = 0; k < lines.length; k += 8) {
    const offset = offsets[lines.readUInt32LE(k)]
    assert(offset != null)
    lines.writeUInt32LE(offset, k)
  }
  const body = Buffer.alloc(sequence.length * 8)
  sequence.forEach(([v, line], i) => {
    body.writeUInt32LE(v, i * 8)
    body.writeUInt32LE(line, i * 8 + 4)
  })
  const result = Buffer.concat([head, ...added, lines, body])
  return Buffer.concat([source.subarray(0, 8), u32(result.length), zlib.zstdCompressSync(result)])
}

function build(file) {
  const { base, index, records, fetch } = readPack(file)
  const fonts = [73, 'Malgun Gothic', 79, '맑은 고딕', 79, 'Noto Sans KR', 79, 'Noto Sans CJK KR', 74, 40]
  const scripts = {
    'scripts/Loc.gdc': add => add(18, 74, -1, [79, 73, 'ko', 79, '한국어', 74]),
    'scripts/ui/LanguageCard.gdc': add => {
      add(25, 'tw', 0, ['ko', 84, 73, '언어 선택', 79, '계속', 74, 79])
      add(28, 'tw', 0, ['ko', 84, 'Korean', 79])
      add(68, 'en', 0, ['ko', 40, '$lang', 8, 'ko', 42])
    },
    'scripts/ui/UiTheme.gdc': add => {
      add(1215, '$JA_FONT_NAMES', 0, [...fonts, '$Loc', 81, '$current', 77, 78, 8, 'ko', 42])
      add(1295, '$JA_FONT_NAMES', 0, [...fonts, '$code', 8, 'ko', 42])
      add(1344, 74, -1, [79, 'ko'])
      add(4247, 74, -1, [79, 'ko'])
    },
    'scripts/ui/StandSignage.gdc': add => add(1106, '$UiTheme', 0, [...fonts, '$lang', 8, 'ko', 42])
  }
  const changes = Object.entries(scripts).map(([name, fn]) => [name, edit(fetch(name), fn)])
  const po = localize(fetch('locale/ja.po'))
  fs.writeFileSync(path.join(work, 'ko.po'), po)
  changes.push(['locale/ko.po', po])
  const blocks = []
  let position = index
  for (const [name, bytes] of changes) {
    const key = Buffer.from(name)
    const padding = Buffer.alloc(-key.length & 3)
    const prefix = records.get(name)?.subarray(0, -36) ||
      Buffer.concat([u32(key.length + padding.length), key, padding])
    records.set(name, Buffer.concat([prefix, u64(position - base), u64(bytes.length), digest('md5', bytes), u32(0)]))
    const align = Buffer.alloc(-bytes.length & 15)
    blocks.push(bytes, align)
    position += bytes.length + align.length
  }
  const directory = [...records.keys()].sort().map(name => records.get(name))
  const patch = Buffer.concat([u64(position), ...blocks, u32(records.size), ...directory])
  fs.writeFileSync(path.join(work, 'target.bin'), patch)
}

if (!zlib.zstdDecompressSync) throw Error('Node.js 24+ required')
fs.mkdirSync(work, {recursive: true})
const file = fs.openSync(original, 'r')
try {
  build(file)
} finally {
  fs.closeSync(file)
}
