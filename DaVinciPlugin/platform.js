// Everything about the panel that depends on the system: where YTD keeps its files, how to start it, paths and folders.
// The panel is one and the same on macOS and Windows; anything that has to differ belongs here (or in suggest.js).
const { execFile, execFileSync, spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const isWin = process.platform === 'win32';
/// Test runs (YTD_DATA) use a folder of their own and the Windows app's files, also on a Mac.
const TEST = process.env.YTD_DATA || null;
/// YTD's own folder: the app writes the bridge there (and, on Windows, settings.json and app.json).
const SUPPORT = TEST || (isWin ? path.join(process.env.APPDATA || path.join(os.homedir(), 'AppData', 'Roaming'), 'YTD')
                               : path.join(os.homedir(), 'Library', 'Application Support', 'YTD'));
const readJSON = (name) => { try { return JSON.parse(fs.readFileSync(path.join(SUPPORT, name), 'utf8')); } catch { return {}; } };

/// "system", "he" or "en", as chosen in YTD.
function appLanguage() {
    if (isWin || TEST) return readJSON('settings.json').language || 'system';
    try { return execFileSync('/usr/bin/defaults', ['read', 'local.ytdownloader', 'language']).toString().trim(); } catch { return 'system'; }
}

/// Whether a copied link may fill in by itself (YTD's setting, on unless it was switched off).
function autoPaste() {
    if (isWin || TEST) return readJSON('settings.json').autoPaste !== false;
    try { return execFileSync('/usr/bin/defaults', ['read', 'local.ytdownloader', 'autoPaste'], { stdio: ['ignore', 'pipe', 'ignore'] }).toString().trim() !== '0'; } catch { return true; }
}

// ---------- which YTD ----------

/// Windows: the copy of YTD that ran last says where it is; otherwise the place the installer uses.
function winApp() {
    const a = readJSON('app.json');
    if (a.exe && fs.existsSync(a.exe)) return a;
    const exe = path.join(process.env.LOCALAPPDATA || '', 'Programs', 'ytd', 'YTD.exe');
    return fs.existsSync(exe) ? { exe, args: [], ffmpeg: path.join(path.dirname(exe), 'resources', 'tools', 'bin', 'ffmpeg.exe') } : {};
}
/// macOS: the copy this panel came from (YTD writes its path next to the panel's files), or null if that one is gone.
function macApp() {
    try { const p = fs.readFileSync(path.join(__dirname, 'ytd-app-path'), 'utf8').trim(); return p && fs.existsSync(p) ? p : null; } catch { return null; }
}

/// The ffmpeg inside YTD, or on a Mac also Homebrew's.
function ffmpegPath() {
    const inApp = (app) => path.join(app, 'Contents/Resources/bin/ffmpeg');
    const places = isWin || TEST ? [winApp().ffmpeg]
        : [...[macApp(), '/Applications/YTD.app', path.join(os.homedir(), 'Applications/YTD.app')].filter(Boolean).map(inApp),
           '/opt/homebrew/bin/ffmpeg', '/usr/local/bin/ffmpeg', '/usr/bin/ffmpeg'];
    return places.find((f) => f && fs.existsSync(f)) || null;
}

/// Opens YTD in the background. When it is already open nothing changes (on Windows the new copy hands over to it and
/// closes), so this is always safe. → false when there is no YTD.
function launchYTD() {
    if (process.env.YTD_TEST) return Promise.resolve(!!winApp().exe);      // test runs start the app themselves
    if (!isWin) {
        const open = (args) => new Promise((res) => execFile('/usr/bin/open', ['-g', ...args], (err) => res(!err)));
        // the copy this panel came from (there may be another, older one), or whichever macOS knows
        const own = macApp(), any = () => open(['-b', 'local.ytdownloader']);
        return own ? open(['-a', own]).then((ok) => ok || any()) : any();
    }
    const { exe, args = [] } = winApp();
    if (!exe) return Promise.resolve(false);
    return new Promise((res) => {
        const env = { ...process.env };
        delete env.ELECTRON_RUN_AS_NODE;                      // DaVinci's own Electron may have it set
        const p = spawn(exe, [...args, '--background'], { detached: true, stdio: 'ignore', env });
        p.on('error', () => res(false));
        p.on('spawn', () => { p.unref(); res(true); });
    });
}

// ---------- paths ----------

/// Windows doesn't care about upper and lower case, and DaVinci may write a path with either kind of slash.
const samePath = (a, b) => { const n = (p) => path.normalize(p || ''); return isWin ? n(a).toLowerCase() === n(b).toLowerCase() : n(a) === n(b); };
const isRoot = (p) => path.dirname(p) === p;

/// A project's name as a folder name. macOS forbids only "/" and ":"; Windows forbids more, and has reserved names.
function safeFolder(name, win = isWin) {
    if (!win) return String(name || 'Project').replace(/[\/:]/g, '-');
    let t = String(name || 'Project').replace(/[\/:\\?*"<>|\u0000-\u001f]/g, '-').trim().replace(/[. ]+$/, '');
    if (/^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$/i.test(t)) t = '_' + t;
    return t || 'Project';
}

module.exports = { isWin, SUPPORT, appLanguage, autoPaste, ffmpegPath, launchYTD, samePath, isRoot, safeFolder };
