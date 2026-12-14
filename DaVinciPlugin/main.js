// YTD panel for DaVinci Resolve Studio (a Workflow Integration plugin).
// The YTD app does the downloading; this panel asks it for a download through files in
// ~/Library/Application Support/YTD/bridge, then imports the finished file into the open project:
// a "YTD" bin (optionally one sub-bin per video or channel), clip metadata, chapter markers,
// In/Out on the clip, and optionally onto the timeline.

const { app, BrowserWindow, ipcMain, dialog, clipboard, shell, nativeImage } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { execFile, execFileSync } = require('child_process');
const WorkflowIntegration = require('./WorkflowIntegration.node');
const { suggestFolders } = require('./suggest.js');

const PLUGIN_ID = 'com.eliyahillel.ytd';
const SUPPORT = path.join(os.homedir(), 'Library/Application Support/YTD');
const BRIDGE = path.join(SUPPORT, 'bridge');
const SETTINGS_FILE = path.join(SUPPORT, 'davinci-panel.json');
const INDEX_FILE = path.join(SUPPORT, 'davinci-index.json');
const PENDING_FILE = path.join(SUPPORT, 'davinci-pending.json');   // downloads in flight, so closing the panel doesn't lose them
const HANDLES = 2;            // seconds kept before and after a part, so it can be trimmed
const BIN = 'YTD';

let win = null;
let resolveObj = null;
const active = new Map();     // request id → { req, keyReq, project, since, imported, cached?, restored? }
let importChain = Promise.resolve();   // imports run one at a time: they move Resolve's current bin and timeline
let lastClipboard = '';

// ---------- settings and language ----------

function readJSON(file, fallback) {
    try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; }
}
function writeJSON(file, obj) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    const tmp = file + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(obj, null, 2));
    fs.renameSync(tmp, file);
}

const DEFAULTS = { kind: 'video', maxHeight: 0, codec: 'h264', audioFormat: 'm4a',
                   place: 'end', track: 1, organize: 'flat', recentOpen: true, subs: 'off', retime: 'none', scenes: 'off',
                   sceneEngine: 'resolve', folders: {} };
const RETIME = { blend: 2, flow: 3 };   // resolve.RETIME_FRAME_BLEND / RETIME_OPTICAL_FLOW
function settings() { return Object.assign({}, DEFAULTS, readJSON(SETTINGS_FILE, {})); }

/// Same language as the YTD app (re-read every 10 seconds, not on every tick).
let langCache = { at: 0, he: false };
function hebrew() {
    if (Date.now() - langCache.at < 10000) return langCache.he;
    langCache = { at: Date.now(), he: readLanguage() };
    return langCache.he;
}
function readLanguage() {
    let lang = 'system';
    try { lang = execFileSync('/usr/bin/defaults', ['read', 'local.ytdownloader', 'language']).toString().trim(); } catch {}
    if (lang === 'he') return true;
    if (lang === 'en') return false;
    return (app.getPreferredSystemLanguages?.()[0] || app.getLocale() || '').startsWith('he');
}

// ---------- Resolve ----------

async function getResolve() {
    if (resolveObj) return resolveObj;
    const ok = await WorkflowIntegration.InitializePromise(PLUGIN_ID);
    if (!ok) return null;
    resolveObj = WorkflowIntegration.GetResolvePromise();
    return resolveObj;
}

async function currentProject() {
    const r = await getResolve();
    if (!r) return null;
    const pm = await r.GetProjectManager();
    return pm ? await pm.GetCurrentProject() : null;
}

/// What the panel shows at the top: project, timeline, playhead, video tracks.
async function context() {
    const p = await currentProject();
    if (!p) return { ok: false };
    const name = await p.GetName();
    const tl = await p.GetCurrentTimeline();
    let timeline = null, videoTracks = 1, audioTracks = 1;
    if (tl) {
        timeline = detectingOn != null ? detectingOn : await tl.GetName();   // not the temporary detection timeline
        videoTracks = (await tl.GetTrackCount('video')) || 1;
        audioTracks = (await tl.GetTrackCount('audio')) || 1;
    }
    const s = settings();
    // the folder: the one chosen for this project, else the best guess from where its media live, else Downloads
    const guesses = await suggestions().catch(() => []);
    const fallback = defaultFolder(name);
    const custom = s.folders[name] || null;
    const folder = custom || (guesses[0] && guesses[0].folder) || fallback;
    const options = [];
    const add = (f, extra) => { if (f && !options.some((o) => o.folder === f)) options.push(Object.assign({ folder: f }, extra)); };
    if (custom) add(custom, { kind: 'custom' });
    for (const g of guesses) add(g.folder, { kind: 'guess', count: g.reason.count, total: g.reason.total });
    add(fallback, { kind: 'downloads' });
    return { ok: true, project: name, timeline, videoTracks, audioTracks, folder, custom: !!custom, options: options.slice(0, 4) };
}

function defaultFolder(project) {
    const safe = (project || 'Project').replace(/[\/:]/g, '-');
    return path.join(os.homedir(), 'Downloads/YTD/DaVinci', safe);
}

async function existingSub(parent, name) {
    for (const f of (await parent.GetSubFolderList()) || []) {
        if ((await f.GetName()) === name) return f;
    }
    return null;
}
async function subFolder(mp, parent, name) {
    return (await existingSub(parent, name)) || (await mp.AddSubFolder(parent, name));
}

/// A clip already in the YTD bin tree that points at this file.
async function findClip(folder, file) {
    for (const c of (await folder.GetClipList()) || []) {
        if ((await c.GetClipProperty('File Path')) === file) return c;
    }
    for (const f of (await folder.GetSubFolderList()) || []) {
        const c = await findClip(f, file);
        if (c) return c;
    }
    return null;
}

