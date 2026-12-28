#!/usr/bin/env node
// Keeps YTD for Mac (this folder) and YTD for Windows (../YTD-Windows) in step. The originals of everything shared are here.
//
//   ./sync.mjs                          copy what is shared, run both apps' tests, compare the two, list what is still owed
//   ./sync.mjs --check                  the same without writing anything (fails when something needs a sync)
//   ./sync.mjs --release 1.4.0 mac      before a release (mac | windows): also looks at SYNC.md. X.Y.0 waits for an empty list
//   --quick                             without the tests
//
// Shared: the DaVinci panel, its tests, shared/cases.json (inputs and answers both apps must agree on), and "What's new".
// Compared: the interface texts and the yt-dlp parameters. What is on one side on purpose stands in shared/differences.json.
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';

const MAC = import.meta.dirname, WIN = path.resolve(MAC, '../YTD-Windows'), args = process.argv.slice(2);
const release = args.includes('--release') ? args[args.indexOf('--release') + 1] : null, target = release && args[args.indexOf('--release') + 2];
const readOnly = !!release || args.includes('--check'), quick = args.includes('--quick');
if (release && (!/^\d+\.\d+\.\d+$/.test(release) || !['mac', 'windows'].includes(target))) { console.error('usage: ./sync.mjs --release <x.y.z> mac|windows'); process.exit(2); }
const problems = [], problem = (t) => problems.push(t), say = (t) => console.log(t);
const read = (f) => readFileSync(f, 'utf8'), json = (f) => JSON.parse(read(f));
if (!existsSync(WIN)) {
    if (release === null) { console.error(`✗ ${WIN} isn't here`); process.exit(1); }
    say("· the Windows app isn't on this computer: nothing to compare"); process.exit(0);
}

// ---------- 1. files that are the same in both ----------

const visible = (d) => readdirSync(d).filter((n) => !n.startsWith('.'));
const pairs = [...visible(path.join(MAC, 'DaVinciPlugin')).map((n) => [`DaVinciPlugin/${n}`, `panel/${n}`]),
               ['Tests/davinci.test.mjs', 'test/panel.test.mjs'], ['shared/cases.json', 'shared/cases.json']];
/// Git on Windows may change line ends, so they don't count.
const hash = (f) => { const b = readFileSync(f); return createHash('sha256').update(/\.png$/.test(f) ? b : b.toString('utf8').replaceAll('\r\n', '\n')).digest('hex'); };
const stampFile = path.join(WIN, 'shared/synced.json'), stamps = existsSync(stampFile) ? json(stampFile).files : {}, fresh = {};
let copied = 0;
for (const [from, to] of pairs) {
    const a = path.join(MAC, from), b = path.join(WIN, to), want = hash(a), have = existsSync(b) ? hash(b) : null;
    fresh[to] = want;
    if (have === want) continue;
    if (have && stamps[to] && have !== stamps[to]) problem(`YTD-Windows/${to} was edited there. It is a copy: move the change to YTD/${from} (then delete the copy and sync again)`);
    else if (readOnly) problem(`YTD-Windows/${to} isn't the same as YTD/${from}: run ./sync.mjs`);
    else { mkdirSync(path.dirname(b), { recursive: true }); writeFileSync(b, readFileSync(a)); copied++; }
}
for (const n of visible(path.join(WIN, 'panel'))) {
    if (pairs.some(([, to]) => to === `panel/${n}`)) continue;
    if (stamps[`panel/${n}`] && !readOnly) rmSync(path.join(WIN, 'panel', n)); else problem(`YTD-Windows/panel/${n} isn't in YTD/DaVinciPlugin`);
}
const stamp = JSON.stringify({ about: 'Copies of files in the Mac app\'s repository (github.com/eliyahillel/YTD). Written by its sync.mjs; edit the originals there.', files: fresh }, null, 1) + '\n';
if (!readOnly && !problems.length && (!existsSync(stampFile) || read(stampFile) !== stamp)) writeFileSync(stampFile, stamp);

