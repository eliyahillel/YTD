// YTD panel for DaVinci Resolve Studio (a Workflow Integration plugin).
// The YTD app does the downloading; this panel asks it for a download through files in
// YTD's own folder (bridge/, see platform.js), then imports the finished file into the open project:
// a "YTD" bin (optionally one sub-bin per video or channel), clip metadata, chapter markers,
// In/Out on the clip, and optionally onto the timeline.

const { app, BrowserWindow, ipcMain, dialog, clipboard, shell, nativeImage } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { execFile } = require('child_process');
const { SUPPORT, appLanguage, autoPaste, ffmpegPath, launchYTD, samePath, isRoot, safeFolder } = require('./platform.js');
const WorkflowIntegration = require('./WorkflowIntegration.node');
const { suggestFolders } = require('./suggest.js');
const { tcToFrames, prettyDate, srtTime, parseSrt, indexKey, legacyKey, keyFields, clipFrames, ratesFit, subtitleFiles } = require('./helpers.js');

const PLUGIN_ID = 'com.eliyahillel.ytd';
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
    const lang = appLanguage();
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
    return path.join(os.homedir(), 'Downloads', 'YTD', 'DaVinci', safeFolder(project));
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
        if (samePath(await c.GetClipProperty('File Path'), file)) return c;
    }
    for (const f of (await folder.GetSubFolderList()) || []) {
        const c = await findClip(f, file);
        if (c) return c;
    }
    return null;
}

// ---------- scene cuts: DaVinci's own detection ----------

/// Runs Resolve's "Detect Scene Cuts" on the clip (srcStart..srcEnd, in clip frames) in a timeline of its own,
/// then returns to the timeline that was open and deletes the temporary one.
/// Returns the clip frames where a new shot starts, or { error } when it couldn't run.
let detectingOn = null;        // the timeline that was open while detection runs in a temporary one
async function resolveCuts(p, mp, clip, srcStart, srcEnd, say, L) {
    const orig = await p.GetCurrentTimeline();
    detectingOn = orig ? await orig.GetName() : '';
    let tmp = null;
    try {
        tmp = await mp.CreateTimelineFromClips(`YTDavinci scenes ${Date.now().toString(36)}`,
            [{ mediaPoolItem: clip, startFrame: srcStart, endFrame: srcEnd }]);
        if (!tmp) return { error: L('DaVinci לא יצר טיימליין לזיהוי', "DaVinci couldn't make a timeline to detect in") };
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
        if (orig && tmp) await p.SetCurrentTimeline(orig);
        if (tmp) await mp.DeleteTimelines([tmp]);
        detectingOn = null;
    }
}

/// The alternative to DaVinci's detection: ffmpeg's scene score, set sensitive (owner: rather a few cuts too many
/// than one too few). Same input and output as resolveCuts. Runs in the background, nothing in Resolve changes.
const SCENE_THRESHOLD = 0.2;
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