function tcToFrames(tc, fps) {
    const n = Math.round(fps);
    const p = (tc || '').split(/[:;]/).map(Number);
    if (p.length !== 4 || p.some(isNaN)) return null;
    let frames = ((p[0] * 3600 + p[1] * 60 + p[2]) * n) + p[3];
    if ((tc || '').includes(';')) {       // drop-frame (29.97 / 59.94): frame numbers are skipped every minute but the tenth
        const minutes = p[0] * 60 + p[1];
        frames -= Math.round(n / 15) * (minutes - Math.floor(minutes / 10));
    }
    return frames;
}

function prettyDate(d) { return d && d.length === 8 ? `${d.slice(6)}/${d.slice(4, 6)}/${d.slice(0, 4)}` : ''; }

// ---------- scene cuts: DaVinci's own detection ----------

/// Runs Resolve's "Detect Scene Cuts" on the clip (srcStart..srcEnd, in clip frames) in a timeline of its own,
/// then returns to the timeline that was open and deletes the temporary one.
/// Returns the clip frames where a new shot starts, or { error } when it couldn't run.
let detectingOn = null;        // the timeline that was open while detection runs in a temporary one
async function resolveCuts(p, mp, clip, srcStart, srcEnd, say, L) {
    const orig = await p.GetCurrentTimeline();
    detectingOn = orig ? await orig.GetName() : '';
    const tmp = await mp.CreateTimelineFromClips(`YTDavinci scenes ${Date.now().toString(36)}`,
        [{ mediaPoolItem: clip, startFrame: srcStart, endFrame: Math.max(srcStart, srcEnd - 1) }]);
    if (!tmp) return { error: L('DaVinci לא יצר טיימליין לזיהוי', "DaVinci couldn't make a timeline to detect in") };
    try {
        if (!(await tmp.DetectSceneCuts())) return { error: L('DaVinci לא התחיל לזהות', "DaVinci didn't start detecting") };
        // it returns at once and works in the background: wait for it, showing its progress
        const limit = Date.now() + Math.max(120, (srcEnd - srcStart) / 2) * 1000;
        for (;;) {
            const st = (await p.GetDetectSceneCutsStatus()) || {};
            if (st.JobStatus === 'Complete' || st.JobStatus === 'Inactive') break;
            if (st.JobStatus === 'Cancelled') return { error: L('הזיהוי בוטל', 'Detection was cancelled') };
            if (Date.now() > limit) return { error: L('הזיהוי לקח יותר מדי זמן', 'Detection took too long') };
            if (st.CompletionPercentage != null) say(L(`DaVinci מזהה סצנות… ${st.CompletionPercentage}%`, `DaVinci is finding scene cuts… ${st.CompletionPercentage}%`));
            await new Promise((r) => setTimeout(r, 400));
        }
        const cuts = [];
        for (const it of (await tmp.GetItemListInTrack('video', 1)) || []) cuts.push(await it.GetSourceStartFrame());
        return cuts.sort((x, y) => x - y).slice(1);       // the first item starts the clip, not a cut
    } finally {
        if (orig) await p.SetCurrentTimeline(orig);
        await mp.DeleteTimelines([tmp]);
        detectingOn = null;
    }
}

/// The alternative to DaVinci's detection: ffmpeg's scene score, set sensitive (owner: rather a few cuts too many
/// than one too few). Same input and output as resolveCuts. Runs in the background, nothing in Resolve changes.
const SCENE_THRESHOLD = 0.2;
function ffmpegPath() {
    // the standalone YTD carries its own ffmpeg; otherwise Homebrew's
    return ['/Applications/YTD.app/Contents/Resources/bin/ffmpeg', path.join(os.homedir(), 'Applications/YTD.app/Contents/Resources/bin/ffmpeg'),
            '/opt/homebrew/bin/ffmpeg', '/usr/local/bin/ffmpeg', '/usr/bin/ffmpeg'].find((f) => fs.existsSync(f));
}
function ffmpegCuts(file, fps, srcStart, srcEnd, L) {
    const ff = ffmpegPath();
    if (!ff) return Promise.resolve({ error: L('ffmpeg לא נמצא', 'ffmpeg was not found') });
    const from = srcStart / fps, dur = Math.max(0, (srcEnd - srcStart) / fps);
    const args = ['-hide_banner', '-nostats', '-ss', String(from), '-t', String(dur), '-i', file,
                  // 0:V = real video only: YTD embeds the YouTube thumbnail as a picture stream, which must not be analysed
                  '-map', '0:V:0', '-an', '-sn', '-dn',
                  '-vf', `scale=320:-2,select='gt(scene,${SCENE_THRESHOLD})',showinfo`, '-f', 'null', '-'];
    return new Promise((res) => {
        execFile(ff, args, { timeout: Math.max(120, dur) * 1000, maxBuffer: 64 * 1024 * 1024 }, (err, _out, errText) => {
            if (err && !errText) return res({ error: String(err.message || err) });
            const cuts = [];
            for (const m of String(errText).matchAll(/pts_time:([\d.]+)/g)) cuts.push(srcStart + Math.round(parseFloat(m[1]) * fps));
            if (err && !cuts.length) return res({ error: L('ffmpeg נכשל', 'ffmpeg failed') });
            res(cuts.sort((x, y) => x - y));
        });
    });
}

// ---------- subtitles ----------