// ---------- 2. what's new ----------

const notes = json(path.join(MAC, 'shared/whatsnew.json')), lucide = read(path.join(WIN, 'src/ui/icons.js'));
for (const [app, file] of [['mac', path.join(MAC, 'whatsnew.json')], ['windows', path.join(WIN, 'whatsnew.json')]]) {
    const mine = (x) => !x.only || x.only === app;
    const versions = notes.versions.filter(mine).map((v) => ({ version: v.version, date: v.date, items: v.items.filter(mine).map(({ icon, he, en }) => {
        if (!he?.trim() || !en?.trim() || !icon) problem(`shared/whatsnew.json ${v.version}: every item needs icon, he and en`);
        if (app === 'mac') return { icon, he, en };
        const twin = notes.icons[icon];
        if (!twin) problem(`shared/whatsnew.json: "icons" has no Lucide twin for ${icon}`);
        else if (!lucide.includes(`"${twin}":`)) problem(`the icon ${twin} isn't in YTD-Windows: add it to scripts/ui-icons.mjs there and run it`);
        return { icon: twin, he, en };
    }) })).filter((v) => v.items.length);
    // (the apps read only "versions", also the ones already installed)
    const text = JSON.stringify({ about: 'Written by sync.mjs from shared/whatsnew.json. Edit that one.', versions }, null, 2) + '\n';
    if (existsSync(file) && read(file) === text) continue;
    if (readOnly) problem(`${path.relative(path.dirname(MAC), file)} is out of date: run ./sync.mjs`); else { writeFileSync(file, text); copied++; }
}

// ---------- 3. texts and parameters: is something on one side only? ----------

