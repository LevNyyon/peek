// The numbers on the page come from here. Same four pages, fresh profile, Peek against Chrome with no window.
// Usage: node 05-proof/bench.mjs peek | chrome
import { spawn, execFileSync, execSync } from 'node:child_process'; import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path'
const pages = ['https://example.com/', 'https://en.wikipedia.org/wiki/Web_browser', 'https://github.com/anomalyco/blood', 'https://news.ycombinator.com/']
const sh = c => { try { return execSync(c, { stdio: ['ignore', 'pipe', 'ignore'] }).toString() } catch (e) { return e.stdout?.toString() || '' } }
const pids = () => new Set(sh(`pgrep -f 'com.apple.WebKit|peek serve|peek-bench-chrome'`).split('\n').filter(Boolean))
const mem = before => { let t = 0, n = 0; for (const p of [...pids()].filter(p => !before.has(p))) { const m = sh(`footprint ${p}`).match(/Footprint:\s+([\d.]+)\s+(KB|MB|GB)/i); if (m) { t += m[1] * ({ KB: 1 / 1024, MB: 1, GB: 1024 }[m[2].toUpperCase()]); n++ } } return `${t.toFixed(0)} MB in ${n} processes` }
const before = pids(), t0 = performance.now(), out = {}
if (process.argv[2] == 'peek') {
  process.env.PEEK_PROFILE = 'bench'; const bin = path.join(path.dirname(new URL(import.meta.url).pathname), '..', 'peek'); const peek = (...a) => execFileSync(bin, a, { encoding: 'utf8' }).trim()
  peek('status'); out.start = performance.now() - t0
  for (const u of pages) { const t = performance.now(); peek('open', u); peek('text'); out[u] = performance.now() - t }
  execSync('sleep 3'); out.memory = mem(before); const t = performance.now(); peek('see'); out.see = performance.now() - t; peek('quit')
} else {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'peek-bench-chrome-')); const p = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-port=0', '--no-first-run', '--window-size=1280,860', '--user-data-dir=' + dir, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] })
  const port = await new Promise(r => { let s = ''; p.stderr.on('data', d => { s += d; const m = s.match(/ws:\/\/[\d.]+:(\d+)/); if (m) r(m[1]) }) })
  const tab = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(x => x.type == 'page'); const ws = new WebSocket(tab.webSocketDebuggerUrl); await new Promise(r => ws.onopen = r)
  let id = 0; const wait = {}; ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id) wait[m.id](m.result) }; const c = (method, params = {}) => new Promise(r => { wait[++id] = r; ws.send(JSON.stringify({ id, method, params })) })
  await c('Runtime.evaluate', { expression: '1' }); out.start = performance.now() - t0
  for (const u of pages) { const t = performance.now(); await c('Page.navigate', { url: u }); for (;;) { const q = await c('Runtime.evaluate', { expression: 'location.href!="about:blank"&&document.readyState', returnByValue: true }); if (q?.result?.value && q.result.value != 'loading') break; await new Promise(r => setTimeout(r, 10)) }; await c('Runtime.evaluate', { expression: 'document.body.innerText', returnByValue: true }); out[u] = performance.now() - t }
  await new Promise(r => setTimeout(r, 3000)); out.memory = mem(before); const gone = new Promise(r => p.on('exit', r)); p.kill(); await gone; fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 })
}
console.log(process.argv[2].padEnd(7), Object.entries(out).map(([k, v]) => k.replace('https://', '').slice(0, 20) + '=' + (typeof v == 'number' ? v.toFixed(0) + 'ms' : v)).join(' | '))