function srtTime(t) {
    const ms = Math.max(0, Math.round(t * 1000));
    const p2 = (n) => String(n).padStart(2, '0');
    return `${p2(Math.floor(ms / 3600000))}:${p2(Math.floor(ms / 60000) % 60)}:${p2(Math.floor(ms / 1000) % 60)},${String(ms % 1000).padStart(3, '0')}`;
}
function parseTime(t) {
    const m = /(\d+):(\d+):(\d+)[,.](\d+)/.exec(t);
    return m ? (+m[1]) * 3600 + (+m[2]) * 60 + (+m[3]) + (+m[4].padEnd(3, '0').slice(0, 3)) / 1000 : null;
}
/// Reads an SRT into cues { a, b, text }. Cues are found by their timing line, not by blank lines:
/// YouTube's automatic subtitles have lines holding only a space inside a cue.
function readSrt(text) {
    const cues = [];
    const lines = text.replace(/^﻿/, '').replace(/\r/g, '').split('\n');
    let cur = null;
    for (let i = 0; i < lines.length; i++) {
        const line = lines[i];
        if (line.includes('-->')) {
            const [a, b] = line.split('-->').map(parseTime);
            // the cue number on the line before belongs to this cue, not to the previous one's text
            if (cur && cur.lines.length && /^\s*\d+\s*$/.test(cur.lines[cur.lines.length - 1])) cur.lines.pop();
            cur = a == null || b == null ? null : { a, b, lines: [] };
            if (cur) cues.push(cur);
        } else if (cur) {
            cur.lines.push(line);
        }
    }
    for (const c of cues) c.lines = c.lines.map((l) => l.trim()).filter(Boolean);
    return cues;
}

/// Subtitle cues, cleaned up. YouTube's automatic subtitles "roll": every cue shows the previous line again
/// above a new one, with a 10ms cue in between holding only the old line. Here each line appears once,
/// from when it first shows until the next line comes.
function parseSrt(text) {
    const raw = readSrt(text);
    const out = [];
    let shown = [];                                  // the lines on screen in the previous cue
    for (const c of raw) {
        let lines = c.lines;
        // drop the lines carried over from the previous cue (the longest tail of it that starts this one)
        for (let k = Math.min(shown.length, lines.length); k > 0; k--) {
            if (shown.slice(-k).every((l, i) => l === lines[i])) { lines = lines.slice(k); break; }
        }
        shown = c.lines;
        const prev = out[out.length - 1];
        if (!lines.length) {                         // nothing new: the previous line just stays longer
            if (prev && c.a - prev.b < 0.05) prev.b = Math.max(prev.b, c.b);
            continue;
        }
        const body = lines.join('\n');
        if (prev && prev.text === body && c.a - prev.b < 0.05) { prev.b = Math.max(prev.b, c.b); continue; }
        if (prev && prev.b > c.a) prev.b = c.a;      // one line at a time, never two on top of each other
        out.push({ a: c.a, b: c.b, text: body });
    }
    return out.filter((c) => c.b - c.a > 0.04);
}
/// The subtitle files yt-dlp wrote next to the video: <name>.<lang>.srt
function findSubs(file) {
    const dir = path.dirname(file);
    const base = path.basename(file, path.extname(file));
    const out = [];
    let names = [];
    try { names = fs.readdirSync(dir); } catch {}
    for (const n of names) {
        if (!n.startsWith(base + '.') || !n.endsWith('.srt')) continue;
        const lang = n.slice(base.length + 1, -4);
        if (/^[A-Za-z]{2,3}(-[A-Za-z0-9]+)*$/.test(lang)) out.push({ lang, file: path.join(dir, n) });
    }
    return out.sort((x, y) => (x.lang === 'he' ? -1 : y.lang === 'he' ? 1 : x.lang.localeCompare(y.lang)));
}
function langName(code, L) {
    const names = { he: L('עברית', 'Hebrew'), iw: L('עברית', 'Hebrew'), en: 'English' };
    return names[code.split('-')[0]] || code;
}
/// The cues between from..to (seconds in the file), moved so `from` is 0. Written next to the video, in .ytdavinci.
function cutSrt(sub, from, to, tag) {
    const cues = parseSrt(fs.readFileSync(sub.file, 'utf8'))
        .filter((c) => c.b > from && c.a < to)
        .map((c) => ({ a: Math.max(0, c.a - from), b: Math.min(to, c.b) - from, text: c.text }));
    if (!cues.length) return null;
    const dir = path.join(path.dirname(sub.file), '.ytdavinci');
    fs.mkdirSync(dir, { recursive: true });
    const out = path.join(dir, `${path.basename(sub.file, '.srt')}.${tag}.srt`);
    fs.writeFileSync(out, cues.map((c, i) => `${i + 1}\n${srtTime(c.a)} --> ${srtTime(c.b)}\n${c.text}\n`).join('\n'));
    return { file: out, first: cues[0].a, last: cues[cues.length - 1].b };
}
async function poolItem(mp, bin, folder, file) {
    const have = await findClip(folder, file);
    if (have) return have;
    await mp.SetCurrentFolder(bin);
    const items = await mp.ImportMedia([file]);
    return items && items[0];
}
async function itemIDs(tl, type) {
    const ids = new Set();
    const n = (await tl.GetTrackCount(type)) || 0;
    for (let t = 1; t <= n; t++) for (const it of (await tl.GetItemListInTrack(type, t)) || []) ids.add(await it.GetUniqueId());
    return ids;
}
/// First track of this type, from `from` up, with nothing between a and b; adds one if all are taken.
/// `also`: a second type that must be free on the same track number (a video clip's own audio).
async function freeTrack(tl, type, from, a, b, also = null) {
    const count = (await tl.GetTrackCount(type)) || 0;
    const alsoCount = also ? ((await tl.GetTrackCount(also)) || 0) : 0;
    const busy = async (kind, t) => {
        for (const it of (await tl.GetItemListInTrack(kind, t)) || []) {
            if ((await it.GetStart()) < b && (await it.GetEnd()) > a) return true;
        }
        return false;
    };
    for (let t = Math.max(1, Math.min(from, count)); t <= count; t++) {
        if (await busy(type, t)) continue;
        if (also && t <= alsoCount && (await busy(also, t))) continue;
        return { track: t, added: false };
    }
    await tl.AddTrack(type);
    return { track: count + 1, added: true };
}
/// Puts one language's subtitles on a subtitle track under the clip (start..end on the timeline).
async function placeSubs(mp, tl, bin, top, sub, from, to, start, end, tfps, L) {
    const cut = cutSrt(sub, from, to, `${Math.round(from * 1000)}-${Math.round(to * 1000)}`);
    if (!cut) return false;
    const item = await poolItem(mp, bin, top, cut.file);
    if (!item) return false;
    const before = await itemIDs(tl, 'subtitle');
    await mp.AppendToTimeline([{ mediaPoolItem: item }]);        // Resolve puts subtitles after everything…
    const fresh = [];
    const n = (await tl.GetTrackCount('subtitle')) || 0;
    for (let t = 1; t <= n; t++) {
        for (const it of (await tl.GetItemListInTrack('subtitle', t)) || []) {
            if (!before.has(await it.GetUniqueId())) fresh.push(it);
        }
    }
    if (!fresh.length) return false;
    const at = start + Math.round(cut.first * tfps);
    // …so move them under the clip, on a subtitle track that is free there (the new items themselves don't count)
    const freshIDs = new Set(); for (const it of fresh) freshIDs.add(await it.GetUniqueId());
    let track = null, added = false;
    for (let t = 1; t <= n && track == null; t++) {
        let busy = false;
        for (const it of (await tl.GetItemListInTrack('subtitle', t)) || []) {
            if (freshIDs.has(await it.GetUniqueId())) continue;
            if ((await it.GetStart()) < end && (await it.GetEnd()) > start) { busy = true; break; }
        }
        if (!busy) track = t;
    }
    if (track == null) { await tl.AddTrack('subtitle'); track = n + 1; added = true; }
    const moved = await tl.MoveItems(fresh, { startFrame: at, trackIndex: track });
    if (added) await tl.SetTrackName('subtitle', track, langName(sub.lang, L));
    return !!moved;
}

