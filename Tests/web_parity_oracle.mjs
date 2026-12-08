import http from 'http';
import fs from 'fs';
import path from 'path';
import { spawn, execFileSync } from 'child_process';
import crypto from 'crypto';

const WEB_DIR = fs.existsSync('/Users/andyw/Documents/Vibe/LeafClear PDF/Legacy/Web')
  ? '/Users/andyw/Documents/Vibe/LeafClear PDF/Legacy/Web'
  : '/Users/andyw/Documents/Vibe/LeafClear PDF/Legacy';
const TEST_DIR = '/Users/andyw/Documents/Vibe/LeafClear PDF/测试用例';
const OUT_ROOT = '/tmp/lc_parity_work/web';
const DL_DIR = '/tmp/lc_parity_work/downloads';

function sampleChromeTreeRssMB(userDataDir) {
  try {
    const out = execFileSync('ps', ['-axo', 'rss=,args='], { encoding: 'utf8', maxBuffer: 4 * 1024 * 1024 });
    let totalKB = 0;
    for (const line of out.split('\n')) {
      if (!line.includes(userDataDir)) continue;
      const m = line.trim().match(/^(\d+)\s+/);
      if (m) totalKB += parseInt(m[1], 10);
    }
    return totalKB / 1024.0;
  } catch {
    return 0;
  }
}

function startRssMonitor(userDataDir, intervalMs = 150) {
  let peakMB = sampleChromeTreeRssMB(userDataDir);
  const timer = setInterval(() => {
    const cur = sampleChromeTreeRssMB(userDataDir);
    if (cur > peakMB) peakMB = cur;
  }, intervalMs);
  return {
    stop() {
      clearInterval(timer);
      const cur = sampleChromeTreeRssMB(userDataDir);
      if (cur > peakMB) peakMB = cur;
      return Math.round(peakMB * 10) / 10;
    }
  };
}

fs.rmSync(OUT_ROOT, { recursive: true, force: true });
fs.rmSync(DL_DIR, { recursive: true, force: true });
fs.mkdirSync(OUT_ROOT, { recursive: true });
fs.mkdirSync(DL_DIR, { recursive: true });

function sha256File(p) {
  return crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex');
}

function startStaticServer() {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const cleanUrl = decodeURIComponent((req.url || '/').split('?')[0]);
      const fullPath = path.join(WEB_DIR, cleanUrl);
      if (!fs.existsSync(fullPath) || fs.statSync(fullPath).isDirectory()) {
        res.writeHead(404);
        res.end('Not found');
        return;
      }
      const ext = path.extname(fullPath).toLowerCase();
      const ct = ext === '.html' ? 'text/html; charset=utf-8'
        : ext === '.js' ? 'application/javascript; charset=utf-8'
        : ext === '.css' ? 'text/css; charset=utf-8'
        : ext === '.pdf' ? 'application/pdf'
        : 'application/octet-stream';
      res.writeHead(200, { 'Content-Type': ct });
      fs.createReadStream(fullPath).pipe(res);
    });
    server.listen(0, '127.0.0.1', () => {
      resolve({ server, port: server.address().port });
    });
  });
}

class CDP {
  constructor(wsUrl) {
    this.wsUrl = wsUrl;
    this.id = 0;
    this.pending = new Map();
    this.events = [];
  }
  async connect() {
    this.ws = new WebSocket(this.wsUrl);
    await new Promise((resolve, reject) => {
      this.ws.onopen = resolve;
      this.ws.onerror = reject;
    });
    this.ws.onmessage = (ev) => {
      const msg = JSON.parse(ev.data.toString());
      if (msg.id && this.pending.has(msg.id)) {
        const { resolve, reject } = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        if (msg.error) reject(new Error(msg.error.message || JSON.stringify(msg.error)));
        else resolve(msg.result);
      } else if (msg.method) {
        this.events.push(msg);
      }
    };
  }
  send(method, params = {}) {
    const id = ++this.id;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }
  async eval(expression, awaitPromise = true) {
    const r = await this.send('Runtime.evaluate', {
      expression,
      awaitPromise,
      returnByValue: true,
    });
    if (r.exceptionDetails) {
      throw new Error('JS Exception: ' + (r.exceptionDetails.exception?.description || r.exceptionDetails.text));
    }
    return r.result?.value;
  }
  close() {
    try { this.ws.close(); } catch {}
  }
}

