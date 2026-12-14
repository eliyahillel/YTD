// Guesses where a project's YTD folder belongs, from where the project's other media live.
// Pure: takes file paths, returns suggestions. main.js feeds it the media pool's file paths.

const path = require('path');

// Folder names that hold one kind of media; a YTD folder goes next to them, not inside.
const MEDIA_DIR = /^(\d+[\s._-]*)?(footage|media|video|videos|clips|rushes|raw|camera|cam|cam[\s_-]?[a-d]|[a-d][\s_-]?cam|audio|music|sound|sfx|graphics|gfx|stock|assets|import|source|sources|צילומים|חומרים|חומר גלם|וידאו|סרטונים|מדיה|אודיו|מוזיקה|גרפיקה)$/i;

/// Folders too general to be "the project folder".
function tooGeneral(dir, home) {
    const p = path.resolve(dir);
    if (p === '/' || p === '/Users' || p === '/Volumes' || p === home) return true;
    if (/^\/Volumes\/[^/]+$/.test(p)) return false;            // a whole drive for the project is fine
    if (path.dirname(p) === home && /^(Desktop|Documents|Downloads|Movies|Pictures|Music|Library)$/.test(path.basename(p))) return true;
    if (p.startsWith(home + '/Library')) return true;
    return p.split('/').length <= 2;
}

/// files: [{ path, weight }]  →  [{ folder, reason: { kind, count, total, name } }], best first, at most `max`.
function suggestFolders(files, { home, exclude = [], max = 3 } = {}) {
    const keep = files.filter((f) => f.path && path.isAbsolute(f.path) && !exclude.some((x) => f.path.startsWith(x + '/')));
    const total = keep.reduce((n, f) => n + f.weight, 0);
    if (!total) return [];

    // weight of every folder that holds media, directly or below it
    const below = new Map(), direct = new Map();
    for (const f of keep) {
        const d = path.dirname(f.path);
        direct.set(d, (direct.get(d) || 0) + f.weight);
        for (let a = d; ; a = path.dirname(a)) {
            below.set(a, (below.get(a) || 0) + f.weight);
            if (a === '/') break;
        }
    }

    /// The YTD folder for media living under `dir`: next to the topmost footage-type folder on the way
    /// (Doc/Footage/CamA → Doc/YTD), otherwise inside `dir`.
    const ytdFor = (dir) => {
        let top = null;
        for (let a = dir; !tooGeneral(a, home); a = path.dirname(a)) {
            if (MEDIA_DIR.test(path.basename(a)) && !tooGeneral(path.dirname(a), home)) top = a;
        }
        return path.join(top ? path.dirname(top) : dir, 'YTD');
    };

    const out = [];
    // reason.name: the folder the YTD folder goes into (the project folder), for the panel's explanation
    const add = (folder, reason) => {
        if (!out.some((o) => o.folder === folder)) out.push({ folder, reason: Object.assign(reason, { name: path.basename(path.dirname(folder)) }) });
    };

    // 1. the deepest folder holding most of the media (70%+): the project folder
    const deepest = (share) => {
        let best = null;
        for (const [dir, w] of below) {
            if (w < total * share || tooGeneral(dir, home)) continue;
            if (!best || dir.length > best.length) best = dir;
        }
        return best;
    };
    const main = deepest(0.7);
    if (main) add(ytdFor(main), { kind: 'project', count: Math.round(below.get(main)), total: Math.round(total), name: path.basename(main) });

    // 2. media split between places (two drives, two folders): each place with a quarter or more
    const roots = [...below.entries()]
        .filter(([dir, w]) => w >= total * 0.25 && !tooGeneral(dir, home))
        // only the deepest folder of a chain that holds the same media (Drive › Project › Footage → Footage)
        .filter(([dir, w]) => ![...below.entries()].some(([c, cw]) => cw === w && c !== dir && path.dirname(c) === dir))
        .sort((a, b) => b[1] - a[1]);
    for (const [dir, w] of roots) add(ytdFor(dir), { kind: 'part', count: Math.round(w), total: Math.round(total), name: path.basename(dir) });

    // 3. the folder with the most files directly in it
    const busiest = [...direct.entries()].sort((a, b) => b[1] - a[1])[0];
    if (busiest && !tooGeneral(busiest[0], home)) {
        add(ytdFor(busiest[0]), { kind: 'busiest', count: Math.round(busiest[1]), total: Math.round(total), name: path.basename(busiest[0]) });
    }
    return out.slice(0, max);
}

module.exports = { suggestFolders, MEDIA_DIR };