/// Brings a finished download into the project. Returns a short note for the panel.
async function importIntoProject(st, req, say = () => {}) {
    const he = hebrew();
    const L = (h, e) => (he ? h : e);
    const p = await currentProject();
    if (!p) return { ok: false, note: L('אין פרויקט פתוח ב-DaVinci', 'No project is open in DaVinci') };
    const mp = await p.GetMediaPool();
    const root = await mp.GetRootFolder();
    const top = await subFolder(mp, root, BIN);
    let clip = await findClip(top, st.file);
    const reused = !!clip;
    // the bin for this download; a clip that is already in the project doesn't get a new, empty bin
    const binName = req.organize === 'video' ? (st.title || 'Video').slice(0, 80)
                  : req.organize === 'channel' && st.uploader ? st.uploader.slice(0, 80) : null;
    let bin = top;
    if (binName) bin = reused ? ((await existingSub(top, binName)) || top) : await subFolder(mp, top, binName);
    if (!clip) {
        await mp.SetCurrentFolder(bin);
        const items = await mp.ImportMedia([st.file]);
        clip = items && items[0];
        if (!clip) return { ok: false, note: L('DaVinci לא הצליח לייבא את הקובץ', "DaVinci couldn't import the file") };

        // where it came from, searchable in the media pool
        const desc = [st.title, st.uploader, prettyDate(st.uploadDate)].filter(Boolean).join(' · ');
        await clip.SetMetadata({ Comments: st.url, Description: desc, Keywords: st.uploader || '' });
        await clip.SetThirdPartyMetadata({ 'YTD URL': st.url, 'YTD Video ID': st.videoID || '' });

        // chapters → markers, counted from where the downloaded part begins
        const fps = parseFloat(await clip.GetClipProperty('FPS')) || 25;
        const offset = st.rangeStart || 0;
        const end = st.rangeEnd || st.duration || Infinity;
        for (const ch of st.chapters || []) {
            if (ch.start < offset || ch.start >= end) continue;
            await clip.AddMarker(Math.round((ch.start - offset) * fps), 'Blue', ch.title || '', '', 1);
        }
    }

    // a part: In/Out on the part itself, the handles stay outside it
    const fps = parseFloat(await clip.GetClipProperty('FPS')) || 25;
    let inF = null, outF = null;
    if (req.start != null && st.rangeStart != null) {
        inF = Math.max(0, Math.round((req.start - st.rangeStart) * fps));
        if (req.end != null) outF = Math.max(inF + 1, Math.round((req.end - st.rangeStart) * fps));
        await clip.SetMarkInOut(inF, outF != null ? outF : inF + 1);
    }

    // what happened, as short facts (the panel shows each with an icon) and warnings
    const facts = [], warns = [];
    const fact = (i, t, tip) => facts.push({ i, t, tip });
    let placedItems = [];
    const srcEnd = outF != null ? outF : (parseInt(await clip.GetClipProperty('Frames')) || 0);
    const srcStart = inF || 0;
    const tl = await p.GetCurrentTimeline();
    const tfps = tl ? (parseFloat(await tl.GetSetting('timelineFrameRate')) || fps) : fps;

    // scene cuts: markers on the clip, and the clip cut into its shots on the timeline
    let cutFrames = [];
    if (req.scenes && req.scenes !== 'off' && st.kind !== 'audio') {
        const ff = req.sceneEngine === 'ffmpeg';
        say(ff ? L('ffmpeg מזהה חיתוכים…', 'ffmpeg is finding cuts…') : L('DaVinci מזהה סצנות…', 'DaVinci is finding scene cuts…'));
        const cuts = await (ff ? ffmpegCuts(st.file, fps, srcStart, srcEnd, L) : resolveCuts(p, mp, clip, srcStart, srcEnd, say, L))
            .catch((e) => ({ error: String(e && e.message || e) }));
        if (cuts.error) {
            warns.push(L('זיהוי הסצנות נכשל: ', 'Scene detection failed: ') + cuts.error);
        } else {
            const minLen = Math.round(fps * 0.4);      // a "shot" shorter than this is a flash or a false cut, not a shot
            let last = srcStart;
            for (const f of cuts) {
                if (f - last >= minLen && srcEnd - f >= minLen) { cutFrames.push(f); last = f; }
            }
            for (const f of cutFrames) await clip.AddMarker(f, 'Cyan', L('חיתוך', 'Cut'), '', 1);
            if (cutFrames.length) fact('scenes', String(cutFrames.length + 1), L('שוטים', 'Shots'));
            else warns.push(L('לא נמצאו חיתוכים — שוט רציף', 'No cuts found — one continuous shot'));
        }
    }

    if (req.place !== 'pool') {
        if (!tl) {
            warns.push(L('אין טיימליין פתוח — נשאר ב-Media Pool', 'No open timeline — kept in the Media Pool'));
        } else {
            // one clip, or one per shot when cutting
            const bounds = req.scenes === 'cut' ? [srcStart, ...cutFrames, srcEnd] : [srcStart, srcEnd];
            const parts = [];
            for (let i = 0; i + 1 < bounds.length; i++) {
                const info = { mediaPoolItem: clip, startFrame: bounds[i], endFrame: bounds[i + 1] };
                if (bounds.length === 2 && inF == null) delete info.startFrame;
                if (bounds.length === 2 && outF == null) delete info.endFrame;
                parts.push(info);
            }
            let track = null;
            if (req.place === 'playhead') {
                const rec = tcToFrames(await tl.GetCurrentTimecode(), tfps);
                if (rec != null) {
                    // Resolve won't place a clip over another one: use the first free track from the chosen one up
                    const type = st.kind === 'audio' ? 'audio' : 'video';
                    const len = Math.max(1, Math.round((srcEnd - srcStart) * tfps / fps));
                    track = (await freeTrack(tl, type, req.track || 1, rec, rec + len, type === 'video' ? 'audio' : null)).track;
                    let at = rec;
                    for (const info of parts) {      // one by one, each right after the previous (no rounding gaps)
                        const items = await mp.AppendToTimeline([Object.assign(info, { recordFrame: at, trackIndex: track })]);
                        if (!items || !items.length) break;
                        placedItems.push(items[0]);
                        at = await items[0].GetEnd();
                    }
                }
            } else {
                placedItems = (await mp.AppendToTimeline(parts)) || [];
            }
            if (!placedItems.length) warns.push(L('DaVinci לא הכניס לטיימליין', "DaVinci didn't add it to the timeline"));
            else if (req.place === 'playhead') fact('playhead', (st.kind === 'audio' ? 'A' : 'V') + (track || 1), L('בנקודת הסמן', 'At the playhead'));
            else fact('end', L('סוף', 'End'), L('בסוף הטיימליין', 'At the end of the timeline'));
        }
    }
    // video items only (AppendToTimeline also returns the linked audio)
    const videoItems = [];
    for (const it of placedItems) {
        const pos = it.GetPosition ? await it.GetPosition() : null;
        if (!pos || pos.trackType !== 'audio') videoItems.push(it);
    }
    const placedItem = videoItems[0] || null;
    let placedStart = null, placedEnd = null;
    for (const it of videoItems) {
        const a = await it.GetStart(), b = await it.GetEnd();
        placedStart = placedStart == null ? a : Math.min(placedStart, a);
        placedEnd = placedEnd == null ? b : Math.max(placedEnd, b);
    }

    // frame rate: a clip whose rate doesn't fit the timeline's stutters unless Resolve blends the frames
    if (videoItems.length && st.kind !== 'audio' && fps && tfps) {     // only matters on the timeline
        const r = fps / tfps;
        const fits = Math.abs(fps - tfps) < 0.01 || (r > 1.9 && Math.abs(r - Math.round(r)) < 0.01);
        if (!fits) {
            const show = (n) => String(Math.round(n * 1000) / 1000);
            let smoothed = false;
            if (RETIME[req.retime]) for (const it of videoItems) smoothed = (await it.SetProperty('RetimeProcess', RETIME[req.retime])) || smoothed;
            if (smoothed) fact('retime', `${show(fps)}→${show(tfps)}`, req.retime === 'flow' ? 'Optical Flow' : 'Frame Blend');
            else warns.push(L(`${show(fps)}fps בטיימליין ${show(tfps)}fps — התנועה עלולה לקפוץ`, `${show(fps)}fps on a ${show(tfps)}fps timeline — motion may stutter`));
        }
    }

    // subtitles: into the bin always, and under the clip when it went onto the timeline
    if (req.subs && req.subs !== 'off' && st.kind !== 'audio') {
        const subs = findSubs(st.file);
        const done = [];
        // yt-dlp's subtitles follow the whole video; the file may start later (a part)
        const offset = st.rangeStart || 0;
        const fromSec = offset + (inF || 0) / fps, toSec = offset + srcEnd / fps;
        for (const sub of subs) {
            let ok = false;
            if (placedItem) {
                try {
                    ok = await placeSubs(mp, tl, bin, top, sub, fromSec, toSec, placedStart, placedEnd, tfps, L);
                } catch {}
            } else {
                const whole = cutSrt(sub, offset, Infinity, `clip-${Math.round(offset * 1000)}`);
                ok = !!(whole && (await poolItem(mp, bin, top, whole.file)));
            }
            if (ok) done.push(langName(sub.lang, L));
        }
        if (done.length) fact('cc', done.join(', '), L('כתוביות', 'Subtitles'));
        else warns.push(L('אין כתוביות לסרטון הזה', 'This video has no subtitles'));
    }

    await mp.SetCurrentFolder(bin);
    await mp.SetSelectedClip(clip);
    const where = bin === top ? BIN : `${BIN} › ${await bin.GetName()}`;
    facts.unshift({ i: 'bin', t: where, tip: reused ? L('כבר היה בפרויקט', 'Already in the project') : L('נכנס ל-Media Pool', 'Added to the Media Pool') });
    return { ok: true, facts, warn: warns.join('\n'), note: '' };
}

