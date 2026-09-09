#!/usr/bin/env node
// docs-api-check: keep the onboarding docs honest against the real SDK API,
// without a Godot toolchain. A full GDScript type-check is not practical here,
// so this is a symbol-level gate that catches the drift class behind the
// 2026-07-20 phantom-API sweep:
//
//   1. LEAF EXISTENCE - every method the docs call on an SDK object must be a
//      real `func` defined in addons/. Catches invented methods.
//   2. NAMESPACE GUARD - telemetry methods must be called through `.telemetry`
//      (client.telemetry.track), never flat on the client (client.track).
//      Catches the exact flat-vs-namespaced drift the docs were just fixed for.
//
// Run: node scripts/docs-api-check.mjs   (or: npm-less, invoked by CI/hooks)

import { readFileSync, existsSync, readdirSync, statSync } from 'node:fs'
import { join, resolve, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..')

const CONFIG = {
  fence: 'gdscript',
  docs: ['README.md', 'AGENTS.md', 'SETUP_GODOT.md', 'examples/heatmap.md', 'examples/feedback.md'],
  srcDirs: ['addons'],
  srcExt: /\.gd$/,
  // Symbols defined in source: funcs, vars (namespaces like `var telemetry`), signals.
  defRes: [/^\s*func\s+([a-zA-Z][\w]*)/gm, /^\s*(?:@export\s+)?var\s+([a-zA-Z][\w]*)/gm, /^\s*signal\s+([a-zA-Z][\w]*)/gm],
  roots: ['client', 'playloop', 'Playloop'],
  // GDScript/Object builtins callable on any object; not SDK symbols.
  builtins: ['new', 'call', 'call_deferred', 'free', 'queue_free', 'connect', 'disconnect', 'emit_signal', 'get', 'set', 'has_method', 'get_class', 'is_class', 'bind', 'duplicate'],
  // Methods that live under a namespace and must never be called flat on a root.
  namespacedOnly: { telemetry: ['track', 'start_session', 'auto_batch', 'flush', 'stop_auto_batch', 'current_session_id'] },
}

const walk = (dir, out = []) => {
  if (!existsSync(dir)) return out
  for (const e of readdirSync(dir)) {
    const p = join(dir, e)
    const st = statSync(p)
    if (st.isDirectory()) walk(p, out)
    else if (CONFIG.srcExt.test(p)) out.push(p)
  }
  return out
}

// 1. Build the defined-symbol set from source.
const defined = new Set()
for (const dir of CONFIG.srcDirs)
  for (const f of walk(resolve(ROOT, dir))) {
    const src = readFileSync(f, 'utf8')
    for (const re of CONFIG.defRes) for (const m of src.matchAll(re)) defined.add(m[1])
  }

// 2. Gather doc code blocks.
const blockRe = new RegExp('```' + CONFIG.fence + '\\n([\\s\\S]*?)```', 'g')
const docBlocks = []
for (const rel of CONFIG.docs) {
  const abs = resolve(ROOT, rel)
  if (!existsSync(abs)) continue
  const text = readFileSync(abs, 'utf8')
  for (const m of text.matchAll(blockRe)) docBlocks.push({ rel, code: m[1] })
}

const rootAlt = CONFIG.roots.join('|')
const problems = []

for (const { rel, code } of docBlocks) {
  // 2a. LEAF EXISTENCE - SDK-rooted call chains: root(.seg)+(  -> validate each segment.
  const chainRe = new RegExp('\\b(' + rootAlt + ')((?:\\.[a-zA-Z_][\\w]*)+)\\s*\\(', 'g')
  for (const m of code.matchAll(chainRe)) {
    const segs = m[2].split('.').filter(Boolean)
    for (const seg of segs)
      if (!defined.has(seg) && !CONFIG.builtins.includes(seg))
        problems.push(`${rel}: docs call \`${m[1]}${m[2]}(\` but \`${seg}\` is not defined in the SDK source`)
  }
  // 2b. NAMESPACE GUARD - a namespaced-only method called flat on a root.
  for (const [ns, methods] of Object.entries(CONFIG.namespacedOnly)) {
    const flatRe = new RegExp('\\b(' + rootAlt + ')\\.(' + methods.join('|') + ')\\s*\\(', 'g')
    for (const m of code.matchAll(flatRe))
      problems.push(`${rel}: \`${m[1]}.${m[2]}(\` is flat; it must go through \`.${ns}\` (e.g. ${m[1]}.${ns}.${m[2]}(...))`)
  }
}

console.log(`[docs-api-check] ${docBlocks.length} ${CONFIG.fence} block(s) checked against ${defined.size} SDK symbols`)
if (problems.length) {
  console.error('\n[docs-api-check] FAILED - docs reference an API that does not match the source:\n')
  for (const p of [...new Set(problems)]) console.error(`  ${p}`)
  console.error('\nFix the doc to the real API. Symbols come from addons/ (funcs, namespaces).')
  process.exit(1)
}
console.log('[docs-api-check] clean: every SDK call in the docs resolves to a real symbol.')