async function waitForDownload(beforeFiles, timeoutMs = 120000) {
  const t0 = Date.now();
  while (Date.now() - t0 < timeoutMs) {
    const files = fs.readdirSync(DL_DIR).filter(f => /\.(pdf|json|zip)$/i.test(f) && !f.startsWith('.'));
    const added = files.filter(f => !beforeFiles.has(f));
    if (added.length > 0) {
      const fp = path.join(DL_DIR, added[0]);
      try {
        if (!fs.existsSync(fp)) continue;
        const s1 = fs.statSync(fp).size;
        await new Promise(r => setTimeout(r, 300));
        if (!fs.existsSync(fp)) continue;
        const s2 = fs.statSync(fp).size;
        if (s1 > 0 && s1 === s2) return fp;
      } catch {}
    }
    await new Promise(r => setTimeout(r, 250));
  }
  throw new Error('Download timed out after ' + timeoutMs + 'ms. Files: ' + JSON.stringify(fs.readdirSync(DL_DIR)));
}

async function openTab(debugPort, url) {
  const res = await fetch(`http://127.0.0.1:${debugPort}/json/new?${encodeURIComponent(url)}`, { method: 'PUT' });
  const target = await res.json();
  const cdp = new CDP(target.webSocketDebuggerUrl);
  await cdp.connect();
  await cdp.send('Page.enable');
  await cdp.send('DOM.enable');
  await cdp.send('Runtime.enable');
  await cdp.send('Page.setDownloadBehavior', { behavior: 'allow', downloadPath: DL_DIR });
  // Wait for document ready
  for (let i = 0; i < 60; i++) {
    const rs = await cdp.eval('document.readyState', false);
    if (rs === 'complete') break;
    await new Promise(r => setTimeout(r, 200));
  }
  return { cdp, targetId: target.id };
}

async function closeTab(debugPort, targetId, cdp) {
  cdp.close();
  try { await fetch(`http://127.0.0.1:${debugPort}/json/close/${targetId}`); } catch {}
}

async function setFileInput(cdp, selector, filePath) {
  const { root } = await cdp.send('DOM.getDocument', { depth: -1 });
  const { nodeId } = await cdp.send('DOM.querySelector', { nodeId: root.nodeId, selector });
  if (!nodeId) throw new Error('Selector not found: ' + selector);
  await cdp.send('DOM.setFileInputFiles', { nodeId, files: [filePath] });
}

function snapshotDownloads() {
  for (const f of fs.readdirSync(DL_DIR)) {
    try { fs.rmSync(path.join(DL_DIR, f), { recursive: true, force: true }); } catch {}
  }
  return new Set();
}

