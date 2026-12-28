// Pure helpers for YTDavinci (timecode, SRT parsing/deduplication, reuse keys) — unit-tested directly via Node.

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

function prettyDate(d) {
    return d && d.length === 8 ? `${d.slice(6)}/${d.slice(4, 6)}/${d.slice(0, 4)}` : '';
}

function srtTime(t) {
    const ms = Math.max(0, Math.round(t * 1000));
    const p2 = (n) => String(n).padStart(2, '0');
    return `${p2(Math.floor(ms / 3600000))}:${p2(Math.floor(ms / 60000) % 60)}:${p2(Math.floor(ms / 1000) % 60)},${String(ms % 1000).padStart(3, '0')}`;
}

function parseTime(t) {
    const m = /(\d+):(\d+):(\d+)[,.](\d+)/.exec(t);
    return m ? (+m[1]) * 3600 + (+m[2]) * 60 + (+m[3]) + (+m[4].padEnd(3, '0').slice(0, 3)) / 1000 : null;
}

/// Reads an SRT into cues { a, b, lines }. Cues are found by their timing line, not by blank lines:
/// YouTube's automatic subtitles have lines holding only a space inside a cue.
function readSrt(text) {
    const cues = [];
    const lines = text.replace(/^\uFEFF/, '').replace(/\r/g, '').split('\n');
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
    // only YouTube's automatic format rolls: about half its cues are the 10ms ones. In any other file a line that
    // comes twice was said twice.
    const rolling = raw.filter((c) => c.b - c.a <= 0.05).length > raw.length * 0.2;
    let shown = [];                                  // the lines on screen in the previous cue
    for (const c of raw) {
        let lines = c.lines;
        // drop the lines carried over from the previous cue (the longest tail of it that starts this one)
        for (let k = rolling ? Math.min(shown.length, lines.length) : 0; k > 0; k--) {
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

/// A clip's length in its own frames. Resolve gives no "Frames" for audio files, only a duration.
function clipFrames(frames, duration, fps) {
    return parseInt(frames) || tcToFrames(duration, fps) || 0;
}

/// Whether a clip plays evenly in a timeline: the same rate, or one a whole multiple of the other (60 in 30, 30 in 60).
function ratesFit(fps, timeline) {
    const r = Math.max(fps, timeline) / Math.min(fps, timeline);
    return Math.abs(fps - timeline) < 0.01 || (r > 1.9 && Math.abs(r - Math.round(r)) < 0.01);
}

/// The subtitle files that belong to a video called `base`: <base>.<lang>.srt, Hebrew first.
function subtitleFiles(base, names) {
    const he = (l) => /^(he|iw)(-|$)/.test(l);
    return names.filter((n) => n.startsWith(base + '.') && n.endsWith('.srt'))
        .map((name) => ({ name, lang: name.slice(base.length + 1, -4) }))
        .filter((s) => /^[A-Za-z]{2,3}(-[A-Za-z0-9_-]+)*$/.test(s.lang))
        .sort((x, y) => (he(y.lang) - he(x.lang)) || x.lang.localeCompare(y.lang));
}

module.exports = { tcToFrames, prettyDate, srtTime, parseTime, readSrt, parseSrt, indexKey, legacyKey, keyFields, clipFrames, ratesFit, subtitleFiles };
