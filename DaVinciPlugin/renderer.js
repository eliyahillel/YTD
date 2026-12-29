// The panel's page: choices, the download list, and the strings in both languages.
(async function () {
    const $ = (id) => document.getElementById(id);
    // opened as a plain page (design preview): stand-ins for main.js, with sample rows. #english = English, #more = options open
    const preview = !window.ytd;
    const api = window.ytd || {
        init: async () => ({ hebrew: !location.hash.includes('english'), pending: [], link: null,
                             settings: { kind: 'video', maxHeight: 0, codec: 'h264', audioFormat: 'm4a', place: 'end', sceneEngine: 'resolve', track: 1, recentOpen: true,
                                         organize: 'flat', subs: 'creator', scenes: 'cut', retime: 'flow', more: location.hash.includes('more') } }),
        context: async () => ({ ok: true, project: 'חתונה 2026', timeline: 'Timeline 1', videoTracks: 3, audioTracks: 2, custom: false,
                                folder: '/Volumes/Work/Wedding 2026/YTD',
                                options: [{ folder: '/Volumes/Work/Wedding 2026/YTD', kind: 'guess', count: 42, total: 45 },
                                          { folder: '/Volumes/Archive/Footage 2025/YTD', kind: 'guess', count: 12, total: 45 },
                                          { folder: '/Users/me/Downloads/YTD/DaVinci/Wedding 2026', kind: 'downloads' }] }),
        download: async () => ({ ok: false, error: 'preview' }), cancel: async () => {}, chooseFolder: async () => null,
        saveSettings: async () => {}, reveal: async () => {}, onJob: (fn) => { window.demoJob = fn; }, onClipboard: () => {},
        recent: async () => [
            { key: 'a', title: 'Big Buck Bunny — trailer', file: '/a.mp4', uploader: 'Blender', kind: 'video', start: 60, end: 150, project: 'חתונה 2026', at: Date.now() - 3600e3, thumbnail: 'icon.png' },
            { key: 'b', title: 'ראיון עם הרב על פרשת השבוע', file: '/b.m4a', uploader: 'ערוץ', kind: 'audio', project: 'Other', at: Date.now() - 3 * 86400e3 },
        ],
        thumb: async () => null, again: async () => ({ ok: false, error: 'preview' }), drag: () => {}, onRecentChanged: () => {},
        useFolder: async () => false,
    };
    const { hebrew, settings, pending, link } = await api.init();
    const L = (h, e) => (hebrew ? h : e);
    /// The words for showing a file where it is; `inside` a sentence.
    const showIt = (inside) => {
        const t = /Mac/.test(navigator.platform) ? L('הצג ב-Finder', 'Show in Finder') : L('הצג בתיקייה', 'Show in folder');
        return inside ? t[0].toLowerCase() + t.slice(1) : t;
    };
    document.documentElement.lang = hebrew ? 'he' : 'en';
    document.documentElement.dir = hebrew ? 'rtl' : 'ltr';
    let s = Object.assign({}, settings);

    // ---------- icons (drawn after SF Symbols the YTD app uses: link, scissors, music.note, folder, clock…) ----------
    const P = {
        link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
        down: '<path d="M12 4v11M7 10l5 5 5-5M5 20h14"/>',
        film: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 5v14M17 5v14M3 9.5h4M3 14.5h4M17 9.5h4M17 14.5h4"/>',
        music: '<path d="M9 18V6l10-2v12"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="16.5" cy="16" r="2.5"/>',
        scissors: '<circle cx="6" cy="7" r="2.6"/><circle cx="6" cy="17" r="2.6"/><path d="M8.2 8.4 20 17M8.2 15.6 20 7"/>',
        pool: '<path d="M3 13h5l1.5 2.5h5L16 13h5"/><path d="M5.5 5h13L21 13v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-5z"/>',
        end: '<path d="M3 12h13M12 7l5 5-5 5M20.5 5v14"/>',
        playhead: '<path d="M12 9v12M7 3h10v3l-5 4-5-4z"/>',
        cc: '<rect x="3" y="5" width="18" height="14" rx="2.5"/><path d="M10.5 10.2a2.3 2.3 0 1 0 0 3.6M17 10.2a2.3 2.3 0 1 0 0 3.6"/>',
        scenes: '<rect x="3" y="6" width="7.5" height="12" rx="1.5"/><rect x="13.5" y="6" width="7.5" height="12" rx="1.5"/>',
        retime: '<path d="M4.5 17a8 8 0 1 1 15 0"/><path d="M12 13l3.5-4"/>',
        bin: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
        folderAdd: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 10.5v5M9.5 13h5"/>',
        reveal: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M9.5 13h5M12.5 11l2 2-2 2"/>',
        auto: '<path d="M12 3l1.8 4.7 4.7 1.8-4.7 1.8L12 16l-1.8-4.7-4.7-1.8 4.7-1.8z"/><path d="M19 15l.7 1.8 1.8.7-1.8.7L19 20l-.7-1.8-1.8-.7 1.8-.7z"/>',
        chevron: '<path d="M6 9l6 6 6-6"/>',
        check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
        done: '<circle cx="12" cy="12" r="9"/><path d="M8 12.5l3 3 5-6"/>',
        failed: '<circle cx="12" cy="12" r="9"/><path d="M12 7.5v5.5M12 16.5v.01"/>',
        warn: '<path d="M12 4 2.8 19.5h18.4z"/><path d="M12 10v4.5M12 17v.01"/>',
        x: '<path d="M6 6l12 12M18 6 6 18"/>',
        cancelled: '<circle cx="12" cy="12" r="9"/><path d="M9 9l6 6M15 9l-6 6"/>',
        clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3.5 2"/>',
        plus: '<path d="M12 5v14M5 12h14"/>',
        retry: '<path d="M20 12a8 8 0 1 1-2.3-5.7L20 8.5"/><path d="M20 4v4.5h-4.5"/>',
        sliders: '<path d="M4 7h10M18 7h2M4 17h4M12 17h8"/><circle cx="16" cy="7" r="2"/><circle cx="10" cy="17" r="2"/>',
    };
    const ico = (n) => `<svg class="ico" viewBox="0 0 24 24" aria-hidden="true">${P[n] || ''}</svg>`;
    const fillIcons = (root) => root.querySelectorAll('[data-icon]').forEach((el) => { if (!el.firstChild) el.innerHTML = ico(el.dataset.icon); });
    fillIcons(document);
    const tip = (el, t) => { el.title = t; el.setAttribute('aria-label', t); };

    // ---------- static text ----------
    $('url').placeholder = L('הדבק קישור ולחץ Enter', 'Paste a link and press Enter');
    $('goLabel').textContent = L('הורד', 'Download');
    const kindBtns = $('kind').querySelectorAll('button');
    tip(kindBtns[0], L('וידאו', 'Video'));
    tip(kindBtns[1], L('אודיו', 'Audio'));
    $('partLabel').textContent = L('קטע', 'Part');
    tip($('partChip'), L('רק קטע מהסרטון', 'Only a part of the video'));
    const placeBtns = $('place').querySelectorAll('button');
    const placeText = [[L('סוף', 'End'), L('בסוף הטיימליין', 'At the end of the timeline')],
                       [L('סמן', 'Playhead'), L('בנקודת הסמן', 'At the playhead')], ['Media Pool', L('רק ל-Media Pool', 'Media Pool only')]];
    placeBtns.forEach((b, i) => { b.querySelector('.t').textContent = placeText[i][0]; tip(b, placeText[i][1]); });
    tip($('track'), L('ערוץ', 'Track'));
    $('moreLabel').textContent = L('אפשרויות', 'Options');
    $('recentLabel').textContent = L('אחרונים', 'Recent');

    const opts = (list) => list.map(([v, t]) => `<option value="${v}">${t}</option>`).join('');
    $('res').innerHTML = opts([[0, L('הכי טוב', 'Best')], [2160, '2160p (4K)'], [1440, '1440p'], [1080, '1080p'], [720, '720p'], [480, '480p']]);
    $('codec').innerHTML = opts([['h264', 'H.264'], ['vp9', 'VP9'], ['av1', 'AV1']]);
    tip($('codec'), L('H.264 נפתח הכי חלק ב-DaVinci', 'H.264 plays the smoothest in DaVinci'));
    $('afmt').innerHTML = opts([['m4a', 'M4A'], ['mp3', 'MP3']]);
    $('subs').innerHTML = opts([['off', L('בלי כתוביות', 'No subtitles')], ['creator', L('כתוביות', 'Subtitles')], ['auto', L('כתוביות + אוטומטיות', 'Subtitles + automatic')]]);
    // Scene Cut = DaVinci's own name for it, so it's clear their engine does the work; ffmpeg is the sensitive alternative
    const cutL = L('חיתוך', 'Cut'), markL = L('סמנים', 'Markers');
    $('scenes').innerHTML = opts([['off', L('בלי Scene Cut', 'No Scene Cut')],
        ['cut|resolve', `Scene Cut (DaVinci) · ${cutL}`], ['markers|resolve', `Scene Cut (DaVinci) · ${markL}`],
        ['cut|ffmpeg', `Scene Cut (ffmpeg) · ${cutL}`], ['markers|ffmpeg', `Scene Cut (ffmpeg) · ${markL}`]]);
    tip($('scenes'), L('חיתוך: קליפ לכל שוט בטיימליין · סמנים: סימון החיתוכים על הקליפ · ffmpeg רגיש יותר',
                       'Cut: one clip per shot on the timeline · Markers: the cuts marked on the clip · ffmpeg is more sensitive'));
    $('retime').innerHTML = opts([['none', L('קצב פריימים: להשאיר', 'Frame rate: leave it')], ['blend', 'Frame Blend'], ['flow', 'Optical Flow']]);
    tip($('retime'), L('כשקצב הפריימים של הסרטון שונה מהטיימליין', "When the video's frame rate differs from the timeline's"));
    $('organize').innerHTML = opts([['flat', L('בין אחד: YTD', 'One bin: YTD')], ['video', L('בין לכל סרטון', 'A bin per video')], ['channel', L('בין לכל ערוץ', 'A bin per channel')]]);

    // ---------- state → controls ----------
    let lastCtx = null, splitReady = false;
    function render() {
        const audio = s.kind === 'audio';
        kindBtns.forEach((b) => b.classList.toggle('on', b.dataset.v === s.kind));
        placeBtns.forEach((b) => b.classList.toggle('on', b.dataset.v === s.place));
        $('res').value = String(s.maxHeight);
        $('codec').value = s.codec;
        $('afmt').value = s.audioFormat;
        $('organize').value = s.organize || 'flat';
        $('subs').value = s.subs || 'off';
        $('scenes').value = s.scenes && s.scenes !== 'off' ? `${s.scenes}|${s.sceneEngine || 'resolve'}` : 'off';
        $('retime').value = s.retime || 'none';
        $('res').classList.toggle('hidden', audio);
        $('codec').classList.toggle('hidden', audio);
        $('afmt').classList.toggle('hidden', !audio);
        const pool = s.place === 'pool';
        $('subsSel').classList.toggle('hidden', audio);             // subtitles and scene cuts are for video
        $('scenesSel').classList.toggle('hidden', audio || pool);    // scene cuts are a timeline thing
        $('retimeSel').classList.toggle('hidden', audio || pool);
        $('timelineRow').classList.toggle('hidden', audio || pool);
        $('track').classList.toggle('hidden', s.place !== 'playhead');
        tracks();
        const part = $('part').checked;
        $('partChip').classList.toggle('on', part);
        $('partFields').classList.toggle('hidden', !part);

        // options: folded; what is switched on shows as small icons on the line
        $('more').classList.toggle('hidden', !s.more);
        $('moreToggle').classList.toggle('open', !!s.more);
        const on = [];
        if (!audio && s.subs && s.subs !== 'off') on.push(['cc', '', $('subs').selectedOptions[0].text]);
        if (!audio && !pool && s.scenes && s.scenes !== 'off') on.push(['scenes', '', $('scenes').selectedOptions[0].text]);
        if (!audio && s.place !== 'pool' && s.retime && s.retime !== 'none') on.push(['retime', '', $('retime').selectedOptions[0].text]);
        if (s.organize && s.organize !== 'flat') on.push(['bin', '', $('organize').selectedOptions[0].text]);
        $('moreSummary').innerHTML = s.more ? '' : on.map(([i, t]) => `<span class="on">${ico(i)}${t}</span>`).join('');
        $('moreSummary').querySelectorAll('.on').forEach((el, k) => { el.title = on[k][2]; });
        if (s.splitAt == null && splitReady) applySplit();      // the default place follows what the settings need
    }
    /// The track list follows the timeline and the kind (V1… or A1…), plus one new track.
    function tracks() {
        const audio = s.kind === 'audio';
        const count = lastCtx ? (audio ? lastCtx.audioTracks : lastCtx.videoTracks) : 1;
        const want = Math.min(Number($('track').value) || s.track || 1, count + 1);
        const sig = (audio ? 'A' : 'V') + count;
        if ($('track').dataset.sig !== sig) {
            $('track').dataset.sig = sig;
            $('track').innerHTML = Array.from({ length: count + 1 }, (_, i) => i + 1)
                .map((n) => `<option value="${n}">${audio ? 'A' : 'V'}${n}${n > count ? '+' : ''}</option>`).join('');
        }
        $('track').value = String(want);
    }
    function save(changes) { Object.assign(s, changes); api.saveSettings(changes); render(); }

    kindBtns.forEach((b) => b.addEventListener('click', () => save({ kind: b.dataset.v })));
    placeBtns.forEach((b) => b.addEventListener('click', () => save({ place: b.dataset.v })));
    $('res').addEventListener('change', (e) => save({ maxHeight: Number(e.target.value) }));
    $('codec').addEventListener('change', (e) => save({ codec: e.target.value }));
    $('afmt').addEventListener('change', (e) => save({ audioFormat: e.target.value }));
    $('organize').addEventListener('change', (e) => save({ organize: e.target.value }));
    $('subs').addEventListener('change', (e) => save({ subs: e.target.value }));
    $('scenes').addEventListener('change', (e) => {
        const [mode, engine] = e.target.value.split('|');
        save(engine ? { scenes: mode, sceneEngine: engine } : { scenes: 'off' });
    });
    $('retime').addEventListener('change', (e) => save({ retime: e.target.value }));
    $('track').addEventListener('change', (e) => save({ track: Number(e.target.value) }));
    $('part').addEventListener('change', () => { render(); if ($('part').checked) $('start').focus(); });
    $('moreToggle').addEventListener('click', () => save({ more: !s.more }));

    // ---------- project line and save folder ----------
    let project = '', lastCtxSig = '';
    async function refreshContext() {
        const c = await api.context();
        const sig = JSON.stringify(c);
        if (sig === lastCtxSig) return;
        lastCtxSig = sig;
        $('where').classList.toggle('off', !c.ok);
        if (!c.ok) { $('where').textContent = L('אין פרויקט פתוח ב-DaVinci', 'No project open in DaVinci'); return; }
        lastCtx = c;
        $('where').textContent = c.project + (c.timeline ? ' · ' + c.timeline : '');
        if (c.project !== project) { project = c.project; refreshRecent(); }
        $('folder').textContent = shortPath(c.folder);
        const auto = !c.custom && (c.options || []).some((o) => o.kind === 'guess' && o.folder === c.folder);
        $('folderIcon').innerHTML = ico(auto ? 'auto' : 'bin');
        $('folderIcon').classList.toggle('auto', auto);
        tip($('folderBtn'), c.folder + (auto ? L(' · ניחוש לפי מיקום המדיה בפרויקט', " · guessed from where the project's media are") : ''));
        if (!$('folderMenu').classList.contains('hidden')) folderMenu();
        render();
    }
    window.addEventListener('focus', refreshContext);
    setInterval(refreshContext, 4000);

    function tilde(p) { return p.replace(/^(\/Users\/[^/]+|[A-Z]:\\Users\\[^\\]+)/i, '~'); }
    /// The end of a long path is what tells folders apart: …/Client Job/YTD
    function shortPath(p, max = 48) {
        const t = tilde(p);
        if (t.length <= max) return t;
        const sep = t.includes('\\') ? '\\' : '/', parts = t.split(sep);
        let out = parts.slice(-2).join(sep);
        for (let i = parts.length - 3; i >= 0 && out.length + parts[i].length < max - 4; i--) out = parts[i] + sep + out;
        return '…' + sep + out;
    }
    function folderMenu() {
        const m = $('folderMenu');
        m.innerHTML = '';
        const item = (icon, text, extra, onClick, cls = '') => {
            const b = document.createElement('button');
            b.type = 'button';
            b.className = 'item ' + cls;
            b.innerHTML = `<span class="mark">${icon ? ico(icon) : ''}</span><span class="path"></span><span class="n"></span>`;
            b.querySelector('.path').textContent = text;
            b.querySelector('.n').textContent = extra || '';
            b.addEventListener('click', async () => { closeFolderMenu(); await onClick(); refreshContext(); });
            m.appendChild(b);
            return b;
        };
        for (const o of (lastCtx && lastCtx.options) || []) {
            const b = item(o.folder === lastCtx.folder ? 'check' : null, shortPath(o.folder), o.kind === 'guess' ? `${o.count}/${o.total}` : '',
                           () => api.useFolder(o.folder));
            b.title = o.folder + (o.kind === 'guess' ? L(` · ${o.count} מתוך ${o.total} קבצי הפרויקט כאן`, ` · ${o.count} of the project's ${o.total} files are here`) : '');
        }
        m.appendChild(Object.assign(document.createElement('div'), { className: 'sep' }));
        item('folderAdd', L('תיקייה אחרת…', 'Another folder…'), '', () => api.chooseFolder()).querySelector('.path').style.direction = 'inherit';
        item('reveal', showIt(), '', () => api.reveal(lastCtx.folder)).querySelector('.path').style.direction = 'inherit';
    }
    function closeFolderMenu() { $('folderMenu').classList.add('hidden'); $('folderBtn').classList.remove('open'); }
    $('folderBtn').addEventListener('click', (e) => {
        e.stopPropagation();
        if (!$('folderMenu').classList.contains('hidden')) { closeFolderMenu(); return; }
        folderMenu();
        const r = $('folderBtn').getBoundingClientRect();      // fixed, so the settings area's scrolling never clips it
        Object.assign($('folderMenu').style, { top: r.bottom + 4 + 'px', left: r.left + 'px', width: r.width + 'px' });
        $('folderMenu').classList.remove('hidden');
        $('folderBtn').classList.add('open');
    });
    document.addEventListener('click', (e) => { if (!$('folderMenu').contains(e.target)) closeFolderMenu(); });
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape') closeFolderMenu(); });
    document.querySelector('.top').addEventListener('scroll', closeFolderMenu);

    // ---------- the line between settings and downloads ----------
    /// Its place is kept as a share of the window (`splitAt`), so it follows window resizes.
    /// Default: low — the settings get 62% of the room, and never less than they need.
    const top = document.querySelector('.top');
    splitReady = true;
    const MIN_TOP = 150, MIN_LOW = 110;
    const room = () => window.innerHeight - document.querySelector('header').offsetHeight;
    const clampTop = (h) => Math.round(Math.max(MIN_TOP, Math.min(room() - MIN_LOW, h)));
    function applySplit() {
        let h;
        if (s.splitAt != null) h = room() * s.splitAt;
        else {
            top.style.height = 'auto';
            h = Math.max(top.offsetHeight, room() * 0.62);
        }
        top.style.height = clampTop(h) + 'px';
    }
    window.addEventListener('resize', applySplit);
    $('splitter').addEventListener('pointerdown', (e) => {
        e.preventDefault();
        closeFolderMenu();
        const y0 = e.clientY, h0 = top.offsetHeight;
        $('splitter').setPointerCapture(e.pointerId);
        $('splitter').classList.add('drag');
        document.body.classList.add('dragging');
        const move = (ev) => { top.style.height = clampTop(h0 + ev.clientY - y0) + 'px'; };
        let ended = false;
        const up = () => {
            if (ended) return;
            ended = true;
            $('splitter').removeEventListener('pointermove', move);
            $('splitter').removeEventListener('pointerup', up);
            $('splitter').removeEventListener('pointercancel', up);
            $('splitter').classList.remove('drag');
            document.body.classList.remove('dragging');
            s.splitAt = top.offsetHeight / room();
            api.saveSettings({ splitAt: s.splitAt });
        };
        $('splitter').addEventListener('pointermove', move);
        $('splitter').addEventListener('pointerup', up, { once: true });
        $('splitter').addEventListener('pointercancel', up, { once: true });
    });
    $('splitter').addEventListener('dblclick', () => { s.splitAt = null; api.saveSettings({ splitAt: null }); applySplit(); });
    tip($('splitter'), L('גרור כדי לשנות גודל · לחיצה כפולה: ברירת מחדל', 'Drag to resize · double-click: default'));

    // ---------- times ----------
    /// A part time as typed → seconds (null = empty, NaN = not a time).
    /// Digits only are read like a clock without the colons: "12" → 0:12, "145" → 1:45, "13000" → 1:30:00
    /// (the last two digits are seconds, the two before them minutes). "1:30", "1:02:03" and "1.5" work too.
    function seconds(t) {
        t = (t || '').trim();
        if (!t) return null;
        if (/^\d+$/.test(t)) {
            const n = t.padStart(6, '0');
            return Number(n.slice(0, -4)) * 3600 + Number(n.slice(-4, -2)) * 60 + Number(n.slice(-2));
        }
        if (!/^[\d:.]+$/.test(t)) return NaN;
        return t.split(':').reduce((acc, p) => acc * 60 + Number(p), 0);
    }
    /// How a part time is shown in its field: 00:12, 01:45, 1:30:00.
    function fieldTime(t) {
        const r = Math.floor(t), frac = t - r;
        const h = Math.floor(r / 3600), m = Math.floor(r / 60) % 60, sec = r % 60;
        const p2 = (n) => String(n).padStart(2, '0');
        return (h ? `${h}:${p2(m)}` : p2(m)) + ':' + p2(sec) + (frac ? String(Math.round(frac * 1000) / 1000).slice(1) : '');
    }
    for (const id of ['start', 'end']) {
        $(id).addEventListener('change', () => {          // on leaving the field: 12 → 00:12
            const v = seconds($(id).value);
            if (v != null && !isNaN(v)) $(id).value = fieldTime(v);
        });
    }
    /// A link with ?t= or &t= starts the part there.
    function timestamp(u) {
        const m = /[?&#](?:t|start)=(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s?)?(?=$|[&#])/.exec(u);
        if (!m || (m[1] == null && m[2] == null && m[3] == null)) return null;
        const t = (parseInt(m[1]) || 0) * 3600 + (parseInt(m[2]) || 0) * 60 + (parseInt(m[3]) || 0);
        return t > 0 ? t : null;
    }
    function clock(t) {
        if (t == null) return '';
        t = Math.round(t);
        const h = Math.floor(t / 3600), m = Math.floor(t / 60) % 60, sec = String(t % 60).padStart(2, '0');
        return h ? `${h}:${String(m).padStart(2, '0')}:${sec}` : `${m}:${sec}`;
    }

    // ---------- download ----------
    /// Where and how a file goes into the project (also used when adding a recent download again).
    function choices() {
        return { place: s.place, track: Number($('track').value) || 1, organize: s.organize || 'flat',
                 subs: s.kind === 'audio' ? 'off' : (s.subs || 'off'), retime: s.retime || 'none',
                 scenes: s.kind === 'audio' || s.place === 'pool' ? 'off' : (s.scenes || 'off'), sceneEngine: s.sceneEngine || 'resolve' };
    }
    function showError(t) { $('error').textContent = t || ''; $('error').classList.toggle('hidden', !t); }

    $('form').addEventListener('submit', async (e) => {
        e.preventDefault();
        showError('');
        const url = $('url').value.trim();
        if (!/^https?:\/\/\S+$/i.test(url)) { showError(L('זה לא נראה כמו קישור', "That doesn't look like a link")); return; }
        const req = Object.assign({ url, kind: s.kind, maxHeight: s.maxHeight, codec: s.codec, audioFormat: s.audioFormat }, choices());
        if ($('part').checked) {
            const a = seconds($('start').value), b = seconds($('end').value);
            if (a == null || isNaN(a) || (b != null && (isNaN(b) || b <= a))) {
                showError(L('בדוק את זמני הקטע (למשל 1:30 עד 2:10)', 'Check the part times (for example 1:30 to 2:10)'));
                return;
            }
            req.start = a;
            if (b != null) req.end = b;
        }
        $('go').disabled = true;
        const r = await api.download(req);
        $('go').disabled = false;
        if (!r.ok) { showError(r.error); return; }
        addJob(r.id, url, s.kind, req);
        $('url').value = '';
        $('part').checked = false;
        $('start').value = ''; $('end').value = '';
        render();
    });

    /// A link that starts at a time (…&t=90) switches "only a part" on from there.
    function partFromLink(t) {
        const ts = timestamp(t);
        if (ts == null || $('part').checked) return;
        $('part').checked = true;
        $('start').value = fieldTime(ts);
        render();
    }
    function offerLink(t) {
        if (!t || $('url').value.trim()) return;
        $('url').value = t;
        showError('');
        partFromLink(t);
    }
    api.onClipboard(offerLink);
    $('url').addEventListener('paste', (e) => {      // the link that is already here stays once
        const t = e.clipboardData.getData('text').trim();
        if (t && t === $('url').value.trim()) e.preventDefault();
    });
    $('url').addEventListener('paste', () => setTimeout(() => partFromLink($('url').value.trim()), 0));
    $('url').addEventListener('input', () => showError(''));

    // ---------- pictures ----------
    /// Fills a .thumb: the video's picture (from the site while downloading, then from the file), a note for audio.
    async function setThumb(el, { url, file, audio }) {
        const show = (src) => { el.style.backgroundImage = `url(${JSON.stringify(src)})`; el.classList.remove('none'); };
        el.innerHTML = audio ? ico('music') : '';
        if (url && el.dataset.src !== url) { el.dataset.src = url; show(url); }
        if (file && !el.dataset.file) {
            el.dataset.file = file;
            const local = await api.thumb(file);
            if (local) { el.dataset.src = local; show(local); }
        }
        if (!el.dataset.src) { el.classList.add('none'); el.innerHTML = ico(audio ? 'music' : 'film'); }
    }

    // ---------- the list ----------
    const rows = new Map();
    function empty() {
        $('empty').classList.toggle('hidden', !!(rows.size || recentCount));
    }
    function addJob(id, url, kind, req = null) {
        const el = document.createElement('div');
        el.className = 'job';
        el.dataset.kind = kind || '';
        el._req = req;
        el.innerHTML = `<div class="thumb none"></div>
            <div class="body">
                <div class="line"><span class="state"></span><span class="title"></span><button class="iconbtn bare retry hidden">${ico('retry')}</button><button class="iconbtn bare x">${ico('x')}</button></div>
                <div class="bar busy"><i></i></div><div class="detail"></div><div class="facts hidden"></div><div class="warn hidden"></div>
            </div>`;
        el.querySelector('.title').textContent = url;
        el.querySelector('.detail').textContent = L('שולח ל-YTD…', 'Sending to YTD…');
        setThumb(el.querySelector('.thumb'), { audio: kind === 'audio' });
        const retryBtn = el.querySelector('.retry');
        tip(retryBtn, L('נסה שוב', 'Try again'));
        retryBtn.addEventListener('click', async () => {
            if (!el._req) return;
            showError('');
            const r = await api.download(el._req);
            if (!r.ok) { showError(r.error); return; }
            el.remove(); rows.delete(id);
            addJob(r.id, el._req.url, el._req.kind, el._req);
        });
        tip(el.querySelector('.x'), L('בטל', 'Cancel'));
        el.querySelector('.x').addEventListener('click', () => {
            if (!el.dataset.finished) { api.cancel(id); return; }
            el.remove(); rows.delete(id); empty();          // a finished row: just clear it from the list
        });
        rows.set(id, el);
        $('jobs').prepend(el);
        empty();
    }
    const STATE_ICON = { imported: 'done', failed: 'failed', cancelled: 'cancelled', queued: 'clock' };
    api.onJob((j) => {
        const el = rows.get(j.id);
        if (!el) return;
        if (j.title) el.querySelector('.title').textContent = j.title;
        const finished = ['imported', 'failed', 'cancelled'].includes(j.state);
        const warned = j.state === 'imported' && !!j.warn;
        el.className = 'job ' + j.state + (warned ? ' warned' : '');
        el.querySelector('.state').innerHTML = warned ? ico('warn') : STATE_ICON[j.state] ? ico(STATE_ICON[j.state]) : '';
        const audio = (j.kind || el.dataset.kind) === 'audio';
        setThumb(el.querySelector('.thumb'), { url: j.thumbnail, file: j.state === 'imported' ? j.file : null, audio });

        // while working: a line of progress; when done: what happened, as icons
        const facts = j.facts || [];
        const detail = j.state === 'imported' ? '' : (j.detail || '');
        el.querySelector('.detail').textContent = detail;
        el.querySelector('.detail').classList.toggle('hidden', !detail);
        const f = el.querySelector('.facts');
        f.innerHTML = facts.map((x) => `<span class="fact">${ico(x.i)}<bdi></bdi></span>`).join('');
        f.querySelectorAll('.fact').forEach((c, k) => { c.querySelector('bdi').textContent = facts[k].t; c.title = facts[k].tip || ''; });
        f.classList.toggle('hidden', !facts.length);
        const w = el.querySelector('.warn');           // one line per warning
        w.innerHTML = '';
        for (const line of (j.warn || '').split('\n').filter(Boolean)) {
            const d = document.createElement('div');
            d.className = 'wline';
            d.innerHTML = ico('warn') + '<span></span>';
            d.querySelector('span').textContent = line;
            w.appendChild(d);
        }
        w.classList.toggle('hidden', !j.warn);

        const bar = el.querySelector('.bar');
        bar.classList.toggle('hidden', finished);
        bar.classList.toggle('busy', j.progress == null || j.state === 'processing' || j.state === 'importing');
        bar.querySelector('i').style.width = j.progress != null && !bar.classList.contains('busy') ? (j.progress * 100).toFixed(1) + '%' : '';
        const x = el.querySelector('.x');
        x.classList.toggle('hidden', j.state === 'importing');
        tip(x, finished ? L('הסר מהרשימה', 'Remove from the list') : L('בטל', 'Cancel'));
        const retryBtn = el.querySelector('.retry');
        if (retryBtn) retryBtn.classList.toggle('hidden', !(j.state === 'failed' && el._req));
        if (finished) el.dataset.finished = '1';
        if (j.state === 'imported' && j.file) {
            el.ondblclick = () => api.reveal(j.file);
            el.title = L('לחיצה כפולה: ', 'Double-click: ') + showIt(true);
        }
    });

    // ---------- recent downloads ----------
    let recentCount = 0;
    function when(ms) {
        const d = new Date(ms), now = new Date();
        if (d.toDateString() === now.toDateString()) return d.toLocaleTimeString(hebrew ? 'he-IL' : 'en-US', { hour: '2-digit', minute: '2-digit' });
        return d.toLocaleDateString(hebrew ? 'he-IL' : 'en-US', { day: 'numeric', month: 'short' });
    }
    function showRecentOpen() { $('recentBox').classList.toggle('closed', s.recentOpen === false); }
    $('recentToggle').addEventListener('click', () => { s.recentOpen = s.recentOpen === false; api.saveSettings({ recentOpen: s.recentOpen }); showRecentOpen(); });
    async function refreshRecent() {
        const list = await api.recent();
        recentCount = list.length;
        $('recentBox').classList.toggle('hidden', !list.length);
        $('recentCount').textContent = list.length ? String(list.length) : '';
        showRecentOpen();
        $('recent').innerHTML = '';
        for (const r of list) {
            const el = document.createElement('div');
            el.className = 'recent';
            el.draggable = true;
            el.title = L('גרור לטיימליין · לחיצה כפולה: ', 'Drag onto the timeline · double-click: ') + showIt(true);
            el.innerHTML = `<div class="thumb none"></div><div class="text"><span class="title"></span><span class="meta"></span></div>
                            <button class="iconbtn add">${ico('plus')}</button>`;
            el.querySelector('.title').textContent = r.title;
            const meta = el.querySelector('.meta');
            const m = (icon, text, grow) => {
                const sp = document.createElement('span');
                sp.className = 'm' + (grow ? ' grow' : '');
                sp.innerHTML = icon ? ico(icon) : '';
                sp.appendChild(document.createTextNode(text));
                meta.appendChild(sp);
            };
            if (r.start != null) m('scissors', '⁦' + clock(r.start) + '–' + (r.end != null ? clock(r.end) : '…') + '⁩');
            m(null, when(r.at));
            if (r.project && r.project !== project) m('bin', r.project, true);
            else if (r.uploader) m(null, r.uploader, true);
            setThumb(el.querySelector('.thumb'), { url: r.thumbnail, file: r.file, audio: r.kind === 'audio' });
            const add = el.querySelector('.add');
            tip(add, L('הוסף שוב לפרויקט', 'Add to the project again'));
            add.addEventListener('click', async (ev) => {
                ev.stopPropagation();
                showError('');
                const res = await api.again(r.key, choices());
                if (!res.ok) { showError(res.error); return; }
                addJob(res.id, res.title || r.title, r.kind);
            });
            el.addEventListener('dragstart', (ev) => { ev.preventDefault(); api.drag(r.file); });
            el.addEventListener('dblclick', () => api.reveal(r.file));
            $('recent').appendChild(el);
        }
        empty();
    }
    api.onRecentChanged(refreshRecent);

    render();
    applySplit();
    refreshContext();
    refreshRecent();
    empty();
    for (const p of pending || []) addJob(p.id, p.url, p.kind, p.req || null);      // downloads that were running when the panel was closed
    offerLink(link);
    $('url').focus();
    if (preview) {      // sample rows, to see every state
        addJob('1', 'https://youtu.be/x'); window.demoJob({ id: '1', title: 'סרטון לדוגמה בעברית', state: 'running', progress: 0.42, detail: '42% · 3.1MB/s', thumbnail: 'icon.png' });
        addJob('2', 'https://youtu.be/y'); window.demoJob({ id: '2', title: 'Sample video', state: 'imported', facts: [{ i: 'bin', t: 'YTD' }, { i: 'playhead', t: 'V2' }, { i: 'scenes', t: '4' }, { i: 'cc', t: 'English' }], warn: L('30fps בטיימליין 25fps — התנועה עלולה לקפוץ', '30fps on a 25fps timeline — motion may stutter') });
        addJob('3', 'https://youtu.be/z'); window.demoJob({ id: '3', title: 'Broken', state: 'failed', detail: L('הסרטון פרטי', 'The video is private') });
    }
})();
