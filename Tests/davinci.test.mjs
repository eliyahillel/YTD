// Unit tests for the YTDavinci panel's pure modules, with macOS and Windows rules on any computer.
// Run: node --test Tests/davinci.test.mjs   (YTD-Windows runs a copy of this file on its copy of the panel, see sync.mjs)

import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';

const require = createRequire(import.meta.url);
const panel = existsSync(new URL('../DaVinciPlugin', import.meta.url)) ? '../DaVinciPlugin/' : '../panel/';     // the Mac's folder, or the Windows copy
const { suggestFolders } = require(panel + 'suggest.js');
const { safeFolder } = require(panel + 'platform.js');
const { tcToFrames, prettyDate, srtTime, parseTime, readSrt, parseSrt, indexKey, legacyKey, clipFrames, ratesFit, subtitleFiles } = require(panel + 'helpers.js');

test('tcToFrames handles non-drop and drop-frame timecodes', () => {
    assert.equal(tcToFrames('01:00:00:00', 25), 90000);
    assert.equal(tcToFrames('00:00:10:12', 24), 252);
    // 29.97 drop-frame: 1 minute drops 2 frames (1800 - 2 = 1798)
    assert.equal(tcToFrames('00:01:00;02', 29.97), 1800);
    // 10th minute does NOT drop frames: 9 drops * 2 = 18 frames dropped over 10 min
    assert.equal(tcToFrames('00:10:00;00', 29.97), 18000 - 18);
    // 59.94 drop-frame drops 4 frames per non-10th minute
    assert.equal(tcToFrames('00:01:00;04', 59.94), 3600);
    assert.equal(tcToFrames('invalid', 25), null);
});

test('prettyDate formats YYYYMMDD', () => {
    assert.equal(prettyDate('20261214'), '14/12/2026');
    assert.equal(prettyDate(''), '');
    assert.equal(prettyDate(null), '');
});

test('srtTime and parseTime round-trip cleanly', () => {
    assert.equal(srtTime(0), '00:00:00,000');
    assert.equal(srtTime(3723.456), '01:02:03,456');
    assert.equal(parseTime('01:02:03,456'), 3723.456);
    assert.equal(parseTime('00:00:01.5'), 1.5);
});

test('parseSrt deduplicates YouTube rolling automatic subtitles without dropping first line', () => {
    const rolling = [
        '1',
        '00:00:00,000 --> 00:00:02,000',
        'Hello world',
        ' ',
        '2',
        '00:00:02,000 --> 00:00:02,010',
        'Hello world',
        '',
        '3',
        '00:00:02,010 --> 00:00:04,500',
        'Hello world',
        'Second line here',
        '',
        '4',
        '00:00:04,500 --> 00:00:04,510',
        'Second line here',
        '',
        '5',
        '00:00:04,510 --> 00:00:07,000',
        'Second line here',
        'Third line',
        '',
    ].join('\n');

    const cues = parseSrt(rolling);
    assert.equal(cues.length, 3);
    assert.equal(cues[0].text, 'Hello world');
    assert.equal(cues[1].text, 'Second line here');
    assert.equal(cues[2].text, 'Third line');
    assert.ok(cues[0].b <= cues[1].a);
    assert.ok(cues[1].b <= cues[2].a);
});

test('parseSrt passes ordinary subtitles through unchanged', () => {
    const normal = [
        '1',
        '00:00:01,000 --> 00:00:03,000',
        'שורה ראשונה',
        '',
        '2',
        '00:00:04,000 --> 00:00:06,500',
        'שורה שנייה',
        '',
    ].join('\n');
    const cues = parseSrt(normal);
    assert.equal(cues.length, 2);
    assert.equal(cues[0].text, 'שורה ראשונה');
    assert.equal(cues[1].text, 'שורה שנייה');
});

test('indexKey ignores irrelevant fields for audio vs video', () => {
    const a1 = { url: 'https://youtu.be/x', kind: 'audio', maxHeight: 2160, codec: 'av1', audioFormat: 'm4a' };
    const a2 = { url: 'https://youtu.be/x', kind: 'audio', maxHeight: 720, codec: 'h264', audioFormat: 'm4a' };
    assert.equal(indexKey(a1), indexKey(a2));
    assert.notEqual(legacyKey(a1), legacyKey(a2));

    const v1 = { url: 'https://youtu.be/x', kind: 'video', maxHeight: 1080, codec: 'h264', audioFormat: 'mp3' };
    const v2 = { url: 'https://youtu.be/x', kind: 'video', maxHeight: 1080, codec: 'h264', audioFormat: 'm4a' };
    assert.equal(indexKey(v1), indexKey(v2));
});