/// The subtitle files yt-dlp wrote next to the video: <name>.<lang>.srt
function findSubs(file) {
    const dir = path.dirname(file);
    const base = path.basename(file, path.extname(file));
    let names = [];
    try { names = fs.readdirSync(dir); } catch {}
    return subtitleFiles(base, names).map((s) => ({ lang: s.lang, file: path.join(dir, s.name) }));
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
/// First track of this type, from `from` up, with nothing between a and b; adds track(s) if needed (or if user asked for count+1).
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
    const start = Math.max(1, from);
    for (let t = start; t <= count; t++) {
        if (await busy(type, t)) continue;
        if (also && t <= alsoCount && (await busy(also, t))) continue;
        return { track: t, added: false };
    }
    let next = Math.max(count + 1, start);
    while (also && next <= alsoCount && (await busy(also, next))) next++;
    for (let t = count + 1; t <= next; t++) await tl.AddTrack(type);
    return { track: next, added: true };
}
/// The items that are really on the timeline: when the place is taken Resolve can return an item with nothing in it.
async function placed(items) {
    const out = [];
    for (const it of items || []) if (it && (await it.GetStart()) != null) out.push(it);
    return out;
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
    let moved = false;
    try { moved = !!(tl.MoveItems && (await tl.MoveItems(fresh, { startFrame: at, trackIndex: track }))); } catch {}
    if (!moved) {
        // Don't leave stranded subtitles appended at the end of the timeline if MoveItems failed or is unsupported
        try { if (tl.DeleteClips) await tl.DeleteClips(fresh, false); } catch {}
        return false;
    }
    if (added) await tl.SetTrackName('subtitle', track, langName(sub.lang, L));
    return true;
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
    const totalFrames = clipFrames(await clip.GetClipProperty('Frames'), await clip.GetClipProperty('Duration'), fps);
    let inF = null, outF = null;
    if (req.start != null && st.rangeStart != null) {
        inF = Math.max(0, Math.round((req.start - st.rangeStart) * fps));
        if (req.end != null) outF = Math.max(inF + 1, Math.round((req.end - st.rangeStart) * fps));
        const markOut = outF != null ? Math.max(inF, outF - 1) : (totalFrames > 0 ? Math.max(inF, totalFrames - 1) : null);
        if (markOut != null) await clip.SetMarkInOut(inF, markOut);
    }

    // what happened, as short facts (the panel shows each with an icon) and warnings
    const facts = [], warns = [];
    const fact = (i, t, tip) => facts.push({ i, t, tip });
    let placedItems = [];
    const srcEnd = outF != null ? outF : totalFrames;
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
            // one clip, or one per shot when cutting (Resolve's endFrame is exclusive)
            const bounds = req.scenes === 'cut' ? [srcStart, ...cutFrames, srcEnd] : [srcStart, srcEnd];
            const parts = [];
            for (let i = 0; i + 1 < bounds.length; i++) {
                const info = { mediaPoolItem: clip, startFrame: bounds[i], endFrame: bounds[i + 1] };
                // the whole clip needs neither; one without the other is ignored by Resolve, which then places all of it
                if (bounds.length === 2 && (srcEnd <= srcStart || (inF == null && outF == null))) { delete info.startFrame; delete info.endFrame; }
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
                        const items = await placed(await mp.AppendToTimeline([Object.assign(info, { recordFrame: at, trackIndex: track })]));
                        if (!items.length) break;
                        placedItems.push(items[0]);
                        at = await items[0].GetEnd();
                    }
                }
            } else {
                placedItems = await placed(await mp.AppendToTimeline(parts));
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
        if (!ratesFit(fps, tfps)) {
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

function sendToYTD(obj) {
    const dir = path.join(BRIDGE, 'jobs');
    fs.mkdirSync(dir, { recursive: true });
    const tmp = path.join(dir, `.${obj.id}.tmp`);
    fs.writeFileSync(tmp, JSON.stringify(obj));
    fs.renameSync(tmp, path.join(dir, `${obj.id}.json`));
}

function readStatus(id) { return readJSON(path.join(BRIDGE, 'status', `${id}.json`), null); }
function newID() { return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`; }
function pidAlive(pid) {
    if (!pid || typeof pid !== 'number') return true;
    try { process.kill(pid, 0); return true; } catch (e) { return e.code !== 'ESRCH'; }
}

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
        list.push({ id, url: a.req.url, kind: a.req.kind, req: a.req });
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
    if (!(await launchYTD())) return { ok: false, error: L('YTD לא מותקן במחשב', "YTD isn't installed on this computer") };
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

/// The file is on disk: it goes into the recent list whatever happens next (capped at 200 entries).
function remember(a, st) {
    if (!st.file) return;
    const index = readJSON(INDEX_FILE, {});
    const key = (a.project || '') + '|' + indexKey(a.keyReq || a.req);
    // `at` puts it at the top of the recent list; `req` is what was asked for (the part, the format)
    index[key] = Object.assign({}, index[key], { file: st.file, title: st.title, url: st.url,
        uploader: st.uploader, uploadDate: st.uploadDate, videoID: st.videoID, chapters: st.chapters,
        rangeStart: st.rangeStart, rangeEnd: st.rangeEnd, duration: st.duration, kind: st.kind, thumbnail: st.thumbnail,
        at: Date.now(), req: keyFields(a.keyReq || a.req) });
    const entries = Object.entries(index);
    if (entries.length > 200) {
        entries.sort((x, y) => (y[1].at || 0) - (x[1].at || 0));
        const trimmed = Object.fromEntries(entries.slice(0, 200));
        try { writeJSON(INDEX_FILE, trimmed); } catch {}
    } else {
        try { writeJSON(INDEX_FILE, index); } catch {}
    }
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
        // If YTD crashed or was killed mid-download, its status file stays "running" with a dead PID: detect immediately
        if (['fetching', 'queued', 'running', 'processing'].includes(st.state) && st.pid && !pidAlive(st.pid)) {
            send(Object.assign({}, st, { state: 'failed', detail: L('ההורדה הופסקה כש-YTD נסגר', 'The download stopped when YTD was closed') }));
            dropStatus(id);
            active.delete(id);
            savePending();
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
    for (let d = dir; !isRoot(d); d = path.dirname(d)) {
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
    const list = suggestFolders(files, { home: os.homedir(), exclude: [path.join(os.homedir(), 'Downloads', 'YTD')] })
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
        const req = parseEntryReq(key, e);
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

function parseEntryReq(key, e) {
    if (e.req) return e.req;
    const k = key.split('|');
    const num = (v) => (v === '' || v == null ? undefined : Number(v));
    return { url: k[1], kind: k[2], maxHeight: num(k[3]), codec: k[4], audioFormat: k[5], start: num(k[6]), end: num(k[7]) };
}

/// Brings a recent download into the open project again, with the panel's current choices.
async function again(_e, key, choices) {
    const he = hebrew();
    const L = (h, e) => (he ? h : e);
    const ctx = await context().catch(() => ({ ok: false }));
    if (!ctx.ok) return { ok: false, error: L('אין פרויקט פתוח ב-DaVinci', 'No project is open in DaVinci') };
    const e = readJSON(INDEX_FILE, {})[key];
    if (!e || !e.file || !fs.existsSync(e.file)) return { ok: false, error: L('הקובץ כבר לא קיים', 'The file is no longer there') };
    const origReq = parseEntryReq(key, e);
    const kind = e.kind || origReq.kind;
    const id = newID();
    // what was downloaded keeps its own identity (so the list entry moves to the top);
    // where and how it goes into the project follows the panel's current choices
    const req = Object.assign({}, choices, origReq, { kind, id, subs: choices && choices.subs });
    active.set(id, { req, keyReq: keyFields(origReq), project: ctx.project, since: Date.now(), imported: false, cached: e });
    return { ok: true, id, title: e.title };
}

/// A picture of the file (the embedded cover, or a frame), from the system's own thumbnails. Cached (up to 80); null for none.
const thumbCache = new Map();
async function fileThumb(file) {
    if (!file || !fs.existsSync(file)) return null;
    if (thumbCache.has(file)) return thumbCache.get(file);
    let url = null;
    try {
        const img = await nativeImage.createThumbnailFromPath(file, { width: 192, height: 108 });
        if (img && !img.isEmpty()) url = img.toDataURL();
    } catch {}
    if (thumbCache.size >= 80) thumbCache.delete(thumbCache.keys().next().value);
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
async function freshLink() {
    const t = (await clipboard.readText()).trim();             // newer versions of Electron answer later, older ones at once
    if (!looksLikeLink(t) || t === lastClipboard) return null;
    lastClipboard = t;
    return autoPaste() ? t : null;
}

function createWindow() {
    win = new BrowserWindow({
        width: 440, height: 680, minWidth: 380, minHeight: 480,
        title: 'YTDavinci', icon: path.join(__dirname, 'icon.png'), backgroundColor: '#1c1c1e', useContentSize: true,
        // keep the list and progress live while DaVinci's window covers the panel
        webPreferences: { preload: path.join(__dirname, 'preload.js'), backgroundThrottling: false },
    });
    win.setMenu(null);
    win.on('close', () => app.quit());
    // a link copied elsewhere fills in when you come back to the panel
    win.on('focus', async () => { const t = await freshLink(); if (t && !win.isDestroyed()) win.webContents.send('ytd:clipboard', t); });
    win.loadFile('index.html');
}

app.whenReady().then(() => {
    // the panel runs as its own app (Electron): the YTDavinci icon in the Dock, or a taskbar button of its own
    if (app.dock) app.dock.setIcon(nativeImage.createFromPath(path.join(__dirname, 'icon.png')));
    else app.setAppUserModelId?.('com.eliyahillel.ytd.panel');
    restoredRows = loadPending();
    // the page asks for these once it is ready (the window's first focus comes before that)
    ipcMain.handle('ytd:init', async () => ({ hebrew: hebrew(), settings: settings(), pending: restoredRows, link: await freshLink().catch(() => null) }));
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
    ipcMain.handle('ytd:reveal', (_e, p) => {
        if (!p) return true;
        // A project's YTD folder isn't created until the first download; walk up to the nearest existing folder
        let target = p;
        while (target && !isRoot(target) && !fs.existsSync(target)) target = path.dirname(target);
        if (target && fs.existsSync(target)) {
            if (fs.statSync(target).isDirectory() && target !== p) shell.openPath(target);
            else shell.showItemInFolder(target);
        }
        return true;
    });
    createWindow();
    setInterval(() => { try { poll(); } catch {} }, 500);
});

app.on('window-all-closed', () => app.quit());
app.on('quit', () => { try { WorkflowIntegration.CleanUp(); } catch {} });