const sources = (d, ext) => readdirSync(d, { recursive: true }).map(String).filter((f) => f.endsWith(ext)).sort().map((f) => path.join(d, f));
const macFiles = sources(path.join(MAC, 'Sources/YTD'), '.swift'), winFiles = sources(path.join(WIN, 'src'), '.js').filter((f) => !f.endsWith('icons.js'));
/// One string literal in either language, from its opening quote. What is filled in, \(x) or ${x}, becomes {}.
function literal(s, i) {
    const q = s[i];
    if (!`"'\``.includes(q)) return null;
    const skip = (k, open, close) => { for (let d = 1; d && ++k < s.length;) { if (s[k] === open) d++; else if (s[k] === close) d--; } return k; };
    let out = '';
    for (let k = i + 1; k < s.length; k++) {
        const c = s[k];
        if (c === q) return [out, k + 1];
        if (c === '\\' && s[k + 1] === '(') { k = skip(k + 1, '(', ')'); out += '{}'; }
        else if (c === '$' && s[k + 1] === '{' && q === '`') { const from = k + 2; k = skip(k + 1, '{', '}'); out += /^ltr\('([^']*)'\)$/.exec(s.slice(from, k))?.[1] ?? '{}'; }
        else if (c === '\\' && s[k + 1] === 'u') { const m = /^\\u\{?([0-9A-Fa-f]+)\}?/.exec(s.slice(k)); out += String.fromCodePoint(parseInt(m[1], 16)); k += m[0].length - 1; }
        else if (c === '\\') { out += s[++k] === 'n' ? '\n' : s[k]; }
        else out += c;
    }
    return null;
}
// marks for writing direction, kinds of apostrophe and spaces aren't a difference
const plain = (t) => t.replace(/[\u200E\u200F\u2066-\u2069↗]/g, '').replace(/[’']/g, "'").replace(/\s+/g, ' ').trim();
/// Every L("עברית", "English"), and the pairs in the tables of Advanced: { "he|en": { en, at } }
function texts(files) {
    const out = new Map();
    for (const f of files) {
        const s = read(f);
        for (const m of s.matchAll(/\bL\(\s*|[([]\s*(?=["'][^"'\n]*[\u05D0-\u05EA])/g)) {
            const a = literal(s, m.index + m[0].length), comma = a && /^\s*,\s*/.exec(s.slice(a[1])), b = comma && literal(s, a[1] + comma[0].length);
            if (!b || !/[\u05D0-\u05EA]/.test(a[0])) continue;
            const he = plain(a[0]), en = plain(b[0]);
            out.set(he + '|' + en, { he, en, at: `${path.basename(f)}:${s.slice(0, m.index).split('\n').length}` });
        }
    }
    return out;
}
const flags = (files) => new Map(files.flatMap((f) => [...read(f).matchAll(/["'`](--[a-z][a-z0-9-]+)/g)].map((m) => [m[1], { en: m[1], at: path.basename(f) }])));
const known = json(path.join(MAC, 'shared/differences.json'));
function compare(what, mac, win, groups) {
    let same = 0;
    for (const [side, mine, other] of [['mac', mac, win], ['win', win, mac]]) {
        // "@How it begins": a long text by its first words
        const listed = new Set(groups.flatMap((g) => (g[side] ?? []).map(plain))), used = new Set(), entry = (t) => (listed.has(t) ? t : [...listed].find((l) => l[0] === '@' && t.startsWith(l.slice(1))));
        for (const [k, x] of mine) {
            if (other.has(k)) { same += side === 'mac'; continue; }
            if (entry(x.en)) used.add(entry(x.en)); else problem(`${what} only on ${side === 'mac' ? 'the Mac' : 'Windows'}: "${x.en}" (${x.at}). Bring it to the other app, or list it in shared/differences.json with the reason`);
        }
        for (const t of listed) if (!used.has(t)) problem(`shared/differences.json lists a ${what} that isn't different any more (${side}): "${t}". Remove it`);
    }
    for (const g of groups) if (!g.why) problem('shared/differences.json: a group without "why"');
    return `${same} ${what}s are the same`;
}
const compared = [compare('text', texts(macFiles), texts(winFiles), known.texts), compare('parameter', flags(macFiles), flags(winFiles), known.parameters)].join(', ');

// ---------- 4. both apps' tests ----------

const run = (name, cmd, a, cwd) => new Promise((res) => {
    const p = spawn(cmd, a, { cwd, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    for (const s of [p.stdout, p.stderr]) s.on('data', (d) => { out += d; });
    p.on('error', (e) => { problem(`${name}: ${e.message}`); res(); });
    p.on('close', (code) => { if (code) problem(`${name} failed:\n${out.split('\n').filter((l) => /✗|✖|error:|expected|actual|Error/.test(l)).slice(0, 25).join('\n') || out.slice(-1500)}`); res(); });
});
if (!quick) await Promise.all([run("the Mac app's tests", './test.sh', [], MAC), run("the Windows app's tests", 'npm', ['test', '--silent'], WIN)]);

// ---------- 5. what one app still owes the other ----------

const list = path.join(MAC, 'SYNC.md'), debts = existsSync(list) ? read(list).split('\n').filter((l) => /^- \[(mac|windows|both)\]/.test(l)) : [];
if (debts.length) say(`Still owed (SYNC.md):\n${debts.map((d) => '  ' + d.slice(2)).join('\n')}`);
if (release?.endsWith('.0') && debts.length) problem(`${release} brings new features, so it goes out only when nothing is owed. Close what SYNC.md lists, or release it as a fix`);

if (problems.length) { console.error(problems.map((p) => '✗ ' + p).join('\n')); process.exit(1); }
say(`✓ In step: ${readOnly ? '' : `${copied} files updated, `}${json(path.join(MAC, 'shared/cases.json')).length} shared cases, ${compared}${quick ? ' (tests not run)' : ', both test suites pass'}${debts.length ? '' : ', nothing is owed'}`);