test('suggestFolders places YTD next to media subfolders and excludes home/system dirs', () => {
    const home = '/Users/alice', P = path.posix;
    const files = [
        { path: '/Volumes/Work/ClientA/Footage/CamA/clip1.mov', weight: 1 },
        { path: '/Volumes/Work/ClientA/Footage/CamB/clip2.mov', weight: 1 },
        { path: '/Volumes/Work/ClientA/Audio/lav.wav', weight: 0.5 },
    ];
    const res = suggestFolders(files, { home, P });
    assert.equal(res[0].folder, '/Volumes/Work/ClientA/YTD');

    // Hebrew footage folders
    const heFiles = [
        { path: '/Volumes/SSD/חתונה 2026/צילומים/a.mp4', weight: 1 },
        { path: '/Volumes/SSD/חתונה 2026/חומרים/b.mp4', weight: 1 },
    ];
    assert.equal(suggestFolders(heFiles, { home, P })[0].folder, '/Volumes/SSD/חתונה 2026/YTD');

    // General user folders must never be suggested
    const general = [
        { path: '/Users/alice/Downloads/a.mp4', weight: 1 },
        { path: '/Users/alice/Desktop/b.mp4', weight: 1 },
        { path: '/Users/alice/Library/Caches/x/c.mp4', weight: 1 },
        { path: '/tmp/d.mp4', weight: 1 },
    ];
    assert.deepEqual(suggestFolders(general, { home, P }), []);
    // a whole drive for the project is fine
    assert.equal(suggestFolders([{ path: '/Volumes/Job/a.mp4', weight: 1 }], { home, P })[0].folder, '/Volumes/Job/YTD');
});

test('suggestFolders with Windows paths', () => {
    const P = path.win32, home = 'C:\\Users\\dana', f = (...p) => p.map((x) => ({ path: x, weight: 1 })), first = (files) => suggestFolders(files, { home, P, exclude: [home + '\\Downloads\\YTD'] }).map((s) => s.folder);
    assert.equal(first(f('D:\\ClientA\\Footage\\CamA\\1.mov', 'D:\\ClientA\\Footage\\CamB\\2.mov', 'D:\\ClientA\\Audio\\lav.wav'))[0], 'D:\\ClientA\\YTD');
    assert.equal(first(f('E:\\חתונה 2026\\צילומים\\a.mp4', 'E:\\חתונה 2026\\חומרים\\b.mp4'))[0], 'E:\\חתונה 2026\\YTD');
    assert.equal(first(f('F:\\a.mp4', 'F:\\b.mp4'))[0], 'F:\\YTD', 'a whole drive for the project');
    assert.equal(first(f('\\\\nas\\work\\Film\\Footage\\a.mp4'))[0], '\\\\nas\\work\\Film\\YTD');
    assert.equal(first(f(home + '\\Videos\\Trip\\a.mp4'))[0], home + '\\Videos\\Trip\\YTD');
    for (const d of ['Downloads', 'Desktop', 'OneDrive\\Desktop', 'OneDrive - Work\\Documents', 'AppData\\Local\\Temp\\x', 'Downloads\\YTD\\DaVinci\\p']) assert.deepEqual(first(f(`${home}\\${d}\\a.mp4`)), [], d);
    for (const d of ['C:\\a.mp4', 'C:\\Windows\\Media\\a.wav', 'c:\\users\\DANA\\a.mp4']) assert.deepEqual(first(f(d)).filter((x) => !x.includes('Media')), [], d);
});

test('a project name as a folder name', () => {
    for (const [n, w] of [['Wedding: day 1/2', 'Wedding- day 1-2'], ['CON', '_CON'], ['Film...', 'Film'], ['', 'Project'], ['חתונה "2026"?', 'חתונה -2026--']]) assert.equal(safeFolder(n, true), w);
    for (const [n, w] of [['Wedding: day 1/2', 'Wedding- day 1-2'], ['', 'Project'], ['Film?', 'Film?']]) assert.equal(safeFolder(n, false), w);
});

test('parseSrt keeps a line that is really said twice', () => {
    const cues = parseSrt('1\n00:00:01,000 --> 00:00:02,000\nNo.\n\n2\n00:00:05,000 --> 00:00:06,000\nNo.\n\n3\n00:00:08,000 --> 00:00:09,000\nNo.\nReally.\n');
    assert.deepEqual(cues.map((c) => c.text), ['No.', 'No.', 'No.\nReally.']);
});

test('clipFrames: audio has no Frames, only a Duration', () => {
    assert.equal(clipFrames('600', '00:00:20:00', 30), 600);
    assert.equal(clipFrames('', '00:00:20:01', 30), 601);
    assert.equal(clipFrames('', '', 30), 0);
});

test('ratesFit: equal rates and whole multiples, either way', () => {
    for (const [a, b] of [[25, 25], [60, 30], [30, 60], [25, 50], [24, 48]]) assert.ok(ratesFit(a, b), `${a} in ${b}`);
    for (const [a, b] of [[30, 25], [24, 30], [60, 25]]) assert.ok(!ratesFit(a, b), `${a} in ${b}`);
});

test('subtitleFiles: the video\'s own subtitles, Hebrew first (YouTube calls it iw)', () => {
    const files = ['clip.en.srt', 'clip.iw.srt', 'clip.mp4', 'clip 2.he.srt', 'clip.en-eEY6OEpapPo.srt'];
    assert.deepEqual(subtitleFiles('clip', files).map((s) => s.lang), ['iw', 'en', 'en-eEY6OEpapPo']);
});