async function runAll() {
  const { server, port } = await startStaticServer();
  const debugPort = 9340 + Math.floor(Math.random() * 50);
  const userDataDir = `/tmp/lc-cdp-oracle-${Date.now()}`;
  const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', [
    '--headless=new',
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-popup-blocking',
    `--remote-debugging-port=${debugPort}`,
    `--user-data-dir=${userDataDir}`,
    'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });

  let ready = false;
  for (let i = 0; i < 30; i++) {
    await new Promise(r => setTimeout(r, 350));
    try {
      const r = await fetch(`http://127.0.0.1:${debugPort}/json/version`);
      if (r.ok) { ready = true; break; }
    } catch {}
  }
  if (!ready) throw new Error('Chrome failed to start CDP');
  console.log('Chrome headless ready on port', debugPort);

  const manifest = { timestamp: new Date().toISOString(), modules: {} };

  try {
    // =========================================================================
    // MODULE D: PDF图片原格式提取.html
    // =========================================================================
    console.log('\n=== Running Module D: PDF图片原格式提取.html ===');
    manifest.modules.extract = {};
    const extractCases = [
      { id: 'D1_imgdetect', file: '图像区域检测测试.pdf', minSize: 0 },
      { id: 'D2_ccitt', file: '压缩测试-CCITT.pdf', minSize: 0 },
      { id: 'D3_ia_large', file: 'IA large.pdf', minSize: 0 },
      { id: 'D4_big17_min100', file: '大页面1-17测速.pdf', minSize: 100 },
    ];
    for (const tc of extractCases) {
      const url = `http://127.0.0.1:${port}/${encodeURIComponent('PDF图片原格式提取.html')}`;
      const { cdp, targetId } = await openTab(debugPort, url);
      const rssMon = startRssMonitor(userDataDir);
      const t0 = Date.now();
      await cdp.eval(`document.getElementById('minSize').value = '${tc.minSize}';`, false);
      await setFileInput(cdp, '#file', path.join(TEST_DIR, tc.file));
      // Wait for file to load then click Start (#stopBtn)
      for (let i = 0; i < 40; i++) {
        const ready = await cdp.eval(`!!state.file && state.mode === 'start'`, false);
        if (ready) break;
        await new Promise(r => setTimeout(r, 100));
      }
      await cdp.eval(`document.getElementById('stopBtn').click()`, false);
      // Wait for extraction to finish
      for (let i = 0; i < 240; i++) {
        const done = await cdp.eval(`(!state.busy && !document.getElementById('results').hidden)`, false);
        if (done) break;
        await new Promise(r => setTimeout(r, 250));
      }
      const elapsedMs = Date.now() - t0;
      const peakRssMB = rssMon.stop();
      const itemsMeta = await cdp.eval(`(async () => {
        const out = [];
        for (const it of state.items) {
          const buf = await it.blob.arrayBuffer();
          const u8 = new Uint8Array(buf);
          // convert to base64 in chunks
          let bin = '';
          const CH = 32768;
          for (let i = 0; i < u8.length; i += CH) bin += String.fromCharCode(...u8.subarray(i, i + CH));
          out.push({
            name: it.name,
            ext: it.ext,
            kind: it.kind,
            mono: !!it.mono,
            width: it.width,
            height: it.height,
            objNum: it.objNum,
            size: it.size,
            partial: !!it.partial,
            b64: btoa(bin)
          });
        }
        return out;
      })()`, true);

      const caseDir = path.join(OUT_ROOT, tc.id);
      fs.mkdirSync(caseDir, { recursive: true });
      const savedItems = itemsMeta.map((it, idx) => {
        const raw = Buffer.from(it.b64, 'base64');
        const outPath = path.join(caseDir, it.name || `img_${idx}.${it.ext}`);
        fs.writeFileSync(outPath, raw);
        const hash = crypto.createHash('sha256').update(raw).digest('hex');
        return {
          name: it.name,
          ext: it.ext,
          kind: it.kind,
          mono: it.mono,
          width: it.width,
          height: it.height,
          objNum: it.objNum,
          size: raw.length,
          sha256: hash,
          path: outPath,
        };
      });
      manifest.modules.extract[tc.id] = {
        file: tc.file,
        minSize: tc.minSize,
        elapsedMs,
        peakRssMB,
        count: savedItems.length,
        monoCount: savedItems.filter(x => x.mono).length,
        items: savedItems,
      };
      console.log(`  [${tc.id}] ${tc.file}: ${savedItems.length} imgs (mono=${savedItems.filter(x=>x.mono).length}) in ${elapsedMs}ms | peakRSS=${peakRssMB}MB`);
      await closeTab(debugPort, targetId, cdp);
    }

    // =========================================================================
    // MODULE C: PDF书签编辑器.html
    // =========================================================================
    console.log('\n=== Running Module C: PDF书签编辑器.html ===');
    {
      const url = `http://127.0.0.1:${port}/${encodeURIComponent('PDF书签编辑器.html')}`;
      const { cdp, targetId } = await openTab(debugPort, url);
      // Wait for pdf.js and pdf-lib CDN load
      for (let i = 0; i < 60; i++) {
        const ok = await cdp.eval(`typeof pdfjsLib !== 'undefined' && typeof PDFLib !== 'undefined'`, false);
        if (ok) break;
        await new Promise(r => setTimeout(r, 300));
      }
      await setFileInput(cdp, '#fileInput', path.join(TEST_DIR, '书签.pdf'));
      for (let i = 0; i < 80; i++) {
        const n = await cdp.eval(`docs.length > 0 && docs[0].items.length > 0 ? docs[0].items.length : 0`, false);
        if (n > 0) break;
        await new Promise(r => setTimeout(r, 250));
      }
      const origItems = await cdp.eval(`docs[0].items.map(x => ({ title: x.title, level: x.level, page: x.page }))`, false);
      const pageCount = await cdp.eval(`docs[0].pages`, false);

      // Test C3: parseTextBookmarks on tricky edge cases
      const trickyText = [
        '# 注释行应忽略',
        '第一章 总论 1',
        '\t1.1 背景\t3',
        '\t\t\t跳级到四级 5',
        '  两空格二级 8',
        '无页码标题',
        '负页码 -3',
        '超界页码 99999',
        '第二章 实践 12',
      ].join('\n');
      const parsedEdgeObj = await cdp.eval(`(() => {
        const r = parseTextBookmarks(${JSON.stringify(trickyText)});
        return {
          items: r.items.map(x => ({ title: x.title, level: x.level, page: x.page })),
          errors: r.errors
        };
      })()`, false);
      const parsedEdge = parsedEdgeObj.items;

      // Test C4: Export JSON (before offset)
      const beforeJson = snapshotDownloads();
      await cdp.eval(`document.getElementById('btnExportJson').click()`, false);
      const jsonDl = await waitForDownload(beforeJson, 20000);
      const jsonOut = path.join(OUT_ROOT, 'C4_bookmarks.json');
      fs.copyFileSync(jsonDl, jsonOut);

      // Test C2: Apply +2 offset and Export PDF
      await cdp.eval(`
        const inp = document.getElementById('offsetInput') || document.querySelector('input[type=number]');
        inp.value = '2';
        applyOffset();
      `, false);
      const offsetItems = await cdp.eval(`docs[0].items.map(x => ({ title: x.title, level: x.level, page: x.page }))`, false);
      const beforePdf = snapshotDownloads();
      await cdp.eval(`document.getElementById('btnExportPdf').click()`, false);
      const pdfDl = await waitForDownload(beforePdf, 40000);
      const pdfOut = path.join(OUT_ROOT, 'C2_bookmarks_offset2.pdf');
      fs.copyFileSync(pdfDl, pdfOut);

      manifest.modules.bookmarks = {
        file: '书签.pdf',
        pageCount,
        origCount: origItems.length,
        origItems,
        offsetItems,
        parsedEdge,
        jsonPath: jsonOut,
        pdfPath: pdfOut,
        pdfSize: fs.statSync(pdfOut).size,
      };
      console.log(`  [C1-C4] 书签.pdf: ${origItems.length} items, pages=${pageCount}, edgeParsed=${parsedEdge.length}, exportedPDF=${(fs.statSync(pdfOut).size/1024).toFixed(1)} KB`);
      await closeTab(debugPort, targetId, cdp);
    }

    // =========================================================================
    // MODULE B: PDF结构优化器.html
    // =========================================================================
    console.log('\n=== Running Module B: PDF结构优化器.html ===');
    manifest.modules.structure = {};
    const structCases = [
      { id: 'B1_ccitt_lossless', file: '压缩测试-CCITT.pdf', lossy: false },
      { id: 'B2_ccitt_lossy', file: '压缩测试-CCITT.pdf', lossy: true },
      { id: 'B3_imgdetect_passthrough', file: '图像区域检测测试.pdf', lossy: false },
      { id: 'B4_jbig2_lossless_reopt', file: '压缩测试-JBIG2无损.pdf', lossy: false },
    ];
    for (const tc of structCases) {
      const url = `http://127.0.0.1:${port}/${encodeURIComponent('PDF结构优化器.html')}`;
      const { cdp, targetId } = await openTab(debugPort, url);
      for (let i = 0; i < 60; i++) {
        const ok = await cdp.eval(`typeof PDFLib !== 'undefined' && typeof pako !== 'undefined'`, false);
        if (ok) break;
        await new Promise(r => setTimeout(r, 300));
      }
      // Set lossless / lossy mode via #modeSeg buttons, load file, then click #start
      await cdp.eval(`
        const btns = document.querySelectorAll('#modeSeg .seg-btn');
        if (btns.length >= 2) btns[${tc.lossy ? 1 : 0}].click();
      `, false);
      await setFileInput(cdp, '#file', path.join(TEST_DIR, tc.file));
      for (let i = 0; i < 40; i++) {
        const ready = await cdp.eval(`!document.getElementById('start').disabled`, false);
        if (ready) break;
        await new Promise(r => setTimeout(r, 100));
      }
      const before = snapshotDownloads();
      const rssMon = startRssMonitor(userDataDir);
      const t0 = Date.now();
      await cdp.eval(`document.getElementById('start').click()`, false);
      const dlPath = await waitForDownload(before, 90000);
      const elapsedMs = Date.now() - t0;
      const peakRssMB = rssMon.stop();
      const outPath = path.join(OUT_ROOT, `${tc.id}.pdf`);
      fs.copyFileSync(dlPath, outPath);
      const logText = await cdp.eval(`document.getElementById('log')?.innerText || ''`, false);
      manifest.modules.structure[tc.id] = {
        file: tc.file,
        lossy: tc.lossy,
        elapsedMs,
        peakRssMB,
        size: fs.statSync(outPath).size,
        path: outPath,
        log: logText,
      };
      console.log(`  [${tc.id}] ${tc.file} (lossy=${tc.lossy}): ${(fs.statSync(outPath).size/1024).toFixed(1)} KB in ${elapsedMs}ms | peakRSS=${peakRssMB}MB`);
      await closeTab(debugPort, targetId, cdp);
    }

    // =========================================================================
    // MODULE A: PDF扫描书籍优化器_v35.html
    // =========================================================================
    console.log('\n=== Running Module A: PDF扫描书籍优化器_v35.html ===');
    manifest.modules.scan = {};

    async function runScanCase({ id, file, setupJs, partRange = null }) {
      const url = `http://127.0.0.1:${port}/${encodeURIComponent('PDF扫描书籍优化器_v35.html')}`;
      const { cdp, targetId } = await openTab(debugPort, url);
      // Wait for pdf.js ESM + WASM ready
      for (let i = 0; i < 80; i++) {
        const ok = await cdp.eval(`typeof load === 'function' && !!window.PJLIB`, false);
        if (ok) break;
        await new Promise(r => setTimeout(r, 300));
      }
      await cdp.eval(`(async () => { await window.PJLIB; await WR; })()`, true);
      await setFileInput(cdp, '#fi', path.join(TEST_DIR, file));
      // Wait for pdf loaded & first page rendered
      for (let i = 0; i < 120; i++) {
        const ok = await cdp.eval(`!!pdf && !document.getElementById('ex').disabled && !!src`, false);
        if (ok) break;
        await new Promise(r => setTimeout(r, 300));
      }
      // Wait briefly for iaAuto probe to settle
      await cdp.eval(`(async () => { if (IAP) { try { await IAP; } catch {} } })()`, true);
      const iaDetected = await cdp.eval(`!!IAM`, false);

      if (setupJs) {
        await cdp.eval(`(async () => { ${setupJs} })()`, true);
      }

      const before = snapshotDownloads();
      const rssMon = startRssMonitor(userDataDir);
      const t0 = Date.now();
      if (partRange) {
        await cdp.eval(`document.getElementById('rg2').value = ${JSON.stringify(partRange)}; exportPDF(true);`, false);
      } else {
        await cdp.eval(`exportPDF(false);`, false);
      }
      const dlPath = await waitForDownload(before, 120000);
      const elapsedMs = Date.now() - t0;
      const peakRssMB = rssMon.stop();
      const outPath = path.join(OUT_ROOT, `${id}.pdf`);
      fs.copyFileSync(dlPath, outPath);
      const msg = await cdp.eval(`document.getElementById('msg').textContent`, false);
      const meta = await cdp.eval(`({
        pages: N,
        iaMode: !!IAM,
        codec: document.getElementById('x_m').value,
        jpegQ: Number(document.getElementById('x_q').value),
        s0: S[0],
        s1: S[1] || S[0]
      })`, false);

      manifest.modules.scan[id] = {
        file,
        partRange,
        iaDetected,
        elapsedMs,
        peakRssMB,
        size: fs.statSync(outPath).size,
        path: outPath,
        msg,
        meta,
      };
      console.log(`  [${id}] ${file}: ${(fs.statSync(outPath).size/1024).toFixed(1)} KB in ${elapsedMs}ms | peakRSS=${peakRssMB}MB | IA=${meta.iaMode} | ${msg}`);
      await closeTab(debugPort, targetId, cdp);
    }

    // A1: 大页面1-17测速.pdf (17p, ALL mono + autoLevel=1 + Otsu + JBIG2 lossless)
    await runScanCase({
      id: 'A1_big17_jbig2_lossless',
      file: '大页面1-17测速.pdf',
      setupJs: `
        S.forEach(s => { s.mode = 'mono'; s.al = 1; s.thr = 'otsu'; s.dn = 0; s.eg = 0; s.rot = 0; s.mx = 0; });
        document.getElementById('x_m').value = 'jb2';
      `,
    });

    // A2: 大页面1-17测速.pdf (p1-3, mono + autoLevel=1 + JBIG2 lossy)
    await runScanCase({
      id: 'A2_big17_p1_3_jbig2_lossy',
      file: '大页面1-17测速.pdf',
      partRange: '1-3',
      setupJs: `
        S.forEach(s => { s.mode = 'mono'; s.al = 1; s.thr = 'otsu'; s.dn = 0; });
        document.getElementById('x_m').value = 'jb2l';
      `,
    });

    // A3: 大页面1-17测速.pdf (p1-3, mono + autoLevel=1 + CCITT G4)
    await runScanCase({
      id: 'A3_big17_p1_3_ccitt_g4',
      file: '大页面1-17测速.pdf',
      partRange: '1-3',
      setupJs: `
        S.forEach(s => { s.mode = 'mono'; s.al = 1; s.thr = 'otsu'; s.dn = 0; });
        document.getElementById('x_m').value = 'g4';
      `,
    });

    // A4: 黑边.pdf (mono + removeBorder=1 + autoLevel=1 + JBIG2 lossless)
    await runScanCase({
      id: 'A4_blackborder',
      file: '黑边.pdf',
      setupJs: `
        S.forEach(s => { s.mode = 'mono'; s.al = 1; s.thr = 'otsu'; s.eg = 1; s.rot = 0; s.dn = 0; });
        document.getElementById('x_m').value = 'jb2';
      `,
    });

    // A5: 压缩测试-CCITT.pdf (IA mode mono + JBIG2 lossless)
    await runScanCase({
      id: 'A5_ccitt_ia_mode',
      file: '压缩测试-CCITT.pdf',
      setupJs: `
        if (!IAM) document.getElementById('ia').click();
        await new Promise(r => setTimeout(r, 300));
        S.forEach(s => { s.mode = 'mono'; s.al = 0; s.thr = 'otsu'; s.dn = 0; });
        document.getElementById('x_m').value = 'jb2';
      `,
    });

    // A6: 大页面1-17测速.pdf default web behavior (page 1 keep color Q=60 + pages 2-3 mono)
    await runScanCase({
      id: 'A6_big17_p1_3_cover_keep',
      file: '大页面1-17测速.pdf',
      partRange: '1-3',
      setupJs: `
        // Keep v35.html exact initial state: S[0].mode='keep', al=1; S[1..].mode='mono', al=1
        document.getElementById('x_m').value = 'jb2';
        document.getElementById('x_q').value = '60';
      `,
    });

    // A7: 图像区域检测测试.pdf (p1-5, mixedMode auto + JBIG2 lossless)
    await runScanCase({
      id: 'A7_imgdetect_p1_5_mixed',
      file: '图像区域检测测试.pdf',
      partRange: '1-5',
      setupJs: `
        S.forEach(s => { s.mode = 'mono'; s.al = 1; s.thr = 'otsu'; s.mx = 1; s.mxm = 'auto'; s.dn = 0; });
        document.getElementById('x_m').value = 'jb2';
        document.getElementById('x_q').value = '60';
      `,
    });

    fs.writeFileSync(path.join(OUT_ROOT, 'manifest.json'), JSON.stringify(manifest, null, 2));
    console.log('\nWeb Oracle complete! Manifest written to', path.join(OUT_ROOT, 'manifest.json'));
  } finally {
    try { chrome.kill('SIGKILL'); } catch {}
    try { server.close(); } catch {}
    await new Promise(r => setTimeout(r, 150));
    try { fs.rmSync(userDataDir, { recursive: true, force: true }); } catch {}
  }
}

runAll().catch((err) => {
  console.error('FATAL:', err);
  process.exit(1);
});