// ---------- the bridge to the YTD app ----------

function launchYTD() {
    return new Promise((res) => execFile('/usr/bin/open', ['-g', '-b', 'local.ytdownloader'], (err) => res(!err)));
}

function sendToYTD(obj) {
    const dir = path.join(BRIDGE, 'jobs');
    fs.mkdirSync(dir, { recursive: true });
    const tmp = path.join(dir, `.${obj.id}.tmp`);
    fs.writeFileSync(tmp, JSON.stringify(obj));
    fs.renameSync(tmp, path.join(dir, `${obj.id}.json`));
}

function readStatus(id) { return readJSON(path.join(BRIDGE, 'status', `${id}.json`), null); }

/// What identifies a download for reuse. Only what changes the file counts: an audio download doesn't
/// depend on the video quality, and scene cuts are worked out each time.
function indexKey(r) {
    const audio = r.kind === 'audio';
    return [r.url, r.kind, audio ? '' : r.maxHeight, audio ? '' : r.codec, audio ? r.audioFormat : '', r.start ?? '', r.end ?? ''].join('|')
        + (r.subs && r.subs !== 'off' ? '|subs:' + r.subs : '');
}
/// Keys written before the one above (every field, whatever the kind).
function legacyKey(r) {
    return [r.url, r.kind, r.maxHeight, r.codec, r.audioFormat, r.start ?? '', r.end ?? ''].join('|')
        + (r.subs && r.subs !== 'off' ? '|subs:' + r.subs : '');
}
function keyFields(r) {
    return { url: r.url, kind: r.kind, maxHeight: r.maxHeight, codec: r.codec, audioFormat: r.audioFormat,
             start: r.start, end: r.end, subs: r.subs && r.subs !== 'off' ? r.subs : undefined };
}
function newID() { return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`; }

/// Downloads YTD is still working on, kept on disk: reopening the panel picks them up again.
function savePending() {
    const out = {};
    for (const [id, a] of active) if (!a.cached) out[id] = { req: a.req, keyReq: a.keyReq, project: a.project, started: a.started };
    try { writeJSON(PENDING_FILE, out); } catch {}
}
function loadPending() {
    const list = [];
    for (const [id, a] of Object.entries(readJSON(PENDING_FILE, {}))) {
        if (!a || !a.req || Date.now() - (a.started || 0) > 12 * 3600 * 1000) continue;
        active.set(id, Object.assign(a, { since: Date.now(), imported: false, restored: true }));
        list.push({ id, url: a.req.url });
    }
    // status files nobody is waiting for (the panel was closed long ago)
    try {
        const dir = path.join(BRIDGE, 'status');
        for (const n of fs.readdirSync(dir)) {
            const f = path.join(dir, n);
            if (n.endsWith('.json') && !active.has(n.slice(0, -5)) && Date.now() - fs.statSync(f).mtimeMs > 48 * 3600 * 1000) fs.unlinkSync(f);
        }
    } catch {}
    savePending();
    return list;
}
let restoredRows = [];

async function download(_e, req) {
    const he = hebrew();
    const L = (h, e) => (he ? h : e);
    const ctx = await context().catch(() => ({ ok: false }));
    if (!ctx.ok) return { ok: false, error: L('אין פרויקט פתוח ב-DaVinci', 'No project is open in DaVinci') };
    const id = newID();
    const full = Object.assign({}, req, { id, outDir: ctx.folder, handles: HANDLES });
    const entry = { req: full, keyReq: keyFields(full), project: ctx.project, since: Date.now(), started: Date.now(), imported: false };

    // the same download into the same project already exists: no need to fetch it again
    const index = readJSON(INDEX_FILE, {});
    const prev = index[ctx.project + '|' + indexKey(full)] || index[ctx.project + '|' + legacyKey(full)];
    if (prev && prev.file && fs.existsSync(prev.file)) {
        active.set(id, Object.assign(entry, { cached: prev }));
        return { ok: true, id };
    }
    if (!(await launchYTD())) return { ok: false, error: L('YTD לא מותקן במחשב', "YTD isn't installed on this Mac") };
    try {
        sendToYTD({ id, url: req.url, kind: req.kind, maxHeight: req.maxHeight, codec: req.codec,
                    audioFormat: req.audioFormat, outDir: ctx.folder,
                    start: req.start, end: req.end, handles: req.start != null ? HANDLES : undefined,
                    subs: req.kind === 'audio' ? 'off' : (req.subs || 'off') });
    } catch (err) {
        return { ok: false, error: L('לא הצלחתי לשלוח ל-YTD: ', "Couldn't send it to YTD: ") + err.message };
    }
    active.set(id, entry);
    savePending();
    return { ok: true, id };
}

function send(job) { if (win && !win.isDestroyed()) win.webContents.send('ytd:job', job); }
function dropStatus(id) { try { fs.unlinkSync(path.join(BRIDGE, 'status', `${id}.json`)); } catch {} }

/// The file is on disk: it goes into the recent list whatever happens next.
function remember(a, st) {
    if (!st.file) return;
    const index = readJSON(INDEX_FILE, {});
    const key = (a.project || '') + '|' + indexKey(a.keyReq || a.req);
    // `at` puts it at the top of the recent list; `req` is what was asked for (the part, the format)
    index[key] = Object.assign({}, index[key], { file: st.file, title: st.title, url: st.url,
        uploader: st.uploader, uploadDate: st.uploadDate, videoID: st.videoID, chapters: st.chapters,
        rangeStart: st.rangeStart, rangeEnd: st.rangeEnd, duration: st.duration, kind: st.kind, thumbnail: st.thumbnail,
        at: Date.now(), req: keyFields(a.keyReq || a.req) });
    try { writeJSON(INDEX_FILE, index); } catch {}
    if (win && !win.isDestroyed()) win.webContents.send('ytd:recentChanged');
}

/// A finished download: into the project it was asked for.
async function finish(id, a, st) {
    const he = hebrew();
    const L = (h, e) => (he ? h : e);
    remember(a, st);
    let r;
    const ctx = await context().catch(() => ({ ok: false }));
    if (ctx.ok && a.project && ctx.project !== a.project) {
        // another project was opened meanwhile: don't drop the file into the wrong one
        r = { ok: true, facts: [],
              warn: L(`"${a.project}" כבר לא פתוח — הקובץ לא נכנס לפרויקט. אפשר להוסיף מהאחרונים.`,
                      `"${a.project}" is no longer open — not added. Add it from Recent.`) };
    } else {
        send(Object.assign({}, st, { state: 'importing', detail: L('מכניס לפרויקט…', 'Adding to the project…') }));
        try { r = await importIntoProject(st, a.req, (detail) => send(Object.assign({}, st, { state: 'importing', detail }))); }
        catch (err) { r = { ok: false, note: L('הייבוא נכשל: ', 'Import failed: ') + (err && err.message || err) }; }
        if (!r.ok) r.note += L(' · אפשר לנסות שוב מהאחרונים', ' · try again from Recent');
    }
    send(Object.assign({}, st, { state: r.ok ? 'imported' : 'failed', detail: r.note || '', facts: r.facts || [], warn: r.warn }));
    dropStatus(id);
    active.delete(id);
    savePending();
}

function poll() {
    const he = hebrew();
    const L = (h, e) => (he ? h : e);
    for (const [id, a] of active) {
        if (a.imported) continue;                    // waiting for, or in, its import
        const st = a.cached ? Object.assign({}, a.cached, { id, state: 'done' }) : readStatus(id);
        if (!st) {
            if (Date.now() - a.since > 20000) {
                // a download picked up from an earlier panel session that YTD no longer knows: just forget it
                if (!a.restored) send({ id, state: 'failed',
                    detail: L('YTD לא ענה. ודא שהוא מעודכן לגרסה האחרונה.', "YTD didn't answer. Make sure it's up to date.") });
                else send({ id, state: 'failed', detail: L('ההורדה הופסקה כש-YTD נסגר', 'The download stopped when YTD was closed') });
                active.delete(id);
                savePending();
            }
            continue;
        }
        if (st.state === 'done') {
            a.imported = true;
            send(Object.assign({}, st, { state: 'importing', detail: L('ממתין לייבוא…', 'Waiting to import…') }));
            importChain = importChain.then(() => finish(id, a, st)).catch(() => {});
            continue;
        }
        send(st);
        if (st.state === 'failed' || st.state === 'cancelled') {
            dropStatus(id);
            active.delete(id);
            savePending();
        }
    }
}

// ---------- where to save: guessed from where the project's media live ----------

const MEDIA_WEIGHT = { 'Video': 1, 'Video + Audio': 1, 'Audio': 0.5, 'Still': 0.3 };
let suggestCache = { project: null, at: 0, list: [] };

/// Every media file in the media pool (the YTD bin aside: those are our own downloads).
async function poolFiles(folder, out, depth = 0) {
    for (const c of (await folder.GetClipList()) || []) {
        const props = (await c.GetClipProperty()) || {};
        const w = MEDIA_WEIGHT[props.Type];
        if (w && props['File Path']) out.push({ path: props['File Path'], weight: w });
    }
    for (const f of (await folder.GetSubFolderList()) || []) {
        if (depth === 0 && (await f.GetName()) === BIN) continue;
        await poolFiles(f, out, depth + 1);
    }
    return out;
}

/// The nearest folder on the way up that exists can be written to (the YTD folder itself is created later).
function canCreate(dir) {
    for (let d = dir; d !== '/'; d = path.dirname(d)) {
        if (fs.existsSync(d)) { try { fs.accessSync(d, fs.constants.W_OK); return true; } catch { return false; } }
    }
    return false;
}

async function suggestions() {
    const p = await currentProject();
    if (!p) return [];
    const name = await p.GetName();
    if (suggestCache.project === name && Date.now() - suggestCache.at < 120000) return suggestCache.list;
    const mp = await p.GetMediaPool();
    const files = (await poolFiles(await mp.GetRootFolder(), []))
        .filter((f) => fs.existsSync(path.dirname(f.path)));       // a drive that isn't connected is no place to save
    const list = suggestFolders(files, { home: os.homedir(), exclude: [path.join(os.homedir(), 'Downloads/YTD')] })
        .filter((s) => canCreate(s.folder));
    suggestCache = { project: name, at: Date.now(), list };
    return list;
}

function useFolder(project, folder) {
    const s = settings();
    s.folders[project] = folder;
    writeJSON(SETTINGS_FILE, s);
}

// ---------- recent downloads ----------

/// What was downloaded through the panel (any project), newest first, only files that still exist.
function recent() {
    const index = readJSON(INDEX_FILE, {});
    const all = [];
    for (const [key, e] of Object.entries(index)) {
        if (!e.file || !fs.existsSync(e.file)) continue;
        let req = e.req;
        if (!req) {      // older entries: project|url|kind|height|codec|audio|start|end
            const k = key.split('|');
            const num = (v) => (v === '' || v == null ? undefined : Number(v));
            req = { url: k[1], kind: k[2], maxHeight: num(k[3]), codec: k[4], audioFormat: k[5], start: num(k[6]), end: num(k[7]) };
        }
        let at = e.at;
        if (!at) { try { at = fs.statSync(e.file).mtimeMs; } catch { at = 0; } }
        all.push({ key, req, title: e.title || path.basename(e.file), file: e.file, uploader: e.uploader || '', thumbnail: e.thumbnail,
                   kind: e.kind || req.kind, start: req.start, end: req.end, project: key.split('|')[0], at });
    }
    // newest first; the same file and part only once
    const seen = new Set();
    return all.sort((x, y) => y.at - x.at).filter((r) => {
        const k = r.file + '|' + (r.start ?? '') + '|' + (r.end ?? '');
        if (seen.has(k)) return false;
        seen.add(k);
        return true;
    }).slice(0, 40);
}

/// Brings a recent download into the open project again, with the panel's current choices.
async function again(_e, key, choices) {
    const he = hebrew();
    const L = (h, e) => (he ? h : e);
    const ctx = await context().catch(() => ({ ok: false }));
    if (!ctx.ok) return { ok: false, error: L('אין פרויקט פתוח ב-DaVinci', 'No project is open in DaVinci') };
    const e = readJSON(INDEX_FILE, {})[key];
    if (!e || !e.file || !fs.existsSync(e.file)) return { ok: false, error: L('הקובץ כבר לא קיים', 'The file is no longer there') };
    const r = recent().find((x) => x.key === key);
    if (!r) return { ok: false, error: L('הקובץ כבר לא קיים', 'The file is no longer there') };
    const id = newID();
    // what was downloaded keeps its own identity (so the list entry moves to the top);
    // where and how it goes into the project follows the panel's current choices
    const req = Object.assign({}, choices, r.req, { kind: r.kind, id, subs: choices && choices.subs });
    active.set(id, { req, keyReq: keyFields(r.req), project: ctx.project, since: Date.now(), imported: false, cached: e });
    return { ok: true, id, title: e.title };
}

/// A picture of the file (the embedded cover, or a frame), from macOS's Quick Look. Cached; null for none.
const thumbCache = new Map();
async function fileThumb(file) {
    if (!file || !fs.existsSync(file)) return null;
    if (thumbCache.has(file)) return thumbCache.get(file);
    let url = null;
    try {
        const img = await nativeImage.createThumbnailFromPath(file, { width: 192, height: 108 });
        if (img && !img.isEmpty()) url = img.toDataURL();
    } catch {}
    thumbCache.set(file, url);
    return url;
}

/// A small blue square to show under the pointer while dragging a file out.
function dragIcon() {
    const n = 28, buf = Buffer.alloc(n * n * 4);
    for (let i = 0; i < n * n; i++) buf.set([0xf6, 0x7c, 0x2f, 0xff], i * 4);    // BGRA
    return nativeImage.createFromBitmap(buf, { width: n, height: n });
}

// ---------- window ----------

function looksLikeLink(t) { return /^https?:\/\/\S+$/i.test((t || '').trim()); }
/// A link on the clipboard that the panel hasn't offered yet.
function freshLink() {
    const t = clipboard.readText().trim();
    if (!looksLikeLink(t) || t === lastClipboard) return null;
    lastClipboard = t;
    return t;
}

function createWindow() {
    win = new BrowserWindow({
        width: 440, height: 680, minWidth: 380, minHeight: 480,
        title: 'YTDavinci', backgroundColor: '#1c1c1e', useContentSize: true,
        // keep the list and progress live while DaVinci's window covers the panel
        webPreferences: { preload: path.join(__dirname, 'preload.js'), backgroundThrottling: false },
    });
    win.setMenu(null);
    win.on('close', () => app.quit());
    // a link copied elsewhere fills in when you come back to the panel
    win.on('focus', () => { const t = freshLink(); if (t) win.webContents.send('ytd:clipboard', t); });
    win.loadFile('index.html');
}

app.whenReady().then(() => {
    // the panel runs as its own app (Electron): give it the YTDavinci icon in the Dock and the app switcher
    const icon = path.join(__dirname, 'icon.png');
    if (fs.existsSync(icon) && app.dock) app.dock.setIcon(nativeImage.createFromPath(icon));
    restoredRows = loadPending();
    // the page asks for these once it is ready (the window's first focus comes before that)
    ipcMain.handle('ytd:init', () => ({ hebrew: hebrew(), settings: settings(), pending: restoredRows, link: freshLink() }));
    ipcMain.handle('ytd:context', () => context().catch(() => ({ ok: false })));
    ipcMain.handle('ytd:download', download);
    ipcMain.handle('ytd:cancel', (_e, id) => {
        const a = active.get(id);
        if (a && !a.cached && !a.imported) { try { sendToYTD({ id: `${id}-c`, url: '', outDir: '', cancel: true, target: id }); } catch {} }
        return true;
    });
    ipcMain.handle('ytd:saveSettings', (_e, s) => { writeJSON(SETTINGS_FILE, Object.assign(settings(), s)); return true; });
    ipcMain.handle('ytd:chooseFolder', async () => {
        const ctx = await context().catch(() => ({ ok: false }));
        if (!ctx.ok) return null;
        const r = await dialog.showOpenDialog(win, { properties: ['openDirectory', 'createDirectory'], defaultPath: ctx.folder });
        if (r.canceled || !r.filePaths[0]) return null;
        useFolder(ctx.project, r.filePaths[0]);
        return r.filePaths[0];
    });
    ipcMain.handle('ytd:recent', () => recent());
    ipcMain.handle('ytd:thumb', (_e, file) => fileThumb(file));
    ipcMain.handle('ytd:suggest', () => suggestions().catch(() => []));
    ipcMain.handle('ytd:useFolder', async (_e, folder) => {
        const ctx = await context().catch(() => ({ ok: false }));
        if (!ctx.ok || !folder) return false;
        useFolder(ctx.project, folder);
        return true;
    });
    ipcMain.handle('ytd:again', again);
    ipcMain.on('ytd:drag', (e, file) => { if (file && fs.existsSync(file)) e.sender.startDrag({ file, icon: dragIcon() }); });
    ipcMain.handle('ytd:reveal', (_e, p) => { if (p) shell.showItemInFolder(p); return true; });
    createWindow();
    setInterval(() => { try { poll(); } catch {} }, 500);
});

app.on('window-all-closed', () => app.quit());
app.on('quit', () => { try { WorkflowIntegration.CleanUp(); } catch {} });
