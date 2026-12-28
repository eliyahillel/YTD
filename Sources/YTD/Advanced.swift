// Advanced mode: yt-dlp parameter catalog, command parser/tokenizer, ffmpeg recipes, saved commands.

import Foundation

/// Undoes what macOS "smart" typing does to commands copied from notes or web pages.
func plainCommandText(_ s: String) -> String {
    var t = s
    for (a, b) in [("“", "\""), ("”", "\""), ("„", "\""), ("‘", "'"), ("’", "'"), ("—", "--"), ("–", "-"), ("\u{00A0}", " ")] {
        t = t.replacingOccurrences(of: a, with: b)
    }
    return t
}

/// Splits a command line the way a shell would: quotes, backslash escapes, line continuations.
func shellSplit(_ s: String) -> [String] {
    var out: [String] = [], cur = "", inToken = false
    var quote: Character?
    let c = Array(plainCommandText(s))
    var i = 0
    while i < c.count {
        let ch = c[i]
        if let q = quote {
            if ch == q { quote = nil }
            else if ch == "\\", q == "\"", i + 1 < c.count, "\"\\$`".contains(c[i + 1]) { i += 1; cur.append(c[i]) }
            else { cur.append(ch) }
        } else if ch == "'" || ch == "\"" {
            quote = ch; inToken = true
        } else if ch == "\\", i + 1 < c.count {
            i += 1
            if c[i] != "\n" { cur.append(c[i]); inToken = true }
        } else if ch.isWhitespace {
            if inToken { out.append(cur); cur = ""; inToken = false }
        } else {
            cur.append(ch); inToken = true
        }
        i += 1
    }
    if inToken { out.append(cur) }
    return out
}

/// The reverse: a readable command line, quoting only what needs it.
func shellJoin(_ args: [String]) -> String {
    args.map { a in
        if a.isEmpty { return "''" }
        let safe = a.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.,:=/+%@".unicodeScalars.contains($0) }
        return safe ? a : "'" + a.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }.joined(separator: " ")
}

/// Options the app itself depends on (progress, file names, one video per job); a pasted command can't change them.
let appOwnedFlags: [String: Int] = [       // flag → how many values follow it
    "-q": 0, "--quiet": 0, "--no-progress": 0, "-j": 0, "--dump-json": 0, "-J": 0, "--dump-single-json": 0,
    "-s": 0, "--simulate": 0, "--skip-download": 0, "--no-download": 0, "-U": 0, "--update": 0,
    "-F": 0, "--list-formats": 0, "--list-subs": 0, "--flat-playlist": 0, "--yes-playlist": 0,
    "--newline": 0, "--progress": 0,
    "-O": 1, "--print": 1, "--progress-template": 1, "-a": 1, "--batch-file": 1, "--update-to": 1,
    "--print-to-file": 2,
]
/// Options whose value is itself a link (so that link isn't mistaken for the video).
let urlValueFlags: Set<String> = ["--proxy", "--geo-verification-proxy", "--referer", "--add-headers", "--add-header",
                                  "--source-address", "--xff", "--cn-verification-proxy"]

struct ExtraArgs {
    var args: [String] = []
    var removed: [String] = []
    var link: String?
}

func isYtdlpName(_ s: String) -> Bool {
    let n = (s as NSString).lastPathComponent
    return n == "yt-dlp" || n == "yt-dlp_macos" || n == "youtube-dl"
}

func parseYtdlpArgs(_ text: String) -> ExtraArgs {
    var t = shellSplit(text)
    if let f = t.first, isYtdlpName(f) { t.removeFirst() }
    var r = ExtraArgs()
    var i = 0
    while i < t.count {
        let a = t[i]
        let name = a.hasPrefix("--") ? String(a.split(separator: "=", maxSplits: 1).first ?? "") : a
        if let n = appOwnedFlags[name] {
            r.removed.append(name)
            i += 1 + (a.contains("=") ? 0 : n)
            continue
        }
        if !a.hasPrefix("-"), looksLikeURL(a), !(i > 0 && urlValueFlags.contains(t[i - 1])) {
            if r.link == nil { r.link = a }
            i += 1
            continue
        }
        r.args.append(a)
        i += 1
    }
    return r
}

