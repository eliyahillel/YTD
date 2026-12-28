// Guesses where a project's YTD folder belongs, from where the project's other media live.
// Pure: takes file paths, returns suggestions. main.js feeds it the media pool's file paths.

const path = require('path');

// Folder names that hold one kind of media; a YTD folder goes next to them, not inside.
const MEDIA_DIR = /^(\d+[\s._-]*)?(footage|media|video|videos|clips|rushes|raw|camera|cam|cam[\s_-]?[a-d]|[a-d][\s_-]?cam|audio|music|sound|sfx|graphics|gfx|stock|assets|import|source|sources|צילומים|חומרים|חומר גלם|וידאו|סרטונים|מדיה|אודיו|מוזיקה|גרפיקה)$/i;

/// Folders too general to be "the project folder". `P`: whose path rules (tests pass Windows's on any computer).
function tooGeneral(dir, home, P = path) {
    const same = (a, b) => a.toLowerCase() === b.toLowerCase(), p = P.resolve(dir), root = P.parse(p).root;
    if (same(p, home) || same(p, P.dirname(home))) return true;
    if (P.sep === '/') {
        if (/^\/Volumes\/[^/]+$/.test(p)) return false;           // a whole drive for the project is fine
        if (p.split('/').length <= 2) return true;                 // "/", "/Volumes", "/tmp"
    } else {
        if (p === root) return same(root, P.parse(home).root);    // a whole drive is fine, but not the system's
        if (same(P.dirname(p), root) && /^(windows|program files( \(x86\))?|programdata|users|\$recycle\.bin)$/i.test(P.basename(p))) return true;
    }
    const personal = /^(desktop|documents|downloads|videos|movies|pictures|music|onedrive.*|library|appdata)$/i;
    if (same(P.dirname(p), home) && personal.test(P.basename(p))) return true;
    // OneDrive often holds the Desktop and Documents folders
    if (personal.test(P.basename(p)) && /^onedrive/i.test(P.basename(P.dirname(p))) && same(P.dirname(P.dirname(p)), home)) return true;
    return ['AppData', 'Library'].some((d) => p.toLowerCase().startsWith((P.join(home, d) + P.sep).toLowerCase()));
}

/// files: [{ path, weight }]  →  [{ folder, reason: { kind, count, total, name } }], best first, at most `max`.
function suggestFolders(files, { home, exclude = [], max = 3, P = path } = {}) {
    const keep = files.filter((f) => f.path && P.isAbsolute(f.path) && !exclude.some((x) => f.path.toLowerCase().startsWith((x + P.sep).toLowerCase())));
    const total = keep.reduce((n, f) => n + f.weight, 0);
    if (!total) return [];

    // weight of every folder that holds media, directly or below it
    const below = new Map(), direct = new Map();
    for (const f of keep) {
        const d = P.dirname(f.path);
        direct.set(d, (direct.get(d) || 0) + f.weight);
        for (let a = d; ; a = P.dirname(a)) {
            below.set(a, (below.get(a) || 0) + f.weight);
            if (P.dirname(a) === a) break;
        }
    }

    /// The YTD folder for media living under `dir`: next to the topmost footage-type folder on the way
    /// (Doc/Footage/CamA → Doc/YTD), otherwise inside `dir`.
    const ytdFor = (dir) => {
        let top = null;
        for (let a = dir; !tooGeneral(a, home, P); a = P.dirname(a)) {
            if (MEDIA_DIR.test(P.basename(a)) && !tooGeneral(P.dirname(a), home, P)) top = a;
            if (P.dirname(a) === a) break;                 // the top of a drive
        }
        return P.join(top ? P.dirname(top) : dir, 'YTD');
    };

    const out = [];
    // reason.name: the folder the YTD folder goes into (the project folder), for the panel's explanation
    const add = (folder, reason) => {
        if (!out.some((o) => o.folder === folder)) out.push({ folder, reason: Object.assign(reason, { name: P.basename(P.dirname(folder)) }) });
    };

    // 1. the deepest folder holding most of the media (70%+): the project folder
    const deepest = (share) => {
        let best = null;
        for (const [dir, w] of below) {
            if (w < total * share || tooGeneral(dir, home, P)) continue;
            if (!best || dir.length > best.length) best = dir;
        }
        return best;
    };
    const main = deepest(0.7);
    if (main) add(ytdFor(main), { kind: 'project', count: Math.round(below.get(main)), total: Math.round(total), name: P.basename(main) });

    // 2. media split between places (two drives, two folders): each place with a quarter or more
    const roots = [...below.entries()]
        .filter(([dir, w]) => w >= total * 0.25 && !tooGeneral(dir, home, P))
        // only the deepest folder of a chain that holds the same media (Drive › Project › Footage → Footage)
        .filter(([dir, w]) => ![...below.entries()].some(([c, cw]) => cw === w && c !== dir && P.dirname(c) === dir))
        .sort((a, b) => b[1] - a[1]);
    for (const [dir, w] of roots) add(ytdFor(dir), { kind: 'part', count: Math.round(w), total: Math.round(total), name: P.basename(dir) });

    // 3. the folder with the most files directly in it
    const busiest = [...direct.entries()].sort((a, b) => b[1] - a[1])[0];
    if (busiest && !tooGeneral(busiest[0], home, P)) {
        add(ytdFor(busiest[0]), { kind: 'busiest', count: Math.round(busiest[1]), total: Math.round(total), name: P.basename(busiest[0]) });
    }
    return out.slice(0, max);
}

module.exports = { suggestFolders, MEDIA_DIR };
