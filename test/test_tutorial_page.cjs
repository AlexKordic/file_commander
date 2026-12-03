'use strict';
// Checks the published tutorial page (docs/tutorial) in real browser engines before it is committed: the page loads
// without errors; the movie has the timeline's size and length, no sound track when the course is silent, and its
// captions; seeking to a step shows exactly the recorded frame; a played step stops at its end; a #step= link selects
// without playing; colors decode as FFmpeg decodes them; and the page fits its four layouts without sideways scrolling.
//
//   node test/test_tutorial_page.cjs --site docs/tutorial --report report.json [--browsers chromium,firefox,webkit] [--full]
//
// Playwright is found through NODE_PATH and its browsers through PLAYWRIGHT_BROWSERS_PATH (tutorial_media publish sets
// both). By default a dozen steps are sampled, which keeps a run short on battery; --full checks every step.
const http = require('node:http'), fs = require('node:fs'), path = require('node:path'), {execFileSync} = require('node:child_process');

const args = {browsers: 'chromium,firefox,webkit', full: false};
for (let i = 2; i < process.argv.length; i++) {
  const a = process.argv[i];
  if (a === '--full') args.full = true;
  else if (a.startsWith('--')) args[a.slice(2)] = process.argv[++i];
}
if (!args.site || !args.report) {
  console.error('usage: test_tutorial_page.cjs --site DIR --report FILE [--browsers list] [--full]');
  process.exit(2);
}
const site = path.resolve(args.site), movie = path.join(site, 'tutorial.mp4');
const playwright = require('playwright');

const TYPES = {'.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.mp4': 'video/mp4', '.vtt': 'text/vtt',
               '.jpg': 'image/jpeg', '.png': 'image/png', '.json': 'application/json', '.svg': 'image/svg+xml', '.woff2': 'font/woff2'};
// Static files with byte ranges, as GitHub Pages serves them, on 127.0.0.1 only.
function serve(root) {
  const server = http.createServer((req, res) => {
    const url = decodeURIComponent(new URL(req.url, 'http://x').pathname);
    const file = path.join(root, url.endsWith('/') ? url + 'index.html' : url);
    if (!file.startsWith(root)) { res.writeHead(403); return res.end(); }
    let stat;
    try { stat = fs.statSync(file); } catch { res.writeHead(404); return res.end(); }
    const type = TYPES[path.extname(file)] || 'application/octet-stream', range = /bytes=(\d*)-(\d*)/.exec(req.headers.range || '');
    if (range) {
      const start = range[1] ? Number(range[1]) : stat.size - Number(range[2]);
      const end = Math.min(range[1] && range[2] ? Number(range[2]) : stat.size - 1, stat.size - 1);
      res.writeHead(206, {'Content-Type': type, 'Accept-Ranges': 'bytes', 'Content-Range': `bytes ${start}-${end}/${stat.size}`, 'Content-Length': end - start + 1});
      return fs.createReadStream(file, {start, end}).pipe(res);
    }
    res.writeHead(200, {'Content-Type': type, 'Accept-Ranges': 'bytes', 'Content-Length': stat.size});
    fs.createReadStream(file).pipe(res);
  });
  return new Promise(ok => server.listen(0, '127.0.0.1', () => ok({server, base: `http://127.0.0.1:${server.address().port}`})));
}

// The timeline the page reads, without running its script here.
function timeline() {
  const source = fs.readFileSync(path.join(site, 'timeline.js'), 'utf8');
  const window = {};
  new Function('window', source)(window);
  return window.tutorialTimeline;
}

// Every frame's presentation time in the movie (ticks of 1/90000 s), and its size.
function frames() {
  const out = JSON.parse(execFileSync('ffprobe', ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'packet=pts:stream=width,height,time_base',
                                                   '-of', 'json', movie], {maxBuffer: 1 << 28}).toString());
  const [num, den] = out.streams[0].time_base.split('/').map(Number);
  return {times: out.packets.map(p => p.pts * num / den).sort((a, b) => a - b), width: out.streams[0].width, height: out.streams[0].height};
}