/// A pasted "yt-dlp … <link>" command: the parameters without the program name and the link, plus the link.
func splitCommand(_ text: String) -> (params: String, link: String?) {
    var t = shellSplit(text)
    if let f = t.first, isYtdlpName(f) { t.removeFirst() }
    var link: String?
    t = t.enumerated().filter { i, a in
        if link == nil, !a.hasPrefix("-"), looksLikeURL(a), !(i > 0 && urlValueFlags.contains(t[i - 1])) { link = a; return false }
        return true
    }.map { $0.element }
    return (shellJoin(t), link)
}

/// One parameter: its flag, its value (nil: none, or a flag that wasn't asked about), and the words it is written in.
private struct Parameter {
    var flag: String, value: String?, words: [String]
    /// ("-o subtitle:…" and the like name other files, not the video)
    var namesVideo: Bool {
        nameFlags.contains(flag) && value!.range(of: #"^(subtitle|thumbnail|description|annotation|infojson|link|chapter|pl_\w+):"#, options: .regularExpression) == nil
    }
    /// A name without anything of the video in it, such as "My talk.%(ext)s".
    var isFixedName: Bool { namesVideo && value!.range(of: #"%\((?!ext\))"#, options: .regularExpression) == nil }
}
private let nameFlags = ["-o", "--output"]

private func parameters(_ args: [String], _ valued: [String]) -> [Parameter] {
    var out: [Parameter] = [], i = 0
    while i < args.count {
        let a = args[i], long = a.hasPrefix("--"), eq = long ? a.firstIndex(of: "=") : nil
        let flag = long ? String(eq.map { a[..<$0] } ?? a[...]) : String(a.prefix(2))
        i += 1
        guard valued.contains(flag) else { out.append(Parameter(flag: a, value: nil, words: [a])); continue }
        if let attached = long ? eq.map({ String(a[a.index(after: $0)...]) }) : (a.count > 2 ? String(a.dropFirst(2)) : nil) {
            out.append(Parameter(flag: flag, value: attached, words: [a]))
        } else {
            out.append(Parameter(flag: flag, value: i < args.count ? args[i] : "", words: Array(args[(i - 1)..<min(i + 1, args.count)])))
            i += 1
        }
    }
    return out
}

/// Splits advanced parameters: those that fit every video, and those that were meant for one, a part of it
/// (--download-sections) or a fixed file name. Left on, they would cut and name the next videos too.
func forOneVideo(_ args: [String]) -> (lasting: [String], once: [String]) {
    let all = parameters(args, ["--download-sections"] + nameFlags), part = all.contains { $0.flag == "--download-sections" }
    let cuts = all.contains { $0.flag.hasPrefix("--sponsorblock-remove") || $0.flag.hasPrefix("--remove-chapters") }
    let one = { (p: Parameter) in p.flag == "--download-sections" || p.isFixedName || (part && !cuts && p.flag == "--force-keyframes-at-cuts") }
    return (all.filter { !one($0) }.flatMap(\.words), all.filter(one).flatMap(\.words))
}
/// For several videos at once: a fixed name can't fit them all, so YTD names them.
func withoutFixedName(_ args: [String]) -> [String] { parameters(args, nameFlags).filter { !$0.isFixedName }.flatMap(\.words) }
/// The user's own name for the file, with `suffix` before its type: "talk.%(ext)s" → "talk (2).%(ext)s".
func withNameSuffix(_ args: [String], _ suffix: String) -> [String] {
    if suffix.isEmpty { return args }
    return parameters(args, nameFlags).flatMap { p -> [String] in
        guard p.namesVideo, var v = p.value else { return p.words }
        let type = v.range(of: #"(\.%\(ext\)s|\.[A-Za-z0-9]{2,4})$"#, options: .regularExpression)
        v.insert(contentsOf: suffix, at: type?.lowerBound ?? v.endIndex)
        return [p.flag, v]
    }
}
/// Where the first part asked for with --download-sections begins, in seconds; nil = no such parameter, or one that isn't plain times.
func firstSection(_ args: [String]) -> Double? {
    let parts = parameters(args, ["--download-sections"]).compactMap(\.value).flatMap { v in v.hasPrefix("*") ? v.dropFirst().components(separatedBy: ",") : [""] }
    let starts = parts.map { p -> Double? in
        guard let r = p.range(of: #"^\s*\*?[0-9:.]+\s*-"#, options: .regularExpression) else { return nil }
        return parseTime(p[r].trimmingCharacters(in: CharacterSet(charactersIn: " *-")))
    }
    return starts.contains { $0 == nil } ? nil : starts.compactMap { $0 }.min()
}

struct AdvOption: Identifiable {
    enum Kind { case toggle, text(String), choice([String]) }
    let id: String
    let section: Int
    let kind: Kind
    let t: (String, String)
    let h: (String, String)
    let build: (String) -> [String]
    var title: String { L(t.0, t.1) }
    var help: String { L(h.0, h.1) }
    /// What it adds to the command, shown small under the explanation.
    var flags: String {
        switch kind {
        case .toggle: return shellJoin(build("1"))
        case .text(let p): return shellJoin(build(p))
        case .choice(let c): return shellJoin(build(c.first ?? ""))
        }
    }
}

let advSections: [(String, String)] = [("פורמט ואיכות", "Format & quality"), ("תוכן", "Content"), ("רשת", "Network"), ("קבצים", "Files")]

/// YouTube lists Hebrew subtitles under the old code "iw": asking for "he" asks for both.
func withHebrewAlias(_ args: [String]) -> [String] {
    func both(_ langs: String) -> String {
        let l = langs.split(separator: ",").map(String.init)
        return l.contains("he") && !l.contains("iw") ? l.flatMap { $0 == "he" ? ["he", "iw"] : [$0] }.joined(separator: ",") : langs
    }
    let flags = ["--sub-langs", "--sub-lang", "--srt-langs", "--srt-lang"]
    return args.enumerated().map { i, a in
        if i > 0, flags.contains(args[i - 1]) { return both(a) }
        if let eq = a.firstIndex(of: "="), flags.contains(String(a[..<eq])) { return a[...eq] + both(String(a[a.index(after: eq)...])) }
        return a
    }
}

let ytdlpCatalog: [AdvOption] = [
    AdvOption(id: "format", section: 0, kind: .text("137+140"),
              t: ("קוד פורמט", "Format code"),
              h: ("בחירה ידנית של הזרמים להורדה. אפשר לבחור מהטבלה של הסרטון. גובר על הרזולוציה והקודק שבמסך הראשי.",
                  "Picks exactly which streams to download. You can choose from the video's table. Overrides the resolution and codec on the main screen."),
              build: { ["-f", $0] }),
    AdvOption(id: "merge", section: 0, kind: .choice(["mp4", "mkv", "webm", "mov"]),
              t: ("סוג קובץ לחיבור", "Merge into"),
              h: ("סוג הקובץ שמתקבל כשמחברים וידאו ואודיו נפרדים.", "The file type used when separate video and audio are joined."),
              build: { ["--merge-output-format", $0] }),
    AdvOption(id: "remux", section: 0, kind: .choice(["mp4", "mkv", "mov"]),
              t: ("העברה לסוג קובץ אחר", "Remux to"),
              h: ("משנה את סוג הקובץ בלי לקודד מחדש: מהיר ובלי איבוד איכות.", "Changes the file type without re-encoding: fast, with no quality loss."),
              build: { ["--remux-video", $0] }),
    AdvOption(id: "sbremove", section: 1, kind: .toggle,
              t: ("הסרת קטעי חסות", "Cut out sponsor segments"),
              h: ("חותך פרסומות מובנות, קידום עצמי ובקשות להירשם לערוץ, לפי מאגר SponsorBlock.",
                  "Removes in-video ads, self-promotion and subscribe reminders, using the SponsorBlock database."),
              build: { _ in ["--sponsorblock-remove", "sponsor,selfpromo,interaction"] }),
    AdvOption(id: "sbmark", section: 1, kind: .toggle,
              t: ("סימון קטעי חסות כפרקים", "Mark sponsor segments as chapters"),
              h: ("לא חותך כלום. רק מוסיף פרקים, כדי שיהיה קל לדלג.", "Doesn't cut anything; adds chapters so they're easy to skip."),
              build: { _ in ["--sponsorblock-mark", "all"] }),
    AdvOption(id: "embedchapters", section: 1, kind: .toggle,
              t: ("פרקים בתוך הקובץ", "Chapters inside the file"),
              h: ("שומר את הפרקים של הסרטון בקובץ, כדי לקפוץ ביניהם בנגן.", "Keeps the video's chapters in the file so players can jump between them."),
              build: { _ in ["--embed-chapters"] }),
    AdvOption(id: "splitchapters", section: 1, kind: .toggle,
              t: ("קובץ לכל פרק", "A file per chapter"),
              h: ("בנוסף לקובץ המלא, שומר כל פרק כקובץ נפרד.", "Besides the full file, saves each chapter as its own file."),
              build: { _ in ["--split-chapters"] }),
    AdvOption(id: "embedsubs", section: 1, kind: .text("he,en"),
              t: ("כתוביות בתוך הקובץ", "Subtitles inside the file"),
              h: ("מטמיע כתוביות בשפות שכתובות כאן, כולל כתוביות אוטומטיות. אפשר להדליק ולכבות אותן בנגן.",
                  "Embeds subtitles in the languages listed, including auto-generated ones. They can be switched on and off in the player."),
              build: { ["--embed-subs", "--write-subs", "--write-auto-subs", "--sub-langs", $0] }),
    AdvOption(id: "mtime", section: 1, kind: .toggle,
              t: ("תאריך הקובץ = תאריך ההעלאה", "File date = upload date"),
              h: ("במקום תאריך ההורדה, הקובץ יקבל את התאריך שבו הסרטון עלה ליוטיוב.", "The file gets the date the video was uploaded instead of today's date."),
              // Guard against sites without upload_date (yt-dlp substitutes "NA", which would fail touch)
              build: { _ in ["--exec", "d=%(upload_date)q; case \"$d\" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) touch -t \"${d}1200\" %(filepath)q;; esac"] }),
    AdvOption(id: "rate", section: 2, kind: .text("5M"),
              t: ("הגבלת מהירות", "Speed limit"),
              h: ("מגביל את קצב ההורדה (5M = חמישה מגה-בייט בשנייה), כדי שהאינטרנט בבית לא ייחנק.",
                  "Caps the download rate (5M = five megabytes per second) so the rest of the network stays usable."),
              build: { ["-r", $0] }),
    AdvOption(id: "frags", section: 2, kind: .choice(["1", "8", "16"]),
              t: ("חלקים במקביל", "Parallel pieces"),
              h: ("כמה חלקים מורידים בבת אחת (רגיל: 4). יותר יכול להאיץ, ופחות יכול לעזור בחיבור חלש.",
                  "How many pieces download at once (normally 4). More can be faster; fewer can help on a weak connection."),
              build: { ["-N", $0] }),
    AdvOption(id: "ipv4", section: 2, kind: .toggle,
              t: ("רק IPv4", "IPv4 only"),
              h: ("לפעמים פותר חסימות או איטיות של יוטיוב.", "Sometimes fixes YouTube blocks or slowness."),
              build: { _ in ["-4"] }),
    AdvOption(id: "proxy", section: 2, kind: .text("socks5://127.0.0.1:1080"),
              t: ("פרוקסי", "Proxy"),
              h: ("מוריד דרך שרת פרוקסי או VPN.", "Downloads through a proxy server or VPN."),
              build: { ["--proxy", $0] }),
    AdvOption(id: "restrict", section: 3, kind: .toggle,
              t: ("שמות קבצים באנגלית בלבד", "Plain ASCII file names"),
              h: ("בלי עברית, רווחים ותווים מיוחדים. למערכות ולתוכנות ישנות.", "No Hebrew, spaces or special characters. For old systems and software."),
              build: { _ in ["--restrict-filenames"] }),
    AdvOption(id: "infojson", section: 3, kind: .toggle,
              t: ("קובץ נתונים מלא (JSON)", "Full metadata (JSON)"),
              h: ("כל המידע שיש על הסרטון בקובץ JSON, למשל לארכיון.", "Everything known about the video in a JSON file, e.g. for archiving."),
              build: { _ in ["--write-info-json"] }),
]

/// A command typed in one of the advanced fields, remembered for next time (parameters only, never the link or file names).
struct SavedCommand: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var ext: String = ""         // ffmpeg: the new file type that went with it
    var pinned = false
    var used = Date()
}

/// What ffmpeg does to the finished file.
struct FFStep: Codable, Equatable {
    var args: [String]
    var ext: String          // "" = same as the downloaded file
    var tag: String          // added to the new file's name
    var keepOriginal: Bool
    var sizeMB: Double?      // the most the new file may weigh; its parameters are worked out from the length (`smallArgs`)
}

/// A file of at most `mb` megabytes for this many seconds → kbit/s for the picture and the sound, and the height that looks
/// best at that rate; nil = the video is too long for the size.
func sizePlan(_ mb: Double, _ seconds: Double) -> (video: Int, audio: Int, height: Int)? {
    guard mb > 0, seconds > 0 else { return nil }
    let total = mb * 8000 * 0.95 / seconds                  // 5% for the file's own structure
    let audio = total >= 1500 ? 128 : total >= 600 ? 96 : total >= 300 ? 64 : 48, video = min(4000, Int((total - Double(audio)).rounded(.down)))
    return video < 100 ? nil : (video, audio, video >= 3000 ? 1080 : video >= 1000 ? 720 : video >= 450 ? 480 : 360)
}
/// The size typed for the "small" recipe, in megabytes (25 when it isn't a number).
func sizeLimit(_ typed: String) -> Double {
    let n = Double(typed.filter { $0.isASCII && ($0.isNumber || $0 == ".") }) ?? 0
    return n >= 1 && n <= 100_000 ? n : 25
}
func sizeText(_ mb: Double) -> String { mb == mb.rounded() ? String(Int(mb)) : String(mb) }
/// The "small" recipe's parameters for a plan.
func smallArgs(_ p: (video: Int, audio: Int, height: Int)) -> [String] {
    mainStreams + ["-vf", "scale=-2:'min(\(p.height),ih)'", "-c:v", "h264_videotoolbox", "-b:v", "\(p.video)k", "-pix_fmt", "yuv420p",
                   "-c:a", "aac", "-b:a", "\(p.audio)k", "-movflags", "+faststart"]
}

struct FFRecipe: Identifiable {
    let id: String
    let t: (String, String)
    let h: (String, String)
    let tag: String
    var fileOnly = false     // for a file that is already on the Mac (a download has these choices on the main screen)
    /// nil = doesn't apply to this kind of file
    let make: (_ kind: MediaKind, _ audio: AudioFormat) -> (args: [String], ext: String)?
    var title: String { L(t.0, t.1) }
    var help: String { L(h.0, h.1) }
}

private let mainStreams = ["-map", "0:V:0", "-map", "0:a:0?"]      // the real video (not the cover picture) and its sound

let ffRecipes: [FFRecipe] = [
    FFRecipe(id: "mp4", t: ("\u{200F}MP4 רגיל", "Regular MP4"),
             h: ("H.264 עם קול AAC. נפתח בכל תוכנה ובכל מכשיר.", "H.264 with AAC sound. Opens in every app and on every device."),
             tag: "H264", fileOnly: true,
             make: { k, _ in k == .video ? (mainStreams + ["-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p",
                                                          "-c:a", "aac", "-b:a", "256k", "-movflags", "+faststart"], "mp4") : nil }),
    FFRecipe(id: "mp3", t: ("\u{200F}MP3, רק הקול", "MP3, sound only"),
             h: ("פס הקול לבד, באיכות הגבוהה ביותר של MP3.", "The soundtrack alone, at MP3's highest quality."),
             tag: "MP3", fileOnly: true,
             make: { _, _ in (["-map", "0:a:0", "-c:a", "libmp3lame", "-q:a", "0"], "mp3") }),
    FFRecipe(id: "prores", t: ("\u{200F}ProRes לעריכה", "ProRes for editing"),
             h: ("קובץ גדול שרץ חלק ב-DaVinci Resolve, ב-Final Cut וב-Premiere. מקודד בשבב של המק, אז זה מהיר.",
                 "A large file that edits smoothly in DaVinci Resolve, Final Cut and Premiere. Encoded by the Mac's chip, so it's fast."),
             tag: "ProRes",
             make: { k, _ in k == .video ? (mainStreams + ["-c:v", "prores_videotoolbox", "-profile:v", "2", "-c:a", "pcm_s16le"], "mov") : nil }),
    FFRecipe(id: "hevc", t: ("\u{200F}HEVC: חצי מהגודל", "HEVC: half the size"),
             h: ("בערך אותה איכות בחצי מקום. נפתח בכל מכשיר של אפל.", "About the same quality in half the space. Opens on every Apple device."),
             tag: "HEVC",
             make: { k, _ in k == .video ? (mainStreams + ["-c:v", "hevc_videotoolbox", "-q:v", "60", "-tag:v", "hvc1",
                                                          "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"], "mp4") : nil }),
    FFRecipe(id: "small", t: ("קטן לשליחה", "Small, for sharing"),
             h: ("קובץ שלא עובר את הגודל שתבחר, לוואטסאפ ולמייל. האיכות מחושבת לפי אורך הסרטון.", "A file that stays under the size you choose, for WhatsApp and email. The quality follows from the video's length."),
             tag: "small",
             make: { k, _ in k == .video ? ([], "mp4") : nil }),       // worked out when the length is known: sizePlan, smallArgs
    FFRecipe(id: "vertical", t: ("אנכי 9:16", "Vertical 9:16"),
             h: ("חותך את מרכז התמונה לפורמט של סטוריז, שורטס וטיקטוק.", "Crops the middle of the picture to the Stories, Shorts and TikTok format."),
             tag: "9x16",
             make: { k, _ in k == .video ? (mainStreams + ["-vf", "crop='min(iw,ih*9/16)':ih,scale=1080:1920,setsar=1",
                                                          "-c:v", "h264_videotoolbox", "-q:v", "65", "-c:a", "aac", "-b:a", "192k"], "mp4") : nil }),
    FFRecipe(id: "loudnorm", t: ("השוואת עוצמת הקול", "Even out the volume"),
             h: ("מביא את הקול לעוצמה אחידה, לפי התקן של שירותי הסטרימינג. התמונה לא משתנה.",
                 "Brings the sound to a steady level, to the streaming-services standard. The picture isn't touched."),
             tag: "loudnorm",
             make: { k, a in
                 let f = ["-af", "loudnorm=I=-16:TP=-1.5:LRA=11"]
                 if k == .video { return (mainStreams + ["-c:v", "copy"] + f + ["-c:a", "aac", "-b:a", "256k"], "mp4") }
                 return a == .mp3 ? (["-map", "0:a:0"] + f + ["-c:a", "libmp3lame", "-q:a", "0"], "mp3")
                                  : (["-map", "0:a:0"] + f + ["-c:a", "aac", "-b:a", "256k"], "m4a")
             }),
    FFRecipe(id: "fps30", t: ("30 פריימים לשנייה", "30 frames per second"),
             h: ("ממיר סרטון של 60 פריימים ל-30, לתוכנות או למכשירים שמתקשים איתו.", "Turns a 60 fps video into 30 fps, for software or devices that struggle with it."),
             tag: "30fps",
             make: { k, _ in k == .video ? (mainStreams + ["-vf", "fps=30", "-c:v", "h264_videotoolbox", "-q:v", "65", "-c:a", "aac", "-b:a", "256k"], "mp4") : nil }),
    FFRecipe(id: "mute", t: ("בלי קול", "No sound"),
             h: ("מוריד את פס הקול. התמונה נשארת בדיוק כמו שהיא.", "Drops the soundtrack. The picture stays exactly as it is."),
             tag: "no audio",
             make: { k, _ in k == .video ? (["-map", "0:V:0", "-c:v", "copy", "-an"], "") : nil }),
    FFRecipe(id: "gif", t: ("GIF", "GIF"),
             h: ("אנימציה ברוחב 480 פיקסלים. מתאים לקטעים של כמה שניות, אז כדאי לשלב עם \"רק קטע\".",
                 "A 480-pixel-wide animation. Best for a few seconds, so combine it with \"Clip only\"."),
             tag: "GIF",
             make: { k, _ in k == .video ? (["-map", "0:V:0", "-vf", "fps=12,scale=480:-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse",
                                             "-loop", "0"], "gif") : nil }),
]

/// A pasted ffmpeg command: keeps only the processing part (no program name, input, overwrite flag or output file).
func parseFFmpegArgs(_ text: String) -> (args: [String], ext: String?) {
    var t = shellSplit(text)
    if let f = t.first, (f as NSString).lastPathComponent == "ffmpeg" { t.removeFirst() }
    var out: [String] = []
    var ext: String?
    var i = 0
    while i < t.count {
        let a = t[i]
        if a == "-i" { i += 2; continue }
        if a == "-y" || a == "-n" || a == "-hide_banner" || a == "-nostdin" { i += 1; continue }
        // the last word is the output file when it looks like a file name
        if i == t.count - 1, !a.hasPrefix("-"), !a.contains("="), Double(a) == nil {
            let e = (a as NSString).pathExtension
            if (2...5).contains(e.count), e.allSatisfy({ $0.isLetter || $0.isNumber }), e.first?.isLetter == true {
                ext = e.lowercased(); i += 1; continue
            }
        }
        out.append(a)
        i += 1
    }
    return (out, ext)
}

/// One row of a video's format table.
struct FormatRow: Identifiable {
    enum Kind { case video, audio, both }
    let id: String
    let ext: String
    let res: String
    let fps: Int?
    let vcodec: String
    let acodec: String
    let kbps: Int?
    let size: Int64?
    let note: String
    let kind: Kind

    init?(_ f: [String: Any]) {
        guard let id = f["format_id"] as? String else { return nil }
        // "none" means there is no such stream; a codec that isn't stated (common in HLS) is there, only unknown
        let audioOnly = (f["resolution"] as? String) == "audio only"
        let vc = (f["vcodec"] as? String) ?? (audioOnly ? "none" : "?"), ac = (f["acodec"] as? String) ?? "?"
        let note = (f["format_note"] as? String) ?? ""
        if vc == "none" && ac == "none" { return nil }                 // storyboards and the like
        if (f["protocol"] as? String)?.contains("mhtml") == true { return nil }
        self.id = id
        ext = (f["ext"] as? String) ?? ""
        let w = (f["width"] as? NSNumber)?.intValue ?? 0, h = (f["height"] as? NSNumber)?.intValue ?? 0
        res = vc == "none" ? L("אודיו", "audio") : (w > 0 && h > 0 ? "\(w)×\(h)" : ((f["resolution"] as? String) ?? ""))
        fps = (f["fps"] as? NSNumber).map { Int($0.doubleValue.rounded()) }.flatMap { $0 > 0 ? $0 : nil }
        vcodec = vc == "none" ? "" : vc.split(separator: ".").first.map(String.init) ?? vc
        acodec = ac == "none" ? "" : ac.split(separator: ".").first.map(String.init) ?? ac
        kbps = (f["tbr"] as? NSNumber).map { Int($0.doubleValue.rounded()) }
        size = ((f["filesize"] as? NSNumber) ?? (f["filesize_approx"] as? NSNumber))?.int64Value
        let hdr = (f["dynamic_range"] as? String).flatMap { $0 == "SDR" ? nil : $0 }
        self.note = [note, hdr].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        kind = vc == "none" ? .audio : (ac == "none" ? .video : .both)
    }
}