// A decoded frame as RGBA, from FFmpeg, which honors the movie's color tags.
function reference(time, width, height) {
  return execFileSync('ffmpeg', ['-v', 'error', '-ss', time.toFixed(6), '-i', movie, '-frames:v', '1', '-f', 'rawvideo', '-pix_fmt', 'rgba', '-'],
                      {maxBuffer: width * height * 4 + 1024});
}

function sample(steps) {
  if (args.full || steps.length <= 12) return steps;
  const picked = new Set([0, steps.length - 1]);
  for (let i = 1; picked.size < 12; i++) picked.add(Math.round(i * (steps.length - 1) / 11));
  return [...picked].sort((a, b) => a - b).map(i => steps[i]);
}

function chromiumExecutable() {
  // Chrome for Testing decodes H.264; Playwright's own Chromium build may not.
  const root = process.env.PLAYWRIGHT_BROWSERS_PATH;
  if (!root) return undefined;
  for (const folder of fs.readdirSync(root).filter(n => n.startsWith('chromium-'))) {
    for (const arch of ['chrome-mac-arm64', 'chrome-mac', 'chrome-mac-x64']) {
      const app = path.join(root, folder, arch, 'Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing');
      if (fs.existsSync(app)) return app;
    }
  }
  return undefined;
}

(async () => {
  const data = timeline(), media = frames(), problems = [], results = [];
  const expected = t => { const times = media.times; let lo = 0, hi = times.length - 1;
    while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (times[mid] <= t + 1e-6) lo = mid; else hi = mid - 1; } return lo; };
  const steps = sample(data.steps);
  const targets = steps.flatMap(s => [s.start_ns / 1e9, Math.min(s.start_ns / 1e9 + 0.4, (s.end_ns / 1e9) - 0.05)]);
  // Reference frames for the pixel checks: each target's frame and the one before it.
  const refs = {};
  for (const t of targets) for (const i of [expected(t), Math.max(0, expected(t) - 1)]) refs[i] = refs[i] || reference(media.times[i], media.width, media.height);
  const {server, base} = await serve(site);
  for (const engine of args.browsers.split(',')) {
    const report = {engine};
    const fail = text => { problems.push(`${engine}: ${text}`); };
    const options = {headless: true};
    if (engine === 'chromium') options.executablePath = chromiumExecutable();
    const browser = await playwright[engine].launch(options);
    report.version = browser.version();
    try {
      const context = await browser.newContext({viewport: {width: 1512, height: 920}});
      const page = await context.newPage(), errors = [];
      page.on('pageerror', e => errors.push(String(e)));
      await page.goto(base + '/index.html');
      await page.waitForFunction(() => !!window.tutorialPlayer);
      await page.evaluate(() => window.tutorialPlayer.ready());
      const facts = await page.evaluate(async () => {
        const v = document.getElementById('video');
        const track = [...v.textTracks].find(t => t.kind === 'captions' || t.kind === 'subtitles');
        if (track && track.mode === 'disabled') track.mode = 'hidden';
        await new Promise(ok => setTimeout(ok, 300));
        return {duration: v.duration, width: v.videoWidth, height: v.videoHeight, audio: v.audioTracks ? v.audioTracks.length : null,
                cues: track && track.cues ? track.cues.length : 0, rvfc: typeof v.requestVideoFrameCallback === 'function'};
      });
      Object.assign(report, facts);
      if (Math.abs(facts.duration - data.duration_ns / 1e9) > 0.05) fail(`duration ${facts.duration} s, timeline ${data.duration_ns / 1e9} s`);
      if (facts.width !== data.media.width || facts.height !== data.media.height) fail(`movie ${facts.width}×${facts.height}, page says ${data.media.width}×${data.media.height}`);
      if (data.media.silent && facts.audio) fail('a silent course has a sound track');
      if (!facts.cues) fail('no caption cues loaded');
      // Seeking shows exactly the recorded frame: by the presented frame's time where the engine reports it truthfully,
      // else by comparing pixels with the frame and the one before it.
      const byTime = facts.rvfc && engine !== 'firefox';
      const seeks = await page.evaluate(async ({targets, byTime, width, height}) => {
        const v = document.getElementById('video'); v.pause();
        const c = document.createElement('canvas'); c.width = width; c.height = height;
        const ctx = c.getContext('2d', {willReadFrequently: true});
        const rows = [];
        for (const t of targets) {
          const frame = byTime ? new Promise(ok => { const id = v.requestVideoFrameCallback((now, m) => ok(m.mediaTime));
            setTimeout(() => { v.cancelVideoFrameCallback(id); ok(null); }, 1500); }) : null;
          const seeked = new Promise(ok => v.addEventListener('seeked', ok, {once: true}));
          v.currentTime = t; await seeked;
          const media = frame ? await frame : null;
          let pixels = null;
          // WebKit reports no frame when the seek lands on the one already shown: then compare pixels instead.
          if (!byTime || media === null) {
            await new Promise(ok => requestAnimationFrame(() => requestAnimationFrame(ok)));
            await new Promise(ok => setTimeout(ok, 60));
            ctx.drawImage(v, 0, 0, width, height);
            pixels = Array.from(ctx.getImageData(0, 0, width, height).data.filter((_, i) => i % (4 * 97) < 3));
          }
          rows.push({t, media, pixels});
        }
        return rows;
      }, {targets, byTime, width: media.width, height: media.height});
      let exact = 0;
      const sampled = buffer => Array.from(buffer.filter((_, i) => i % (4 * 97) < 3));
      for (const row of seeks) {
        const want = expected(row.t);
        if (row.media !== null) {
          if (Math.abs(row.media - media.times[want]) < 0.0005) exact++;
          else fail(`seek to ${row.t.toFixed(3)} s shows ${row.media}, not ${media.times[want].toFixed(4)}`);
        } else {
          const a = sampled(refs[want]), b = sampled(refs[Math.max(0, want - 1)]);
          let da = 0, db = 0;
          for (let i = 0; i < row.pixels.length; i++) { da += Math.abs(row.pixels[i] - a[i]); db += Math.abs(row.pixels[i] - b[i]); }
          if (want === 0 || da <= db) exact++; else fail(`seek to ${row.t.toFixed(3)} s shows the frame before`);
        }
      }
      report.seeks = {targets: targets.length, exact, method: byTime ? 'presented frame time' : 'pixels'};
      // Colors: the frame at the first target, drawn by the browser, against FFmpeg's decode.
      const drawn = await page.evaluate(async ({t, width, height}) => {
        const v = document.getElementById('video'); v.pause();
        const seeked = new Promise(ok => v.addEventListener('seeked', ok, {once: true}));
        v.currentTime = t; await seeked;
        await new Promise(ok => requestAnimationFrame(() => requestAnimationFrame(ok)));
        await new Promise(ok => setTimeout(ok, 60));
        const c = document.createElement('canvas'); c.width = width; c.height = height;
        const ctx = c.getContext('2d', {willReadFrequently: true}); ctx.drawImage(v, 0, 0, width, height);
        return Array.from(ctx.getImageData(0, 0, width, height).data.filter((_, i) => i % (4 * 97) < 3));
      }, {t: targets[1], width: media.width, height: media.height});
      const truth = sampled(refs[expected(targets[1])]);
      // Engines smooth color differently at sharp colored edges (4:2:0 chroma), so a few edge pixels may differ a lot;
      // a misread color standard shifts every colored pixel. The mean and the 99th percentile tell the two apart.
      const differences = drawn.map((v, i) => Math.abs(v - truth[i])).sort((a, b) => a - b);
      const mean = differences.reduce((a, b) => a + b, 0) / differences.length, p99 = differences[Math.floor(differences.length * 0.99)];
      report.color = {mean_error: +mean.toFixed(2), p99_error: p99, max_error: differences[differences.length - 1]};
      if (mean > 3 || p99 > 16) fail(`colors differ from FFmpeg's decode: mean ${mean.toFixed(2)}, 99th percentile ${p99}`);
      // A played step stops at its end.
      const stops = [];
      for (const s of [steps[0], steps[Math.floor(steps.length / 2)], steps[steps.length - 1]]) {
        await page.evaluate(() => { document.getElementById('video').playbackRate = 2; });
        await page.evaluate(id => window.tutorialPlayer.playStep(id), s.id);
        await page.waitForFunction(() => window.tutorialPlayer.playing, null, {timeout: 20000});
        await page.waitForFunction(() => !window.tutorialPlayer.playing, null, {timeout: 60000});
        const stop = await page.evaluate(() => window.tutorialPlayer.lastBoundaryStop);
        const error = stop ? Math.abs(stop.error_ms) : null;
        stops.push(error);
        if (error === null || error > 100) fail(`step ${s.id} stopped ${error} ms from its end`);
      }
      report.step_stop_ms = stops;
      // A link to a step selects it without playing.
      const linked = steps[Math.floor(steps.length / 3)];
      await page.goto(base + '/index.html#step=' + encodeURIComponent(linked.id));
      await page.waitForFunction(() => !!window.tutorialPlayer);
      await page.evaluate(() => window.tutorialPlayer.ready());
      await page.waitForFunction(id => window.tutorialPlayer.selected === id, linked.id, {timeout: 5000}).catch(() => {});
      const link = await page.evaluate(() => ({selected: window.tutorialPlayer.selected, playing: window.tutorialPlayer.playing}));
      if (link.selected !== linked.id || link.playing) fail(`#step=${linked.id} selected ${link.selected}, playing ${link.playing}`);
      // The four layouts of the first publication fit without sideways scrolling.
      const layouts = [[1512, 920], [1280, 720], [1000, 760], [390, 844]];
      report.layouts = [];
      for (const [width, height] of layouts) {
        const touch = width < 500 && engine !== 'firefox';
        const narrow = await browser.newContext({viewport: {width, height}, ...(touch ? {isMobile: true, hasTouch: true} : {})});
        const p = await narrow.newPage();
        await p.goto(base + '/index.html');
        await p.waitForFunction(() => !!window.tutorialPlayer);
        const fit = await p.evaluate(() => ({scroll: document.scrollingElement.scrollWidth, width: innerWidth,
                                            video: document.getElementById('video').getBoundingClientRect().width}));
        report.layouts.push({width, height, ...fit});
        if (fit.scroll > fit.width + 1) fail(`${width}×${height} scrolls sideways (${fit.scroll} > ${fit.width})`);
        if (fit.video < 100) fail(`${width}×${height} hides the movie`);
        await narrow.close();
      }
      report.page_errors = errors;
      for (const error of errors) fail(`page error: ${error}`);
      await context.close();
    } catch (error) {
      fail(String(error.stack || error).split('\n').slice(0, 2).join(' | '));
    } finally {
      await browser.close();
    }
    results.push(report);
    console.log(`${engine} ${report.version}: ${report.seeks ? report.seeks.exact + '/' + report.seeks.targets + ' exact frames' : 'no seeks'}, `
                + `colors ${report.color ? report.color.mean_error + ' mean, ' + report.color.p99_error + ' p99' : '?'}, `
                + `step stops ${JSON.stringify((report.step_stop_ms || []).map(v => v === null ? v : Math.round(v)))} ms`);
  }
  server.close();
  const summary = {passed: problems.length === 0, engines: results.length, steps_checked: steps.length, full: args.full, problems};
  fs.writeFileSync(args.report, JSON.stringify({summary, results}, null, 1) + '\n');
  for (const problem of problems) console.log('problem: ' + problem);
  process.exit(problems.length ? 1 : 0);
})().catch(error => { console.error(error); process.exit(1); });
