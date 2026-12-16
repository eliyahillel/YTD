// YTD — native macOS front-end for yt-dlp
// Build: ./build.sh  (installs to ~/Applications/YTD.app)

import SwiftUI
import AppKit
import UserNotifications
import Network
import SQLite3
import CommonCrypto
import Security
import CryptoKit
#if STANDALONE
import Sparkle
#endif

// MARK: - External tools

enum Tools {
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    /// A newer yt-dlp from GitHub (the official macOS build), used only while Homebrew lags behind
    /// a release. Installed on request after a failed download, removed once Homebrew catches up.
    static var githubDir: String {
        ProcessInfo.processInfo.environment["YTD_GHDIR"]                // test hook: keep tests out of the real folder
            ?? NSHomeDirectory() + "/Library/Application Support/YTD/yt-dlp-github"
    }
    static var githubYtdlp: String { githubDir + "/yt-dlp_macos" }

    /// The standalone build carries its tools inside the app: `Contents/Resources/bin` (ffmpeg, ffprobe, deno)
    /// and `Contents/Resources/yt-dlp` (the official folder build of yt-dlp). Homebrew isn't needed then.
    static let bundledBin: String? = {
        guard let r = Bundle.main.resourcePath, FileManager.default.isExecutableFile(atPath: r + "/bin/ffmpeg") else { return nil }
        return r + "/bin"
    }()
    static var isStandalone: Bool { bundledBin != nil }
    static var bundledYtdlp: String? {
        guard let r = Bundle.main.resourcePath else { return nil }
        let p = r + "/yt-dlp/yt-dlp_macos"
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    static func find(_ name: String) -> String? {
        if name == "yt-dlp", FileManager.default.isExecutableFile(atPath: githubYtdlp) { return githubYtdlp }
        if isStandalone {
            if name == "yt-dlp", let p = bundledYtdlp { return p }
            if let dir = bundledBin, FileManager.default.isExecutableFile(atPath: dir + "/" + name) { return dir + "/" + name }
        }
        return findSystem(name)
    }

    /// The yt-dlp that a newer GitHub copy replaces: the app's own (standalone) or Homebrew's.
    static var baseYtdlp: String? { isStandalone ? bundledYtdlp : findSystem("yt-dlp") }

    /// The tool from Homebrew or the system, ignoring the GitHub copy of yt-dlp.
    static func findSystem(_ name: String) -> String? {
        for dir in searchPaths {
            let p = dir + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static var environment: [String: String] {
        var e = ProcessInfo.processInfo.environment
        // the app's own tools first (yt-dlp finds deno and ffmpeg on the PATH)
        e["PATH"] = ((bundledBin.map { [$0] } ?? []) + searchPaths + [e["PATH"] ?? ""]).joined(separator: ":")
        e["LC_ALL"] = "en_US.UTF-8"
        e["LANG"] = "en_US.UTF-8"
        e["PYTHONUNBUFFERED"] = "1"
        e["HOMEBREW_NO_ENV_HINTS"] = "1"
        e["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        return e
    }
}

struct RunResult {
    var status: Int32
    var out: String
    var err: String
}

/// Splits a byte stream into lines (on \n or \r).
final class LineReader {
    private var buffer = Data()
    private let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }

    func feed(_ data: Data) {
        buffer.append(data)
        while let i = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let line = String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...i)
            if !line.isEmpty { handler(line) }
        }
    }

    func flush() {
        if !buffer.isEmpty {
            handler(String(decoding: buffer, as: UTF8.self))
            buffer.removeAll()
        }
    }
}

/// Runs a process; streams lines to `onLine` (on a background queue) and returns everything at the end.
func runProcess(_ exe: String, _ args: [String],
                started: ((Process) -> Void)? = nil,
                onLine: ((String, Bool) -> Void)? = nil) async -> RunResult {
    await withCheckedContinuation { (cont: CheckedContinuation<RunResult, Never>) in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = Tools.environment
        p.standardInput = FileHandle.nullDevice
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        let queue = DispatchQueue(label: "proc.lines")
        var outAll = "", errAll = ""
        let outReader = LineReader { l in outAll += l + "\n"; onLine?(l, false) }
        let errReader = LineReader { l in errAll += l + "\n"; onLine?(l, true) }

        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { queue.async { outReader.feed(d) } }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { queue.async { errReader.feed(d) } }
        }
        p.terminationHandler = { proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let restOut = outPipe.fileHandleForReading.readDataToEndOfFile()
            let restErr = errPipe.fileHandleForReading.readDataToEndOfFile()
            queue.async {
                outReader.feed(restOut); outReader.flush()
                errReader.feed(restErr); errReader.flush()
                cont.resume(returning: RunResult(status: proc.terminationStatus, out: outAll, err: errAll))
            }
        }
        do {
            try p.run()
            started?(p)
        } catch {
            cont.resume(returning: RunResult(status: -1, out: "", err: error.localizedDescription))
        }
    }
}

// MARK: - Language

/// Interface language: Hebrew or English. Default follows the system language.
enum Lang {
    static var hebrew = true
    static func resolve(_ setting: String) -> Bool {
        switch setting {
        case "he": return true
        case "en": return false
        default: return (Locale.preferredLanguages.first ?? "en").hasPrefix("he")
        }
    }
}

func L(_ he: String, _ en: String) -> String { Lang.hebrew ? he : en }

// MARK: - What's new

/// One version's notes for people who use the app (not the developer's changelog in PROJECT.md):
/// `whatsnew.json` in the repo, shipped inside the app and attached to every GitHub release.
struct WhatsNewItem: Decodable {
    let icon: String      // an SF Symbol
    let he: String
    let en: String
    var text: String { L(he, en) }
}
struct WhatsNewVersion: Decodable, Identifiable {
    let version: String
    let date: String?
    let items: [WhatsNewItem]
    var id: String { version }
}
enum WhatsNew {
    /// The newest release's copy; it lists every version, so an older app can show what it would get.
    static let remoteURL = "https://github.com/eliyahillel/YTD/releases/latest/download/whatsnew.json"

    static func decode(_ data: Data) -> [WhatsNewVersion] {
        struct File: Decodable { let versions: [WhatsNewVersion] }
        return ((try? JSONDecoder().decode(File.self, from: data))?.versions ?? [])
            .sorted { AppModel.isNewer($0.version, than: $1.version) }      // newest first
    }
    static var bundled: [WhatsNewVersion] {
        guard let p = Bundle.main.path(forResource: "whatsnew", ofType: "json"),
              let d = FileManager.default.contents(atPath: p) else { return [] }
        return decode(d)
    }
    /// Versions after `after` (nil = none) up to and including `upTo`.
    static func between(_ list: [WhatsNewVersion], after: String?, upTo: String) -> [WhatsNewVersion] {
        list.filter { v in !AppModel.isNewer(v.version, than: upTo) && (after.map { a in AppModel.isNewer(v.version, than: a) } ?? true) }
    }
}

// MARK: - Time helpers

func parseTime(_ raw: String) -> Double? {
    let s = raw.replacingOccurrences(of: " ", with: "").lowercased()
    if s.isEmpty { return nil }
    if s.range(of: #"^([0-9]+(\.[0-9]+)?[hms])+$"#, options: .regularExpression) != nil {
        let re = try! NSRegularExpression(pattern: #"([0-9]+(?:\.[0-9]+)?)([hms])"#)
        var total = 0.0
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            let v = Double(s[Range(m.range(at: 1), in: s)!])!
            switch s[Range(m.range(at: 2), in: s)!] {
            case "h": total += v * 3600
            case "m": total += v * 60
            default: total += v
            }
        }
        return total
    }
    if s.range(of: #"^[0-9]+(\.[0-9]+)?(:[0-9]+(\.[0-9]+)?){0,2}$"#, options: .regularExpression) != nil {
        return s.split(separator: ":").reduce(0.0) { $0 * 60 + Double($1)! }
    }
    return nil
}

/// A clip time as the user types it. Digits only read like a clock without the colons (same as the
/// YTDavinci panel): "12" → 0:12, "145" → 1:45, "13000" → 1:30:00 — the last two digits are seconds, the two
/// before them minutes. Anything else as `parseTime` ("1:30", "1.5", "1m30s"). A `?t=90` in a link is *not*
/// typed text and keeps meaning 90 seconds (`parseTime`).
func parseTypedTime(_ raw: String) -> Double? {
    let s = raw.replacingOccurrences(of: " ", with: "")
    if !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }) {
        let d = Array(String(repeating: "0", count: max(0, 6 - s.count)) + s)
        let n = { (r: Range<Int>) in Double(String(d[r]))! }
        return n(0..<(d.count - 4)) * 3600 + n((d.count - 4)..<(d.count - 2)) * 60 + n((d.count - 2)..<d.count)
    }
    return parseTime(raw)
}

/// How a clip time is shown in its field: 00:12, 01:45, 1:30:00 (fractions of a second are kept).
func fieldTime(_ t: Double) -> String {
    let whole = Int(t), h = whole / 3600, m = (whole % 3600) / 60, sec = whole % 60
    var out = h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    let frac = t - Double(whole)
    if frac > 0.0005 {
        var f = String(format: "%.3f", frac)
        while f.hasSuffix("0") { f.removeLast() }
        out += String(f.dropFirst())          // ".5"
    }
    return out
}

func formatTime(_ t: Double) -> String {
    let s = Int(t.rounded())
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

func qualityLabel(_ h: Int) -> String {
    switch h {
    case 2160...: return "4K"
    case 1440...: return "1440p"
    default: return "\(h)p"
    }
}

func looksLikeURL(_ s: String) -> Bool {
    (s.hasPrefix("http://") || s.hasPrefix("https://")) && !s.contains(" ") && !s.contains("\n")
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Network state

/// Knows whether the Mac is online, so a download can wait for the connection instead of failing.
final class Net {
    static let shared = Net()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var _online = true
    var online: Bool { lock.lock(); defer { lock.unlock() }; return _online }
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock(); self._online = path.status == .satisfied; self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "net.monitor"))
    }
}

final class Flag { var on = false }
final class ProcBox { var p: Process? }

// MARK: - Links

/// Pulls a usable link out of whatever was pasted: text around it, a missing "https://", a bare channel address.
func normalizeLink(_ raw: String) -> String? {
    let text = raw.trimmed
    if text.isEmpty { return nil }
    var link: String?
    if let r = text.range(of: #"https?://[^\s<>"']+"#, options: .regularExpression) {
        link = String(text[r])
    } else if !text.contains(" "), !text.contains("\n"),
              text.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/\S+$"#, options: .regularExpression) != nil {
        link = "https://" + text
    }
    guard var l = link else { return nil }
    while let last = l.last, ".,;)]>".contains(last) { l.removeLast() }
    // A channel's home page lists tabs, not videos → go straight to its videos
    if l.range(of: #"^https?://(www\.|m\.)?youtube\.com/(@[^/?#]+|channel/[^/?#]+|c/[^/?#]+|user/[^/?#]+)/?$"#,
               options: .regularExpression) != nil {
        l = (l.hasSuffix("/") ? String(l.dropLast()) : l) + "/videos"
    }
    return l
}

func isYouTube(_ url: String) -> Bool { url.contains("youtube.com") || url.contains("youtu.be") }

// MARK: - What went wrong

/// Every way a download can fail, grouped by what can be done about it.
enum Failure: Equatable {
    case offline        // no connection at all → wait for it
    case network        // dropped / timed out → retry, resume
    case rateLimited    // the site says "slow down" → wait longer
    case botCheck       // the site suspects automation → update, other routes, sign-in
    case auth           // needs an account (age, members, private)
    case cookies        // couldn't read the browser's account
    case extraction     // yt-dlp couldn't work the page out → update, other routes
    case embed          // cover art / details couldn't be written into the file
    case convert        // converting to H.264 failed
    case postprocess    // merging or another finishing step failed
    case nameTooLong
    case folder         // can't write to the destination
    case diskFull
    case unavailable    // nothing to be done: removed, blocked, not started…
}

/// "240 KB" / "240 ק״ב" in the app's language, not the system's.
func fileSize(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: Lang.hebrew ? "he" : "en")))
}

func classify(_ rawErr: String, lastPP: String?) -> Failure {
    let e = rawErr.lowercased()
    func has(_ needles: String...) -> Bool { needles.contains { e.contains($0) } }

    if has("no space left", "errno 28", "disk quota") { return .diskFull }
    if has("file name too long", "errno 63") { return .nameTooLong }
    if has("cookie"), has("could not find", "failed to decrypt", "cookies database", "binarycookies", "keyring",
                          "unsupported browser", "could not copy") { return .cookies }
    if has("not a bot", "page needs to be reloaded") { return .botCheck }
    if has("http error 429", "too many requests", "try again later", "rate-limit", "rate limit") { return .rateLimited }
    if has("confirm your age", "age-restricted", "age restricted", "inappropriate for some users", "members-only",
           "members only", "join this channel", "private video", "sign in to", "login required", "log in to",
           "requires authentication") { return .auth }
    if has("video unavailable", "video is unavailable", "has been removed", "unsupported url", "is not a valid url", "has been terminated",
           "in your country", "copyright", "drm", "live event will begin", "premieres in",
           "this video is not available", "no longer available", "does not exist") { return .unavailable }
    if has("permission denied", "operation not permitted", "read-only file system", "errno 13", "errno 30",
           "unable to create directory", "unable to open for writing") { return .folder }
    if has("getaddrinfo", "nodename nor servname", "name or service not known", "network is unreachable",
           "temporary failure in name resolution", "no route to host", "failed to resolve", "appears to be offline") {
        return .offline
    }
    if has("timed out", "timeout", "connection reset", "connection refused", "connection aborted", "remote end closed",
           "incompleteread", "incomplete read", "http error 5", "broken pipe", "connection broken", "unable to connect",
           "transporterror", "unable to download webpage", "eof occurred", "fragment", "giving up after") {
        return .network
    }
    let pp = (lastPP ?? "").lowercased()
    if has("thumbnail") || pp.contains("thumbnail") || pp.contains("metadata") || pp.contains("embedsub") {
        if has("postprocessing", "ffmpeg", "error", "supported filetypes") { return .embed }
    }
    if pp.contains("videoconvertor") || pp.contains("remux") || has("error while opening encoder", "unknown encoder") {
        return .convert
    }
    // ffmpeg refused its own command (e.g. a codec the container can't hold): retrying won't help
    if has("conversion failed", "nothing was written", "could not write header", "invalid argument",
           "error initializing output stream", "error opening output") { return .postprocess }
    if has("ffmpeg exited") && lastPP == nil { return .network }     // the download itself broke off
    if has("postprocessing", "ffmpeg exited", "conversion failed", "error opening output") { return .postprocess }
    return .extraction
}

func friendlyError(_ err: String, _ f: Failure? = nil) -> String {
    let e = err.lowercased()
    let checks: [(String, String)] = [
        ("private video", L("זה סרטון פרטי. אם שיתפו אותו איתך, התחבר דרך הדפדפן ונסה שוב.", "This video is private. If it was shared with you, sign in through your browser and try again.")),
        ("members-only", L("הסרטון לחברי ערוץ בלבד. התחבר דרך הדפדפן עם חשבון שחבר בערוץ.", "This video is for channel members only. Sign in through your browser with a member account.")),
        ("join this channel", L("הסרטון לחברי ערוץ בלבד. התחבר דרך הדפדפן עם חשבון שחבר בערוץ.", "This video is for channel members only. Sign in through your browser with a member account.")),
        ("confirm your age", L("לסרטון יש הגבלת גיל. התחבר דרך הדפדפן ונסה שוב.", "This video is age-restricted. Sign in through your browser and try again.")),
        ("in your country", L("הסרטון חסום במדינה שלך. אפשר לנסות דרך VPN או פרוקסי (במסך מתקדם).", "This video is blocked in your country. You can try a VPN or a proxy (in Advanced).")),
        ("copyright", L("הסרטון הוסר בגלל זכויות יוצרים", "The video was removed over a copyright claim")),
        ("has been terminated", L("הערוץ שהעלה את הסרטון נסגר", "The channel that uploaded this video was closed")),
        ("drm", L("הסרטון מוגן מפני העתקה (DRM) ואי אפשר להוריד אותו", "This video is copy-protected (DRM) and can't be downloaded")),
        ("live event will begin", L("השידור החי עוד לא התחיל", "The live stream hasn't started yet")),
        ("premieres in", L("הסרטון עוד לא שודר (בכורה מתוזמנת)", "This video hasn't premiered yet")),
        ("video unavailable", L("הסרטון לא זמין (נמחק, חסום או פרטי)", "Video unavailable (removed, blocked or private)")),
        ("video is unavailable", L("הסרטון לא זמין (נמחק, חסום או פרטי)", "Video unavailable (removed, blocked or private)")),
        ("has been removed", L("הסרטון הוסר", "The video was removed")),
        ("unsupported url", L("האתר או הקישור לא נתמכים", "This site or link is not supported")),
        ("is not a valid url", L("הקישור לא תקין", "The link is not valid")),
        ("certificate_verify_failed", L("בעיית אבטחה בחיבור. VPN, אנטי-וירוס או רשת ארגונית מפריעים לחיבור המאובטח.", "Secure connection problem. A VPN, antivirus or office network is interfering.")),
        ("requested format is not available", L("האיכות שביקשת לא זמינה לסרטון הזה כרגע. נסה רזולוציה או קודק אחרים.", "The requested quality isn't available for this video right now. Try another resolution or codec.")),
        ("nothing was written into output file", L("ffmpeg סירב לפקודת ההמרה (לא נכתב כלום לקובץ). זו בעיה ב-YTD ולא ברשת: העתק את יומן ההורדה (כפתור הלוח) ושלח למפתח.", "ffmpeg refused the conversion (nothing was written to the file). This is a YTD problem, not your network: copy the download log (the clipboard button) and send it to the developer.")),
        ("http error 403", L("יוטיוב חסם את ההורדה (שגיאה 403). בדרך כלל עדכון של yt-dlp פותר את זה: הגדרות ← בדוק עדכונים.", "YouTube blocked the download (error 403). A yt-dlp update usually fixes this: Settings → Check for updates.")),
        ("no space left", L("אין מספיק מקום בדיסק. פנה מקום ולחץ על נסה שוב.", "Not enough disk space. Free some space and press Try again.")),
    ]
    for (needle, text) in checks where e.contains(needle) { return text }
    switch f ?? classify(err, lastPP: nil) {
    case .offline: return L("אין חיבור לאינטרנט. כשהחיבור יחזור, לחץ על נסה שוב.", "No internet connection. Press Try again once you're back online.")
    case .network: return L("החיבור נפל שוב ושוב. בדוק את הרשת ונסה שוב.", "The connection kept dropping. Check your network and try again.")
    case .rateLimited: return L("יוטיוב מגביל כרגע הורדות מהרשת שלך. נסה שוב בעוד כמה דקות.", "YouTube is limiting downloads from your network right now. Try again in a few minutes.")
    case .botCheck: return L("יוטיוב חושד שזו הורדה אוטומטית וחוסם אותה. התחבר דרך הדפדפן, או נסה שוב מאוחר יותר.", "YouTube suspects an automated download and is blocking it. Sign in through your browser, or try again later.")
    case .auth: return L("הסרטון דורש התחברות ליוטיוב. בחר דפדפן שמחובר ליוטיוב ונסה שוב.", "This video requires signing in to YouTube. Pick a browser that's signed in to YouTube and try again.")
    case .cookies: return L("לא הצלחתי לקרוא את החשבון מהדפדפן. נסה דפדפן אחר, או אשר את הגישה כש-macOS שואל.", "Couldn't read the account from the browser. Try another browser, or allow access when macOS asks.")
    case .diskFull: return L("אין מספיק מקום בדיסק. פנה מקום ולחץ על נסה שוב.", "Not enough disk space. Free some space and press Try again.")
    case .nameTooLong: return L("שם הקובץ ארוך מדי", "The file name is too long")
    case .folder: return L("אי אפשר לכתוב לתיקיית ההורדות. בחר תיקייה אחרת.", "Can't write to the downloads folder. Choose another folder.")
    case .convert: return L("ההמרה ל-H.264 נכשלה. נסה VP9 או AV1, או 1080p ומטה (בלי המרה).", "Converting to H.264 failed. Try VP9 or AV1, or 1080p and below (no conversion).")
    case .embed, .postprocess: return L("העיבוד הסופי של הקובץ נכשל. נסה לכבות \"הטמע פרטים ותמונת עטיפה\" בהגדרות.", "Finishing the file failed. Try turning off \"Embed details and cover art\" in Settings.")
    case .unavailable, .extraction: break
    }
    let lines = err.split(separator: "\n").map(String.init)
    var line = lines.last(where: { $0.hasPrefix("ERROR:") }) ?? lines.last ?? ""
    line = line.replacingOccurrences(of: "ERROR: ", with: "")
    if let r = line.range(of: #"^\[[^\]]+\] [^:]+: "#, options: .regularExpression) { line.removeSubrange(r) }
    if (f ?? .extraction) == .extraction {
        // nothing in the ladder helped: say so in plain words, keep the technical line for whoever looks into it
        let plain = L("ההורדה נכשלה גם אחרי כמה ניסיונות בדרכים שונות. לרוב זה שינוי בצד של האתר שנפתר בעדכון הבא.",
                      "The download failed even after trying several routes. Usually the site changed something and the next update fixes it.")
        return line.isEmpty ? plain : plain + " (" + String(line.prefix(90)) + ")"
    }
    return line.isEmpty ? L("שגיאה לא ידועה", "Unknown error") : line
}

// MARK: - Checking the finished file

struct MediaProbe {
    var duration: Double?
    var hasVideo = false
    var hasAudio = false
    var shortSide: Int?
    var source: String?       // the link yt-dlp wrote into the file
}

/// Reads a media file's real properties. nil = the file can't be read (broken).
func probeMedia(_ path: String) async -> MediaProbe? {
    guard let ff = Tools.find("ffprobe") else { return nil }
    let r = await runProcess(ff, ["-v", "error", "-show_streams", "-show_format", "-of", "json", path])
    guard r.status == 0, let data = r.out.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let format = obj["format"] as? [String: Any] else { return nil }
    var p = MediaProbe()
    p.duration = (format["duration"] as? String).flatMap { Double($0) }
    for s in obj["streams"] as? [[String: Any]] ?? [] {
        let type = s["codec_type"] as? String
        let cover = ((s["disposition"] as? [String: Any])?["attached_pic"] as? NSNumber)?.intValue == 1
        if type == "audio" { p.hasAudio = true }
        if type == "video", !cover {
            p.hasVideo = true
            if let w = (s["width"] as? NSNumber)?.intValue, let h = (s["height"] as? NSNumber)?.intValue, w > 0, h > 0 {
                p.shortSide = min(w, h)
            }
        }
    }
    for (k, v) in format["tags"] as? [String: Any] ?? [:] where ["purl", "comment"].contains(k.lowercased()) {
        if let s = v as? String, s.contains("http") { p.source = (p.source ?? "") + " " + s }
    }
    return p
}

enum Verdict: Equatable {
    case ok, missing, corrupt, noVideo, noAudio, otherVideo
    case truncated(got: Double, want: Double)
}

/// What has already been tried to rescue one download.
struct Remedies {
    var updated = false
    var extractStep = 0         // 0 normal · 1 another YouTube client · 2 IPv4 only · 3 low-quality clients (last resort)
    var noEmbed = false
    var softwareEncode = false
    var noCookies = false
    var shortName = false
    var forceOverwrite = false
    var cleanRetry = false
    var acceptLow = false       // nothing gave full quality → take what there is
    var networkTries = 0
    var rateTries = 0
    var validationTries = 0
    var lastDuration: Double?
    var bestRes: Int?
    var bestStep: Int?

    var describe: String {
        var p: [String] = ["route \(extractStep)"]
        if updated { p.append("updated") }
        if noEmbed { p.append("no-embed") }
        if softwareEncode { p.append("software-encode") }
        if noCookies { p.append("no-cookies") }
        if shortName { p.append("short-name") }
        if forceOverwrite { p.append("overwrite") }
        if acceptLow { p.append("accept-low") }
        return p.joined(separator: ", ")
    }
}

struct QualityGap { let got: Int; let want: Int; let certain: Bool }

func killTree(_ p: Process) {
    let k = Process()
    k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    k.arguments = ["-TERM", "-P", "\(p.processIdentifier)"]
    try? k.run()
    p.terminate()
}

// MARK: - Download options

enum MediaKind: String, Codable { case video, audio }
enum VideoCodec: String, CaseIterable, Codable {
    case h264, vp9, av1
    var title: String {
        switch self {
        case .h264: return "H.264"
        case .vp9: return "VP9"
        case .av1: return "AV1"
        }
    }
    /// yt-dlp's name for the codec in -S sorting
    var sortName: String {
        switch self {
        case .h264: return "h264"
        case .vp9: return "vp9"
        case .av1: return "av01"
        }
    }
    static func family(of vcodec: String) -> VideoCodec? {
        let v = vcodec.lowercased()
        if v.hasPrefix("avc") || v.hasPrefix("h264") { return .h264 }
        if v.hasPrefix("vp9") || v.hasPrefix("vp09") { return .vp9 }
        if v.hasPrefix("av01") || v.hasPrefix("av1") { return .av1 }
        return nil
    }
}
enum AudioFormat: String, CaseIterable, Codable {
    case mp3, m4a
    var title: String {
        switch self {
        case .mp3: return "MP3"
        case .m4a: return L("M4A (מקורי)", "M4A (original)")
        }
    }
}

func heightLabel(_ h: Int) -> String {
    switch h {
    case 2160...: return "\(h)p · 4K"
    case 1440..<2160: return "\(h)p · 2K"
    default: return "\(h)p"
    }
}

struct DownloadOptions: Codable {
    var kind: MediaKind
    var maxHeight: Int          // 0 = best available
    var codec: VideoCodec
    var audioFormat: AudioFormat
    var subs: Bool
    var thumb: Bool
    var infoFile: Bool
    var maxH264: Int            // highest height this video has natively in H.264
    var videoMax: Int?
    var exactCut = false        // a clip: cut precisely, which re-encodes to H.264
    var embed = true            // write title/channel/date and the cover image into the file
    var autoSubs: Bool?         // nil/true: also YouTube's automatic subtitles; false: only the creator's
    var extra: [String]?        // advanced: more yt-dlp parameters
    var ffmpeg: FFStep?         // advanced: ffmpeg processing after the download

    /// The advanced parameters pick the streams themselves, so the app's quality checks don't apply.
    var overridesFormat: Bool {
        (extra ?? []).contains { a in
            let n = a.hasPrefix("--") ? String(a.split(separator: "=").first ?? "") : a
            return ["-f", "--format", "-S", "--format-sort", "-x", "--extract-audio"].contains(n)
        }
    }

    /// Parameters that make the file legitimately shorter than the video.
    var changesLength: Bool {
        (extra ?? []).contains { a in
            ["--sponsorblock-remove", "--download-sections", "--remove-chapters", "--postprocessor-args", "--ppa",
             "--exec", "--use-postprocessor"].contains { a.hasPrefix($0) }
        }
    }

    var hasExtras: Bool { subs || thumb || infoFile }

    /// The height we'll actually get.
    var targetHeight: Int? {
        let cap = maxHeight == 0 ? Int.max : maxHeight
        if let vm = videoMax { return min(cap, vm) }
        return maxHeight == 0 ? nil : maxHeight
    }

    var needsConversion: Bool {
        kind == .video && codec == .h264 && (targetHeight ?? Int.max) > maxH264
    }

    var summary: String {
        var parts: [String] = []
        if kind == .audio {
            parts.append(audioFormat.rawValue.uppercased())
        } else {
            parts.append(targetHeight.map { qualityLabel($0) } ?? L("הטובה ביותר", "Best"))
            if exactCut && codec != .h264 { parts.append(L("H.264 (חיתוך מדויק)", "H.264 (exact cut)")) }
            else { parts.append(needsConversion ? L("H.264 (המרה)", "H.264 (converted)") : codec.title) }
        }
        if subs { parts.append(L("כתוביות", "Subtitles")) }
        if thumb { parts.append(L("תמונה", "Thumbnail")) }
        if infoFile { parts.append(L("תיאור", "Description")) }
        if let e = extra, !e.isEmpty { parts.append("yt-dlp+") }
        if let f = ffmpeg { parts.append("ffmpeg: \(f.tag)") }
        return parts.joined(separator: " · ")
    }

    func args(softwareEncode: Bool = false) -> [String] {
        #if arch(arm64)
        let vt = "-q:v 60"
        #else
        let vt = "-b:v 40M"
        #endif
        var a: [String]
        if kind == .audio {
            switch audioFormat {
            case .mp3: a = ["-f", "ba/b", "-x", "--audio-format", "mp3", "--audio-quality", "0"]
            case .m4a: a = ["-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", "m4a"]
            }
        } else {
            // "hdr:SDR" first: an HDR stream converted or opened without tone mapping looks washed out
            let res = maxHeight == 0 ? "res" : "res:\(maxHeight)"
            if codec == .h264 && !needsConversion {
                a = ["-f", "bv*+ba/b", "-S", "hdr:SDR,vcodec:h264,\(res),acodec:m4a", "--merge-output-format", "mp4"]
            } else if codec == .h264 {
                // H.264 encoding tops out at 4K
                let convRes = (maxHeight == 0 || maxHeight > 2160) ? "res:2160" : res
                let enc = softwareEncode ? "-c:v libx264 -crf 17 -preset medium" : "-c:v h264_videotoolbox \(vt)"
                a = ["-f", "bv*+ba/b", "-S", "hdr:SDR,\(convRes)", "--merge-output-format", "mkv", "--recode-video", "mp4",
                     "--postprocessor-args", "VideoConvertor:\(enc) -pix_fmt yuv420p -c:a aac -b:a 320k"]
            } else {
                // Resolution first, then the chosen codec (falls back to the next best if the video lacks it)
                a = ["-f", "bv*+ba/b", "-S", "hdr:SDR,\(res),vcodec:\(codec.sortName),acodec:m4a", "--merge-output-format", "mp4"]
            }
        }
        if subs {
            // --ignore-errors: a subtitle that fails (YouTube often refuses translated ones) must not cancel the video
            a += ["--write-subs"] + (autoSubs == false ? [] : ["--write-auto-subs"])
            a += ["--sub-langs", "he,en,-live_chat", "--convert-subs", "srt", "--ignore-errors", "--sleep-subtitles", "1"]
        }
        if thumb { a += ["--write-thumbnail", "--convert-thumbnails", "jpg"] }
        if embed { a += ["--embed-metadata", "--embed-thumbnail", "--convert-thumbnails", "jpg"] }
        return a
    }
}

let browsers: [(id: String, name: String)] = [
    ("chrome", "Chrome"), ("safari", "Safari"), ("firefox", "Firefox"),
    ("brave", "Brave"), ("edge", "Edge"), ("arc", "Arc"),
]

/// Only the browsers that are actually on this Mac.
var installedBrowsers: [(id: String, name: String)] {
    let apps = ["chrome": "Google Chrome", "safari": "Safari", "firefox": "Firefox",
                "brave": "Brave Browser", "edge": "Microsoft Edge", "arc": "Arc"]
    let dirs = ["/Applications", NSHomeDirectory() + "/Applications"]
    let found = browsers.filter { b in
        dirs.contains { FileManager.default.fileExists(atPath: "\($0)/\(apps[b.id] ?? b.name).app") }
    }
    return found.isEmpty ? browsers : found
}

// MARK: - Signing in: only YouTube's cookies, only from the profile the user picked
//
// yt-dlp's own --cookies-from-browser decrypts every cookie in the browser (bank, mail, everything) and asks
// macOS to let its Python read the browser's key. Instead, YTD reads just the youtube.com / google.com cookies
// of one profile, writes them to a private temporary file for a single yt-dlp run, and deletes it right after.

struct BrowserProfile: Identifiable, Hashable {
    let id: String          // Chromium: the profile folder ("Default", "Profile 2"); Firefox: the profile's full path
    let name: String
}

/// Chromium-based browsers: where their data lives, and the Keychain item that holds their cookie key.
let chromiumBrowsers: [String: (dir: String, service: String, account: String)] = [
    "chrome": ("Google/Chrome", "Chrome Safe Storage", "Chrome"),
    "brave": ("BraveSoftware/Brave-Browser", "Brave Safe Storage", "Brave"),
    "edge": ("Microsoft Edge", "Microsoft Edge Safe Storage", "Microsoft Edge"),
    "arc": ("Arc/User Data", "Arc Safe Storage", "Arc"),
]

private var supportDir: String { NSHomeDirectory() + "/Library/Application Support/" }

private func chromiumRoot(_ browser: String) -> String? {
    if let r = ProcessInfo.processInfo.environment["YTD_CHROMEROOT"], browser == "chrome" { return r }   // test hook
    return chromiumBrowsers[browser].map { supportDir + $0.dir }
}

func browserProfiles(_ browser: String) -> [BrowserProfile] {
    let fm = FileManager.default
    if let root = chromiumRoot(browser) {
        var list: [BrowserProfile] = []
        if let data = fm.contents(atPath: root + "/Local State"),
           let js = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cache = (js["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] {
            list = cache.compactMap { dir, v in
                guard fm.fileExists(atPath: "\(root)/\(dir)/Cookies") else { return nil }
                let account = (v["user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return BrowserProfile(id: dir, name: [v["name"] as? String ?? dir, account].compactMap { $0 }.joined(separator: " · "))
            }
        } else if fm.fileExists(atPath: root + "/Default/Cookies") {
            list = [BrowserProfile(id: "Default", name: "Default")]
        }
        return list.sorted { ($0.id == "Default" ? 0 : 1, $0.name) < ($1.id == "Default" ? 0 : 1, $1.name) }
    }
    if browser == "firefox" {
        let root = supportDir + "Firefox/"
        guard let ini = try? String(contentsOfFile: root + "profiles.ini", encoding: .utf8) else { return [] }
        var list: [BrowserProfile] = []
        var inUse: String?
        var name: String?, path: String?, relative = true
        func flush() {
            if let p = path {
                let full = relative ? root + p : p
                if fm.fileExists(atPath: full + "/cookies.sqlite") { list.append(BrowserProfile(id: full, name: name ?? p)) }
            }
            name = nil; path = nil; relative = true
        }
        for raw in ini.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { flush(); continue }
            let kv = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "Name": name = kv[1]
            case "Path": path = kv[1]
            case "IsRelative": relative = kv[1] == "1"
            case "Default" where kv[1].contains("/"): inUse = root + kv[1]      // [Install…] Default= the profile Firefox opens
            default: break
            }
        }
        flush()
        return list.sorted { ($0.id == inUse ? 0 : 1, $0.name) < ($1.id == inUse ? 0 : 1, $1.name) }
    }
    return []
}

struct BrowserCookie {
    var host, name, value, path: String
    var expires: Int64          // unix seconds, 0 = until the browser closes
    var secure, httpOnly: Bool
}

enum CookieReadError: Error {
    case noProfile, noDatabase, keychain(OSStatus), decrypt, database(String)

    var message: String {
        switch self {
        case .noProfile: return L("לא נמצא פרופיל בדפדפן", "No browser profile found")
        case .noDatabase: return L("לא נמצאו עוגיות בפרופיל", "No cookies found in the profile")
        case .keychain(let s) where s == errSecUserCanceled || s == errSecAuthFailed:
            return L("לא אושרה גישה למפתח של הדפדפן ב-Keychain", "Access to the browser's key in Keychain wasn't allowed")
        case .keychain: return L("המפתח של הדפדפן לא נמצא ב-Keychain", "The browser's key wasn't found in Keychain")
        case .decrypt: return L("לא הצלחתי לפענח את העוגיות", "Couldn't decrypt the cookies")
        case .database(let e): return L("לא הצלחתי לקרוא את מסד העוגיות: \(e)", "Couldn't read the cookie database: \(e)")
        }
    }
}

private func isYouTubeHost(_ h: String) -> Bool {
    let host = h.hasPrefix(".") ? String(h.dropFirst()) : h
    return ["youtube.com", "google.com"].contains { host == $0 || host.hasSuffix("." + $0) }
}

/// Copies a browser's database (it's locked while the browser runs) into a private folder.
private func privateCopy(of db: String, extras: [String]) throws -> (file: String, dir: URL) {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("YTD-db-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let name = (db as NSString).lastPathComponent
    for suffix in [""] + extras where fm.fileExists(atPath: db + suffix) {
        try fm.copyItem(atPath: db + suffix, toPath: dir.appendingPathComponent(name + suffix).path)
    }
    return (dir.appendingPathComponent(name).path, dir)
}

/// Runs one query; each row is handed over column by column.
private func sqliteRows(_ path: String, _ sql: String, _ row: (OpaquePointer) -> Void) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        defer { sqlite3_close(db) }
        throw CookieReadError.database(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_close(db) }
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
        throw CookieReadError.database(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(st) }
    while sqlite3_step(st) == SQLITE_ROW { row(st) }
}

private func text(_ st: OpaquePointer, _ i: Int32) -> String {
    sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
}

private func blob(_ st: OpaquePointer, _ i: Int32) -> Data {
    guard let p = sqlite3_column_blob(st, i) else { return Data() }
    return Data(bytes: p, count: Int(sqlite3_column_bytes(st, i)))
}

/// The Chromium cookie key, read from Keychain once per app session (macOS asks the user the first time).
private let keyLock = NSLock()
private var chromiumKeys: [String: Data] = [:]

private func chromiumKey(_ browser: String) throws -> Data {
    keyLock.lock(); defer { keyLock.unlock() }
    if let k = chromiumKeys[browser] { return k }
    var password: Data
    if let test = ProcessInfo.processInfo.environment["YTD_CHROMEPASS"], browser == "chrome" {
        password = Data(test.utf8)
    } else {
        guard let kc = chromiumBrowsers[browser] else { throw CookieReadError.noProfile }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: kc.service,
                                kSecAttrAccount as String: kc.account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let d = out as? Data else { throw CookieReadError.keychain(status) }
        password = d
    }
    var key = Data(count: kCCKeySizeAES128)
    let salt = Data("saltysalt".utf8)
    let rc = key.withUnsafeMutableBytes { k in
        password.withUnsafeBytes { p in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                     s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                     k.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
            }
        }
    }
    guard rc == kCCSuccess else { throw CookieReadError.decrypt }
    chromiumKeys[browser] = key
    return key
}

private func chromiumDecrypt(_ enc: Data, key: Data, dbVersion: Int) -> String? {
    guard enc.count > 3, enc.prefix(3) == Data("v10".utf8) else { return String(data: enc, encoding: .utf8) }
    let body = enc.dropFirst(3)
    let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
    var out = Data(count: body.count + kCCBlockSizeAES128)
    var moved = 0
    let outCount = out.count
    let rc = out.withUnsafeMutableBytes { o in
        body.withUnsafeBytes { b in
            key.withUnsafeBytes { k in
                iv.withUnsafeBytes { v in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, v.baseAddress, b.baseAddress, body.count,
                            o.baseAddress, outCount, &moved)
                }
            }
        }
    }
    guard rc == kCCSuccess else { return nil }
    var plain = out.prefix(moved)
    if dbVersion >= 24 { plain = plain.dropFirst(32) }      // newer Chrome puts a hash of the domain first
    return String(data: plain, encoding: .utf8)
}

/// The YouTube and Google cookies of one browser profile. Nothing else is read or decrypted.
func youTubeCookies(browser: String, profile: String) throws -> [BrowserCookie] {
    let fm = FileManager.default
    if let root = chromiumRoot(browser) {
        let db = "\(root)/\(profile)/Cookies"
        guard fm.fileExists(atPath: db) else { throw CookieReadError.noDatabase }
        let copy = try privateCopy(of: db, extras: ["-journal", "-wal"])
        defer { try? fm.removeItem(at: copy.dir) }
        var version = 0
        try? sqliteRows(copy.file, "SELECT value FROM meta WHERE key = 'version'") { version = Int(text($0, 0)) ?? 0 }
        // only rows for these two sites ever leave the database (the LIKE is a pre-filter, checked exactly below)
        let sql = "SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly FROM cookies "
            + "WHERE host_key LIKE '%youtube.com' OR host_key LIKE '%google.com'"
        var rows: [(String, String, String, Data, String, Int64, Bool, Bool)] = []
        try sqliteRows(copy.file, sql) { st in
            rows.append((text(st, 0), text(st, 1), text(st, 2), blob(st, 3), text(st, 4),
                         sqlite3_column_int64(st, 5), sqlite3_column_int(st, 6) != 0, sqlite3_column_int(st, 7) != 0))
        }
        let wanted = rows.filter { isYouTubeHost($0.0) }
        guard !wanted.isEmpty else { return [] }
        let key = try chromiumKey(browser)
        var failed = 0
        let cookies: [BrowserCookie] = wanted.compactMap { r in
            let value: String
            if !r.2.isEmpty { value = r.2 }
            else if let v = chromiumDecrypt(r.3, key: key, dbVersion: version) { value = v }
            else { failed += 1; return nil }
            // Chrome counts microseconds from 1601
            let expires = r.5 > 0 ? max(0, r.5 / 1_000_000 - 11_644_473_600) : 0
            return BrowserCookie(host: r.0, name: r.1, value: value, path: r.4, expires: expires, secure: r.6, httpOnly: r.7)
        }
        if cookies.isEmpty && failed > 0 { throw CookieReadError.decrypt }
        return cookies
    }
    if browser == "firefox" {
        let db = profile + "/cookies.sqlite"
        guard fm.fileExists(atPath: db) else { throw CookieReadError.noDatabase }
        let copy = try privateCopy(of: db, extras: ["-wal", "-shm"])
        defer { try? fm.removeItem(at: copy.dir) }
        let sql = "SELECT host, name, value, path, expiry, isSecure, isHttpOnly FROM moz_cookies "
            + "WHERE (host LIKE '%youtube.com' OR host LIKE '%google.com') AND originAttributes NOT LIKE '%userContextId=%'"
        var cookies: [BrowserCookie] = []
        try sqliteRows(copy.file, sql) { st in
            var exp = sqlite3_column_int64(st, 4)
            if exp > 100_000_000_000 { exp /= 1000 }        // newer Firefox stores milliseconds
            cookies.append(BrowserCookie(host: text(st, 0), name: text(st, 1), value: text(st, 2), path: text(st, 3),
                                         expires: exp, secure: sqlite3_column_int(st, 5) != 0, httpOnly: sqlite3_column_int(st, 6) != 0))
        }
        return cookies.filter { isYouTubeHost($0.host) }
    }
    throw CookieReadError.noProfile
}

/// Where the one-run cookie files live: a folder only this user can open, emptied after every run.
let cookieTempDir = FileManager.default.temporaryDirectory.appendingPathComponent("YTD-cookies", isDirectory: true)

/// Writes the cookies in the format yt-dlp reads, readable only by this user.
func writeCookieFile(_ cookies: [BrowserCookie]) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: cookieTempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = cookieTempDir.appendingPathComponent(UUID().uuidString + ".txt")
    var s = "# Netscape HTTP Cookie File\n"
    for c in cookies where !c.name.contains(where: { $0 == "\t" || $0.isNewline }) && !c.value.contains(where: { $0 == "\t" || $0.isNewline }) {
        let host = c.host
        s += [(c.httpOnly ? "#HttpOnly_" : "") + host, host.hasPrefix(".") ? "TRUE" : "FALSE", c.path.isEmpty ? "/" : c.path,
              c.secure ? "TRUE" : "FALSE", String(c.expires), c.name, c.value].joined(separator: "\t") + "\n"
    }
    guard fm.createFile(atPath: url.path, contents: Data(s.utf8), attributes: [.posixPermissions: 0o600]) else {
        throw CookieReadError.database("can't write the temporary file")
    }
    return url
}

/// Removes leftovers (for example after a crash).
func clearCookieFiles() {
    try? FileManager.default.removeItem(at: cookieTempDir)
}

// MARK: - Advanced: extra yt-dlp parameters and an ffmpeg step after the download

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
    "-s": 0, "--simulate": 0, "--skip-download": 0, "-U": 0, "--update": 0, "-F": 0, "--list-formats": 0,
    "--list-subs": 0, "--flat-playlist": 0, "--yes-playlist": 0, "--newline": 0, "--progress": 0,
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

private func isYtdlpName(_ s: String) -> Bool {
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
              build: { _ in ["--exec", "touch -t %(upload_date)q1200 %(filepath)q"] }),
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
}

struct FFRecipe: Identifiable {
    let id: String
    let t: (String, String)
    let h: (String, String)
    let tag: String
    /// nil = doesn't apply to this kind of file
    let make: (_ kind: MediaKind, _ audio: AudioFormat) -> (args: [String], ext: String)?
    var title: String { L(t.0, t.1) }
    var help: String { L(h.0, h.1) }
}

private let mainStreams = ["-map", "0:V:0", "-map", "0:a:0?"]      // the real video (not the cover picture) and its sound

let ffRecipes: [FFRecipe] = [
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
             h: ("ברזולוציה 720p ובקצב נמוך. מתאים לוואטסאפ ולמייל.", "720p at a low bitrate. Good for WhatsApp and email."),
             tag: "small",
             make: { k, _ in k == .video ? (mainStreams + ["-vf", "scale=-2:'min(720,ih)'", "-c:v", "h264_videotoolbox", "-b:v", "2500k",
                                                          "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart"], "mp4") : nil }),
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
        let vc = (f["vcodec"] as? String) ?? "none", ac = (f["acodec"] as? String) ?? "none"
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

// MARK: - Models

struct VideoInfo {
    let url: String
    let title: String
    let uploader: String
    let duration: Double?
    let thumbnail: URL?
    /// Resolutions are the short side, the way YouTube names them: 1080 = "1080p", also for vertical videos.
    let maxHeight: Int?
    let heights: [Int]          // distinct resolutions, highest first
    let maxH264: Int            // highest native H.264 resolution
    let codecMax: [VideoCodec: Int]   // codecs this video really has → their highest resolution
    let fps: Int?                     // highest frame rate offered
    let id: String?
    let chapters: [Chapter]
    let isPlaylist: Bool
    let liveStatus: String?
    let hasAudio: Bool?
    let videoFormatCount: Int
    var formatRows: [FormatRow] = []    // the full table, for the advanced format picker
    var clientStep = 0          // which way of asking YouTube produced this list
    var uploadDate: String?     // YYYYMMDD, when the site gives it

    var isLive: Bool { liveStatus == "is_live" }

    /// YouTube sometimes hands out a crippled list (one 360p stream) instead of the real one.
    var looksDegraded: Bool { videoFormatCount > 0 && videoFormatCount <= 2 && (maxHeight ?? 0) <= 360 }

    init(json: [String: Any], url: String) {
        self.url = url
        title = json["title"] as? String ?? L("ללא שם", "Untitled")
        uploader = (json["uploader"] as? String) ?? (json["channel"] as? String) ?? ""
        duration = (json["duration"] as? NSNumber)?.doubleValue
        thumbnail = (json["thumbnail"] as? String).flatMap { URL(string: $0) }
        let formats = json["formats"] as? [[String: Any]] ?? []
        var hs = Set<Int>(), h264 = 0, codecKnown = false, count = 0
        var cm: [VideoCodec: Int] = [:]
        var topFps = 0.0
        for f in formats {
            guard let vc = f["vcodec"] as? String, vc != "none",
                  let h = (f["height"] as? NSNumber)?.intValue, h > 0 else { continue }
            let w = (f["width"] as? NSNumber)?.intValue ?? 0
            let res = w > 0 ? min(w, h) : h
            count += 1
            hs.insert(res)
            topFps = max(topFps, (f["fps"] as? NSNumber)?.doubleValue ?? 0)
            codecKnown = true
            if let fam = VideoCodec.family(of: vc) {
                cm[fam] = max(cm[fam] ?? 0, res)
                if fam == .h264 { h264 = max(h264, res) }
            }
        }
        heights = hs.sorted(by: >)
        maxHeight = heights.first ?? (json["height"] as? NSNumber)?.intValue
        // Sites without codec info: assume what they serve is already compatible
        maxH264 = codecKnown ? h264 : (maxHeight ?? 100_000)
        codecMax = cm
        fps = topFps > 0 ? Int(topFps.rounded()) : nil
        id = json["id"] as? String
        chapters = (json["chapters"] as? [[String: Any]] ?? []).compactMap { c in
            guard let st = (c["start_time"] as? NSNumber)?.doubleValue,
                  let en = (c["end_time"] as? NSNumber)?.doubleValue, en > st else { return nil }
            return Chapter(title: (c["title"] as? String) ?? "", start: st, end: en)
        }
        isPlaylist = (json["_type"] as? String) == "playlist"
        liveStatus = json["live_status"] as? String
        hasAudio = formats.isEmpty ? nil : formats.contains { (($0["acodec"] as? String) ?? "none") != "none" }
        videoFormatCount = count
        formatRows = formats.compactMap(FormatRow.init)
        uploadDate = json["upload_date"] as? String
    }

    /// A video listed inside a playlist: we know its name and link, not yet its formats.
    init?(playlistEntry e: [String: Any]) {
        guard let u = (e["url"] as? String) ?? (e["webpage_url"] as? String), looksLikeURL(u),
              let t = e["title"] as? String, !t.hasPrefix("[Private video]"), !t.hasPrefix("[Deleted video]"),
              (e["ie_key"] as? String) != "YoutubeTab"      // a list inside a list (channel tabs), not a video
        else { return nil }
        url = u
        title = t
        uploader = (e["uploader"] as? String) ?? (e["channel"] as? String) ?? ""
        duration = (e["duration"] as? NSNumber)?.doubleValue
        let thumbs = e["thumbnails"] as? [[String: Any]] ?? []
        thumbnail = ((thumbs.last?["url"] as? String) ?? (e["thumbnail"] as? String)).flatMap { URL(string: $0) }
        maxHeight = nil
        heights = []
        maxH264 = 100_000
        codecMax = [:]
        fps = nil
        id = e["id"] as? String
        chapters = []
        isPlaylist = false
        liveStatus = e["live_status"] as? String
        hasAudio = nil
        videoFormatCount = 0
    }

    /// A download restored from the saved list.
    init(history h: HistoryItem) {
        url = h.url
        title = h.title
        uploader = h.uploader
        duration = h.pending?.duration
        thumbnail = h.thumbnail.flatMap { URL(string: $0) }
        maxHeight = nil
        heights = []
        maxH264 = 100_000
        codecMax = [:]
        fps = nil
        id = h.videoID
        chapters = []
        isPlaylist = false
        liveStatus = nil
        hasAudio = nil
        videoFormatCount = 0
    }

    /// True when formats weren't loaded yet (playlist entries, restored downloads).
    var formatsUnknown: Bool { heights.isEmpty && codecMax.isEmpty }

    /// The resolution a download with these choices should come out at.
    func expectedRes(cap: Int, h264Native: Bool, converting: Bool) -> Int? {
        guard !heights.isEmpty else { return nil }
        let pool = h264Native ? heights.filter { $0 <= maxH264 } : heights
        guard !pool.isEmpty else { return nil }
        var limit = cap == 0 ? Int.max : cap
        if converting { limit = min(limit, 2160) }
        return pool.filter { $0 <= limit }.max() ?? pool.min()
    }
}

struct Chapter: Identifiable {
    let id = UUID()
    let title: String
    let start: Double
    let end: Double
}

/// What is needed to pick an unfinished download up again after the app was closed.
struct PendingSpec: Codable {
    var opts: DownloadOptions
    var hasRange: Bool
    var rangeStart: Double
    var rangeEnd: Double?
    var rangeName: String?
    var folder: String?
    var index: Int?
    var duration: Double?
}

/// One download, as saved to disk between launches.
struct HistoryItem: Codable {
    var videoID: String?
    var url: String
    var title: String
    var uploader: String
    var thumbnail: String?
    var subtitle: String
    var detail: String
    var output: String?
    var date: Date
    var audio: Bool
    var pending: PendingSpec?       // nil = finished
}

struct PlaylistInfo {
    let title: String
    let entries: [VideoInfo]

    init?(json: [String: Any]) {
        guard (json["_type"] as? String) == "playlist" else { return nil }
        title = json["title"] as? String ?? L("פלייליסט", "Playlist")
        entries = (json["entries"] as? [[String: Any]] ?? []).compactMap { VideoInfo(playlistEntry: $0) }
        if entries.isEmpty { return nil }
    }

    /// Folder-safe name
    var folderName: String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let clean = title.components(separatedBy: bad).joined(separator: " ").trimmed
        return String((clean.isEmpty ? "Playlist" : clean).prefix(80))
    }
}

struct TimeRange: Identifiable {
    let id = UUID()
    var start = ""
    var end = ""

    /// (start, end?) in seconds, or nil if invalid. Empty start = 0, empty end = till the end.
    var parsed: (Double, Double?)? {
        let s: Double
        if start.trimmed.isEmpty { s = 0 } else { guard let v = parseTypedTime(start) else { return nil }; s = v }
        let e = end.trimmed
        if e.isEmpty || e.lowercased() == "inf" { return (s, nil) }
        guard let ev = parseTypedTime(e), ev > s else { return nil }
        return (s, ev)
    }
}

@MainActor
final class Job: ObservableObject, Identifiable {
    enum State { case queued, running, processing, done, failed, cancelled }

    let id = UUID()
    var info: VideoInfo
    var opts: DownloadOptions
    let range: (Double, Double?)?
    var folder: String?          // playlist sub-folder
    var rangeName: String?       // chapter title, when the clip is a whole chapter
    var savedSubtitle: String?   // for downloads restored from history
    var date = Date()
    var index: Int?              // position in the playlist
    var restored = false         // came back unfinished from the previous launch
    var startStep = 0            // the YouTube route that worked for the preview
    var outDir: String?          // a folder of its own instead of the app's (DaVinci panel downloads)
    var bridgeID: String?        // set when the DaVinci panel asked for this download

    @Published var state: State = .queued
    @Published var progress: Double?
    @Published var detail = L("ממתין בתור", "Waiting in queue")
    @Published var output: String?
    @Published var needsCookies = false
    @Published var needsFolder = false
    @Published var warning = false          // finished, but not quite as asked
    @Published var alreadyExisted = false
    @Published var hovering = false
    @Published var fileMissing = false

    // engine state
    var process: Process?
    var cancelRequested = false
    var cancelledByUser = false
    var sawProgress = false
    var fix = Remedies()
    var basePath: String?
    var lastPP: String?
    var stalled = false
    var lastActivity = Date()
    var selectedRes: Int?
    var qualityAbort: QualityGap?
    var existingFile: String?    // a file with the target name was already there when the download began
    var qualityUncertain = false
    var nameSuffix = ""
    var dupCount = 0
    @Published var errorLine = ""   // yt-dlp's own last error, shown small under a failure
    var ffDone = false          // the ffmpeg step already ran for this file
    var log: [String] = []

    func note(_ s: String) {
        log.append(s)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    init(info: VideoInfo, opts: DownloadOptions, range: (Double, Double?)?) {
        self.info = info
        self.opts = opts
        self.range = range
        self.startStep = info.clientStep
        self.fix.extractStep = info.clientStep
    }

    /// A download restored from the saved list: finished, or unfinished and ready to continue.
    init(history h: HistoryItem) {
        info = VideoInfo(history: h)
        date = h.date
        if let p = h.pending {
            opts = p.opts
            range = p.hasRange ? (p.rangeStart, p.rangeEnd) : nil
            rangeName = p.rangeName
            folder = p.folder
            index = p.index
            restored = true
            state = .cancelled
            detail = L("לא הושלם בפעם הקודמת", "Not finished last time")
        } else {
            opts = DownloadOptions(kind: h.audio ? .audio : .video, maxHeight: 0, codec: .h264, audioFormat: .mp3,
                                   subs: false, thumb: false, infoFile: false, maxH264: 100_000, videoMax: nil)
            range = nil
            savedSubtitle = h.subtitle
            state = .done
            progress = 1
            detail = h.detail
            output = h.output
        }
    }

    var historyItem: HistoryItem {
        var pending: PendingSpec?
        if state != .done {
            pending = PendingSpec(opts: opts, hasRange: range != nil, rangeStart: range?.0 ?? 0, rangeEnd: range?.1,
                                  rangeName: rangeName, folder: folder, index: index, duration: info.duration)
        }
        return HistoryItem(videoID: info.id, url: info.url, title: info.title, uploader: info.uploader,
                           thumbnail: info.thumbnail?.absoluteString, subtitle: subtitle, detail: detail,
                           output: output, date: date, audio: opts.kind == .audio, pending: pending)
    }

    /// Unfinished work worth offering again after a relaunch (not what the user cancelled on purpose).
    var worthKeeping: Bool {
        switch state {
        case .done, .queued, .running, .processing, .failed: return true
        case .cancelled: return restored || !cancelledByUser
        }
    }

    var isActive: Bool { state == .running || state == .processing }

    /// The resolution this download should come out at, when the video's real formats are known.
    var expectedRes: Int? {
        guard opts.kind == .video, !info.formatsUnknown else { return nil }
        return info.expectedRes(cap: opts.maxHeight, h264Native: opts.codec == .h264 && !opts.needsConversion,
                                converting: opts.needsConversion)
    }

    var rangeText: String? {
        guard let r = range else { return nil }
        // LTR isolate so "0:20 – 0:25" isn't reversed inside the Hebrew UI
        if let e = r.1 { return "\u{2066}\(formatTime(r.0)) – \(formatTime(e))\u{2069}" }
        return L("מ-\u{2066}\(formatTime(r.0))\u{2069} עד הסוף", "from \(formatTime(r.0)) to the end")
    }

    /// Safe text for the file name, e.g. "1.20-1.35" or the chapter's name
    var rangeFileLabel: String? {
        guard let r = range else { return nil }
        if let name = rangeName, !name.trimmed.isEmpty {
            let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>[]").union(.controlCharacters).union(.newlines)
            var clean = name.components(separatedBy: bad).joined(separator: " ").trimmed
            // keep it short in bytes: Hebrew letters take two, and the whole file name is capped at 255
            while clean.utf8.count > 50 { clean.removeLast() }
            if !clean.trimmed.isEmpty { return clean.trimmed }
        }
        let a = formatTime(r.0).replacingOccurrences(of: ":", with: ".")
        let b = r.1.map { formatTime($0).replacingOccurrences(of: ":", with: ".") } ?? "end"
        return "\(a)-\(b)"
    }

    var subtitle: String {
        savedSubtitle ?? [opts.summary, rangeName, rangeText].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - App model

// MARK: - Dock icon while downloading

/// The app icon (same geometry as Sources/makeicon.swift — keep the two in step), drawn live for the Dock.
/// `fill`: 0…1 how much of the arrow is filled (top → bottom, the way a download flows); nil = no progress
/// known, then a soft band of light runs down the arrow (`phase` 0…1).
func dockIcon(fill: Double?, phase: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: 512, height: 512), flipped: false) { _ in
        let t = NSAffineTransform(); t.scale(by: 0.5); t.concat()      // drawn in the 1024 space of makeicon
        func rounded(_ r: NSRect, _ rad: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad) }
        func triangle(_ p: [CGPoint], radius: CGFloat) -> NSBezierPath {
            func toward(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat) -> CGPoint {
                let dx = b.x - a.x, dy = b.y - a.y, l = sqrt(dx * dx + dy * dy)
                return CGPoint(x: a.x + dx / l * d, y: a.y + dy / l * d)
            }
            let path = NSBezierPath()
            for i in 0..<3 {
                let a = p[(i + 2) % 3], b = p[i], c = p[(i + 1) % 3]
                let p1 = toward(b, a, radius), p2 = toward(b, c, radius)
                if i == 0 { path.move(to: p1) } else { path.line(to: p1) }
                path.curve(to: p2, controlPoint1: b, controlPoint2: b)
            }
            path.close()
            return path
        }
        let body = NSRect(x: 100, y: 100, width: 824, height: 824)
        let red1 = NSColor(red: 1.0, green: 0.20, blue: 0.20, alpha: 1)
        let red2 = NSColor(red: 0.80, green: 0.0, blue: 0.05, alpha: 1)
        NSColor(white: 0.98, alpha: 1).setFill(); rounded(body, 185).fill()
        let edge = rounded(body.insetBy(dx: 1, dy: 1), 184); edge.lineWidth = 2
        NSColor(white: 0, alpha: 0.08).setStroke(); edge.stroke()
        let screen = NSRect(x: 190, y: 330, width: 644, height: 450)
        NSGradient(colors: [red1, red2])!.draw(in: rounded(screen, 130), angle: -90)

        let top = screen.midY + 137.5, bottom = screen.midY - 137.5
        // head and stem overlap, so each layer is drawn as a whole (no brighter seam where they meet)
        let parts = [triangle([CGPoint(x: 400, y: bottom + 150), CGPoint(x: 624, y: bottom + 150), CGPoint(x: 512, y: bottom)], radius: 26),
                     rounded(NSRect(x: 486, y: bottom + 135, width: 52, height: top - (bottom + 135)), 20)]
        let cg = NSGraphicsContext.current!.cgContext
        func layer(alpha: CGFloat, _ draw: () -> Void) {
            cg.saveGState(); cg.setAlpha(alpha); cg.beginTransparencyLayer(auxiliaryInfo: nil)
            draw()
            cg.endTransparencyLayer(); cg.restoreGState()
        }
        // the arrow's empty part: a faint white, so its shape stays readable
        layer(alpha: 0.32) { NSColor.white.setFill(); parts.forEach { $0.fill() } }
        // the filled part, cut to the arrow's shape
        layer(alpha: 1) {
            NSColor.white.setFill()
            if let f = fill {
                let h = (top - bottom) * CGFloat(min(max(f, 0), 1))
                NSRect(x: 380, y: top - h, width: 264, height: h + 2).fill()
            } else {
                // a band of light sliding down through the arrow, fading in and out at the ends
                let band: CGFloat = 120, y = top + band - (top - bottom + 2 * band) * phase
                NSGradient(colors: [NSColor(white: 1, alpha: 0), .white, NSColor(white: 1, alpha: 0)])!
                    .draw(in: NSRect(x: 380, y: y - band, width: 264, height: band), angle: 90)
            }
            // keep only what's inside the arrow
            cg.setBlendMode(.destinationIn)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            NSColor.white.setFill(); parts.forEach { $0.fill() }
            cg.endTransparencyLayer()
        }
        red2.setFill(); rounded(NSRect(x: 330, y: 245, width: 364, height: 44), 22).fill()
        return true
    }
}

@MainActor
final class AppModel: ObservableObject {
    static var shared: AppModel?

    // input
    @Published var url = "" {
        didSet {
            guard url.trimmed != oldValue.trimmed else { return }
            // a pasted yt-dlp command: its parameters go to Advanced, its link stays here
            if let first = shellSplit(url).first, ["yt-dlp", "yt-dlp_macos", "youtube-dl"].contains((first as NSString).lastPathComponent) {
                let c = splitCommand(url)
                advText = c.params
                url = c.link ?? ""
                return
            }
            scheduleFetch()
        }
    }
    @Published var info: VideoInfo?
    @Published var fetching = false
    @Published var fetchError: String?
    @Published var kind: MediaKind { didSet { save("kind", kind.rawValue) } }
    @Published var maxHeight: Int { didSet { save("maxHeight", maxHeight) } }
    @Published var codec: VideoCodec { didSet { save("codec", codec.rawValue) } }
    @Published var audioFormat: AudioFormat { didSet { save("audioFormat", audioFormat.rawValue) } }
    @Published var wantSubs: Bool { didSet { save("wantSubs", wantSubs) } }
    @Published var wantThumb: Bool { didSet { save("wantThumb", wantThumb) } }
    @Published var wantInfo: Bool { didSet { save("wantInfo", wantInfo) } }
    @Published var pendingDownload = false
    @Published var fetchCanRetry = false        // the preview failed for a reason worth trying again
    @Published var fetchNeedsLogin = false      // the preview needs a signed-in browser
    @Published var embedMeta: Bool { didSet { save("embedMeta", embedMeta) } }
    @Published var updateState: UpdateState = .idle

    enum UpdateState: Equatable {
        case idle, checking, upToDate, available(String), updating, updated, notYet(String), failed, githubFailed
    }
    /// When a download last failed. The offer to take yt-dlp from GitHub shows only within an hour of one.
    @Published var lastFailure: Date? { didSet { if let t = lastFailure { save("lastFailure", t.timeIntervalSince1970) } } }
    var failedRecently: Bool { lastFailure.map { Date().timeIntervalSince($0) < 3600 } ?? false }
    private var lastFailureCheck: Date?
    @Published var githubBannerHidden = false
    @Published var githubInstalling = false
    @Published var githubJustInstalled = false
    /// What's new: the line at the top of the main window, after an update (`updated`) or before one (`preview`).
    enum WhatsNewMode: Equatable { case updated(String), preview(String) }
    @Published var whatsNewMode: WhatsNewMode?
    @Published var whatsNewEntries: [WhatsNewVersion] = []
    @Published var whatsNewOpen = false
    /// Notes of the versions an available update would bring (fetched from the new release).
    @Published var previewNotes: [WhatsNewVersion] = []
    /// Every version up to the available one (the new release's whole list), for "Earlier versions" in the preview.
    @Published var previewAll: [WhatsNewVersion] = []
    /// The banner lists every version, not only the new ones.
    @Published var whatsNewShowAll = false
    @Published var settingsWhatsNew = false
    /// The main-window offer: only after a download failed in the last hour and Homebrew doesn't have the new yt-dlp yet.
    var showGitHubOffer: Bool {
        guard !githubBannerHidden, !Tools.isStandalone else { return false }   // standalone takes GitHub's anyway
        if githubInstalling || githubJustInstalled { return true }
        guard failedRecently else { return false }
        switch updateState { case .notYet, .githubFailed: return true; default: return false }
    }
    /// Updates of YTD itself (yt-dlp has its own `updateState`).
    @Published var appUpdate: AppUpdate = .idle
    enum AppUpdate: Equatable {
        case idle, checking, upToDate, available(String), installing, failed, installFailed(String)
    }
    // advanced
    @Published var showAdvanced = false
    @Published var showFormats = false
    @Published var advTab = 0
    @Published var advValues: [String: String] = [:] { didSet { save("advValues", advValues) } }
    @Published var advText = "" {
        didSet {
            save("advText", advText)
            // a whole "yt-dlp … <link>" command: the link goes to the link field
            let c = splitCommand(advText)
            if let link = c.link { url = link; advText = c.params }
        }
    }
    @Published var ffRecipe = "" { didSet { save("ffRecipe", ffRecipe) } }
    @Published var ffCustom = "" { didSet { save("ffCustom", ffCustom) } }
    @Published var ffExt = "" { didSet { save("ffExt", ffExt) } }
    @Published var ffKeep = true { didSet { save("ffKeep", ffKeep) } }
    @Published var ytdlpHistory: [SavedCommand] = [] { didSet { saveCommands("ytdlpHistory", ytdlpHistory) } }
    @Published var ffHistory: [SavedCommand] = [] { didSet { saveCommands("ffHistory", ffHistory) } }
    @Published var playlist: PlaylistInfo?
    @Published var wholePlaylist = false
    private var playlistTask: Task<Void, Never>?
    @Published var useRanges = false
    @Published var ranges = [TimeRange()]

    // queue
    @Published var jobs: [Job] = []

    // tools
    @Published var missing: [String] = []
    @Published var installing = false
    @Published var installLine = ""
    @Published var updating = false
    @Published var version = ""
    @Published var updateNote = ""

    // settings
    @Published var outputDir: String { didSet { save("outputDir", outputDir) } }
    @Published var cookiesBrowser: String { didSet { save("cookiesBrowser", cookiesBrowser) } }
    /// Which profile to sign in with, per browser.
    @Published var cookiesProfiles: [String: String] = [:] { didSet { save("cookiesProfiles", cookiesProfiles) } }
    /// Why the last attempt to read the browser account failed (nil = it worked or wasn't tried).
    @Published var cookieProblem: String?
    @Published var autoUpdate: Bool { didSet { save("autoUpdate", autoUpdate) } }
    /// "system", "he" or "en"
    @Published var language: String {
        didSet { UserDefaults.standard.set(language, forKey: "language"); Lang.hebrew = Lang.resolve(language) }
    }
    var isRTL: Bool { Lang.resolve(language) }
    /// Sound at the end of a download (one of the system sounds in /System/Library/Sounds).
    @Published var soundOn: Bool { didSet { save("soundOn", soundOn) } }
    @Published var soundName: String {
        didSet { save("soundName", soundName); NSSound(named: soundName)?.play() }   // let the choice be heard
    }
    static let systemSounds: [String] = {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? []
        let names = files.filter { $0.hasSuffix(".aiff") }.map { ($0 as NSString).deletingPathExtension }.sorted()
        return names.isEmpty ? ["Purr"] : names
    }()
    /// "system", "light" or "dark"
    @Published var appearance: String { didSet { save("appearance", appearance); applyAppearance() } }
    func applyAppearance() {
        switch appearance {
        case "light": NSApp?.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp?.appearance = NSAppearance(named: .darkAqua)
        default: NSApp?.appearance = nil
        }
    }

    private var fetchTask: Task<Void, Never>?
    fileprivate var fetchProcess: Process?
    private var awakeToken: NSObjectProtocol?
    private var lastForcedUpdate = Date.distantPast
    private var updateTask: Task<Void, Never>?
    private var lastPasteboardChange = -1
    private var forcedUpdateThisSession = false
    var bridgeTimer: Timer?
    @Published var pluginInstalled = ResolvePlugin.installed
    @Published var pluginNote: String?
    var bridgeLast: [String: String] = [:]
    var bridgeCancelled: Set<String> = []     // panel requests cancelled before their job existed (still reading details)

    init() {
        let d = UserDefaults.standard
        outputDir = d.string(forKey: "outputDir") ?? AppModel.defaultFolder
        cookiesBrowser = d.string(forKey: "cookiesBrowser") ?? ""
        cookiesProfiles = d.dictionary(forKey: "cookiesProfiles") as? [String: String] ?? [:]
        autoUpdate = d.object(forKey: "autoUpdate") as? Bool ?? true
        let lang = ProcessInfo.processInfo.environment["YTD_LANG"] ?? d.string(forKey: "language") ?? "system"
        language = lang
        Lang.hebrew = Lang.resolve(lang)
        soundOn = d.object(forKey: "soundOn") as? Bool ?? true
        soundName = d.string(forKey: "soundName") ?? "Purr"
        appearance = ProcessInfo.processInfo.environment["YTD_APPEARANCE"] ?? d.string(forKey: "appearance") ?? "system"
        kind = MediaKind(rawValue: d.string(forKey: "kind") ?? "") ?? .video
        maxHeight = d.object(forKey: "maxHeight") as? Int ?? 1080
        codec = VideoCodec(rawValue: d.string(forKey: "codec") ?? "") ?? .h264
        audioFormat = AudioFormat(rawValue: d.string(forKey: "audioFormat") ?? "") ?? .mp3
        wantSubs = d.bool(forKey: "wantSubs")
        wantThumb = d.bool(forKey: "wantThumb")
        wantInfo = d.bool(forKey: "wantInfo")
        embedMeta = d.object(forKey: "embedMeta") as? Bool ?? true
        advValues = d.dictionary(forKey: "advValues") as? [String: String] ?? [:]
        advText = d.string(forKey: "advText") ?? ""
        ffRecipe = d.string(forKey: "ffRecipe") ?? ""
        ffCustom = d.string(forKey: "ffCustom") ?? ""
        ffExt = d.string(forKey: "ffExt") ?? ""
        ffKeep = d.object(forKey: "ffKeep") as? Bool ?? true
        ytdlpHistory = d.data(forKey: "ytdlpHistory").flatMap { try? JSONDecoder().decode([SavedCommand].self, from: $0) } ?? []
        ffHistory = d.data(forKey: "ffHistory").flatMap { try? JSONDecoder().decode([SavedCommand].self, from: $0) } ?? []
        if let t = d.object(forKey: "lastFailure") as? Double { lastFailure = Date(timeIntervalSince1970: t) }
        if let f = ProcessInfo.processInfo.environment["YTD_FAILEDAGO"], let secs = Double(f) { lastFailure = Date().addingTimeInterval(-secs) }   // test hook
        AppModel.shared = self
        DispatchQueue.main.async { [weak self] in self?.applyAppearance() }
    }

    private func save(_ key: String, _ value: Any) {
        // Test runs (YTD_SNAPSHOT) must never overwrite the user's saved choices
        guard ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] == nil else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    var currentOptions: DownloadOptions {
        var o = DownloadOptions(kind: kind, maxHeight: maxHeight, codec: codec, audioFormat: audioFormat,
                                subs: wantSubs, thumb: wantThumb, infoFile: wantInfo,
                                maxH264: info?.maxH264 ?? 1080, videoMax: info?.maxHeight)
        o.embed = embedMeta
        let x = ytdlpExtra.args
        o.extra = x.isEmpty ? nil : x
        o.ffmpeg = ffStep
        return o
    }

    // MARK: advanced

    var ytdlpExtra: ExtraArgs {
        var a: [String] = []
        for o in ytdlpCatalog { if let v = advValues[o.id]?.trimmed, !v.isEmpty { a += o.build(v) } }
        var r = parseYtdlpArgs(advText)
        r.args = a + r.args
        return r
    }

    var ffStep: FFStep? {
        if ffRecipe == "custom" {
            let p = parseFFmpegArgs(ffCustom)
            guard !p.args.isEmpty else { return nil }
            let e = ffExt.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return FFStep(args: p.args, ext: e.isEmpty ? (p.ext ?? "") : e.lowercased(), tag: "ffmpeg", keepOriginal: ffKeep)
        }
        guard let r = ffRecipes.first(where: { $0.id == ffRecipe }), let made = r.make(kind, audioFormat) else { return nil }
        return FFStep(args: made.args, ext: made.ext, tag: r.tag, keepOriginal: ffKeep)
    }

    /// How many advanced things are switched on (shown on the button).
    var advancedCount: Int {
        advValues.values.filter { !$0.trimmed.isEmpty }.count
            + (parseYtdlpArgs(advText).args.isEmpty ? 0 : 1)
            + (ffStep == nil ? 0 : 1)
    }

    func resetAdvanced() {
        advValues = [:]
        advText = ""
        ffRecipe = ""
        ffCustom = ""
        ffExt = ""
    }

    // remembered commands

    private func saveCommands(_ key: String, _ list: [SavedCommand]) {
        if let data = try? JSONEncoder().encode(list) { save(key, data) }
    }

    /// Pinned first, then the most recently used.
    func sortedCommands(_ list: [SavedCommand]) -> [SavedCommand] {
        list.sorted { ($0.pinned ? 1 : 0, $0.used) > ($1.pinned ? 1 : 0, $1.used) }
    }

    private func remember(_ text: String, ext: String = "", in list: inout [SavedCommand]) {
        guard !text.isEmpty else { return }
        if let i = list.firstIndex(where: { $0.text == text && $0.ext == ext }) {
            list[i].used = Date()
        } else {
            list.append(SavedCommand(text: text, ext: ext))
        }
        // keep every pinned one and the 15 most recent others
        let loose = list.filter { !$0.pinned }.sorted { $0.used > $1.used }
        if loose.count > 15 { let drop = Set(loose.dropFirst(15).map(\.id)); list.removeAll { drop.contains($0.id) } }
    }

    /// Called when a download starts with commands typed in the advanced fields.
    func rememberCommands() {
        let y = parseYtdlpArgs(advText).args
        if !y.isEmpty { remember(shellJoin(y), in: &ytdlpHistory) }
        if ffRecipe == "custom", let step = ffStep { remember(shellJoin(step.args), ext: step.ext, in: &ffHistory) }
    }

    func useCommand(_ c: SavedCommand, ffmpeg: Bool) {
        if ffmpeg { ffCustom = c.text; ffExt = c.ext; ffRecipe = "custom" } else { advText = c.text }
    }

    func togglePin(_ c: SavedCommand, ffmpeg: Bool) {
        if ffmpeg { if let i = ffHistory.firstIndex(of: c) { ffHistory[i].pinned.toggle() } }
        else if let i = ytdlpHistory.firstIndex(of: c) { ytdlpHistory[i].pinned.toggle() }
    }

    func forget(_ c: SavedCommand, ffmpeg: Bool) {
        if ffmpeg { ffHistory.removeAll { $0.id == c.id } } else { ytdlpHistory.removeAll { $0.id == c.id } }
    }

    func advString(_ id: String) -> Binding<String> {
        Binding(get: { self.advValues[id] ?? "" }, set: { self.advValues[id] = $0.isEmpty ? nil : $0 })
    }

    func advBool(_ id: String) -> Binding<Bool> {
        Binding(get: { self.advValues[id] == "1" }, set: { self.advValues[id] = $0 ? "1" : nil })
    }

    /// Codecs to offer: the ones this video really has (all three before it loads).
    var codecChoices: [VideoCodec] {
        guard let cm = info?.codecMax, !cm.isEmpty else { return VideoCodec.allCases }
        var list = VideoCodec.allCases.filter { cm[$0] != nil }
        if !list.contains(codec) { list.append(codec) }
        return list
    }

    /// The codec the site serves at its best quality: what a plain "best" download gets, with no conversion.
    /// Same order yt-dlp prefers at equal resolution (AV1, then VP9, then H.264).
    var originalCodec: VideoCodec? {
        guard let cm = info?.codecMax, let top = cm.values.max() else { return nil }
        return [VideoCodec.av1, .vp9, .h264].first { cm[$0] == top }
    }

    func codecLabel(_ c: VideoCodec) -> String {
        guard let cm = info?.codecMax, !cm.isEmpty else { return c.title }
        guard let top = cm[c] else { return L("\(c.title) · לא זמין בסרטון הזה", "\(c.title) · not available for this video") }
        return "\(c.title) ≤ \(qualityLabel(top))"   // Latin-only, so it can't get reordered in the Hebrew UI
    }

    /// Resolutions to offer: what this video actually has (or a standard list before it loads).
    var resolutionChoices: [Int] {
        var hs = (info?.heights ?? []).filter { $0 >= 240 }
        if hs.isEmpty { hs = [2160, 1440, 1080, 720, 480, 360] }
        if maxHeight != 0 && !hs.contains(maxHeight) { hs.append(maxHeight) }
        return hs.sorted(by: >)
    }

    /// The profile used for signing in: the one picked, or the browser's main one.
    var cookiesProfile: String {
        let list = browserProfiles(cookiesBrowser)
        if let p = cookiesProfiles[cookiesBrowser], list.contains(where: { $0.id == p }) { return p }
        return list.first?.id ?? ""
    }

    var cookiesProfileBinding: Binding<String> {
        Binding(get: { self.cookiesProfile }, set: { self.cookiesProfiles[self.cookiesBrowser] = $0 })
    }

    /// Arguments that sign yt-dlp in for one run, plus the temporary file to delete after it.
    func cookieArgs() async -> (args: [String], file: URL?, error: String?) {
        let browser = cookiesBrowser
        guard !browser.isEmpty else { return ([], nil, nil) }
        // Safari keeps its cookies in a protected file only yt-dlp knows how to read (needs Full Disk Access)
        if browser == "safari" { return (["--cookies-from-browser", "safari"], nil, nil) }
        let profile = cookiesProfile
        let result: Result<URL, Error> = await Task.detached {
            Result { try writeCookieFile(try youTubeCookies(browser: browser, profile: profile)) }
        }.value
        switch result {
        case .success(let url):
            cookieProblem = nil
            return (["--cookies", url.path], url, nil)
        case .failure(let e):
            let msg = (e as? CookieReadError)?.message ?? e.localizedDescription
            cookieProblem = msg
            return ([], nil, msg)
        }
    }
    var hasActive: Bool { jobs.contains { $0.isActive || $0.state == .queued } }

    /// The user chose (or the link only allows) downloading the whole playlist.
    var downloadsPlaylist: Bool { playlist != nil && (wholePlaylist || info == nil) && !fetching }

    var rangesValid: Bool { !useRanges || info?.isLive == true || ranges.allSatisfy { rangeProblem($0) == nil } }

    /// Enter works as soon as there's a link: if info is still loading, the download starts when it arrives.
    var canDownload: Bool {
        missing.isEmpty && rangesValid && fetchError == nil
            && (info != nil || fetching || downloadsPlaylist || (link == nil && !url.trimmed.isEmpty))
    }

    // MARK: launch

    func onLaunch() {
        #if STANDALONE
        AppUpdater.start()
        #endif
        if Tools.isStandalone { releaseFromQuarantine() }
        clearCookieFiles()
        loadHistory()
        checkTools()
        if let arg = CommandLine.arguments.dropFirst().first(where: looksLikeURL) { url = arg }
        checkClipboard()
        Task {
            await dropGitHubYtdlpIfCaughtUp()
            version = await currentVersion()
        }
        startBridge()
        refreshResolvePlugin()
        offerWhatsNewAfterUpdate()
        if let tag = ProcessInfo.processInfo.environment["YTD_NOTYET"] {    // test hook: pretend Homebrew lags behind `tag`
            updateState = .notYet(tag)
            if ProcessInfo.processInfo.environment["YTD_GHINSTALL"] != nil {   // …and press "Update from GitHub"
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { AppModel.shared?.installYtdlpFromGitHub() }
            }
        } else if autoUpdate {
            Task { await checkForUpdateOnLaunch() }
            Task { await checkAppUpdate() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared?.checkClipboard() }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        // Debug: YTD_SNAPSHOT=/path/prefix saves PNGs of the window every few seconds.
        if let prefix = ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] {
            let env = ProcessInfo.processInfo.environment
            if let v = env["YTD_KIND"].flatMap(MediaKind.init(rawValue:)) { kind = v }
            if let v = env["YTD_CODEC"].flatMap(VideoCodec.init(rawValue:)) { codec = v }
            if let v = env["YTD_RES"].flatMap({ Int($0) }) { maxHeight = v }
            if let v = env["YTD_COOKIES"] { cookiesBrowser = v }
            if let v = env["YTD_COOKIEPROFILE"] { cookiesProfiles[cookiesBrowser] = v }
            if let b = env["YTD_COOKIETEST"] {        // reads the account and reports counts only, never values
                Task {
                    var out = "COOKIETEST \(b)\n"
                    for p in browserProfiles(b) { out += "  PROFILE \(p.id) | \(p.name)\n" }
                    let profile = env["YTD_COOKIEPROFILE"] ?? browserProfiles(b).first?.id ?? ""
                    do {
                        let cs = try youTubeCookies(browser: b, profile: profile)
                        let url = try writeCookieFile(cs)
                        let perm = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber
                        out += "  OK \(cs.count) cookies, hosts=\(Set(cs.map(\.host)).sorted()), file perms=\(String(perm?.intValue ?? 0, radix: 8))\n"
                        if env["YTD_COOKIEVALUES"] != nil { out += cs.map { "  C \($0.host) \($0.name)=\($0.value) exp=\($0.expires)" }.joined(separator: "\n") + "\n" }
                        if let keep = env["YTD_COOKIEKEEP"] { try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: keep)) }
                        try? FileManager.default.removeItem(at: url)
                    } catch {
                        out += "  FAIL \((error as? CookieReadError)?.message ?? "\(error)")\n"
                    }
                    FileHandle.standardError.write(out.data(using: .utf8)!)
                }
            }
            if let v = env["YTD_OUT"] { outputDir = v }
            if env["YTD_DOCKFRAMES"] != nil {          // the Dock animation's frames, as PNGs next to the snapshots
                let frames: [(String, Double?, CGFloat)] = [("0", 0, 0), ("35", 0.35, 0), ("70", 0.7, 0), ("100", 1, 0),
                                                            ("busy-a", nil, 0.3), ("busy-b", nil, 0.6)]
                for (name, f, ph) in frames {
                    let img = dockIcon(fill: f, phase: ph)
                    if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: prefix + "dock-\(name).png"))
                    }
                }
            }
            if let v = env["YTD_ADVTEXT"] { advText = v }
            if let v = env["YTD_URLTEXT"] { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppModel.shared?.url = v } }
            if let v = env["YTD_ADVVALUES"], let d = try? JSONSerialization.jsonObject(with: Data(v.utf8)) as? [String: String] { advValues = d }
            if let v = env["YTD_FF"] { ffRecipe = v }
            if let v = env["YTD_FFCUSTOM"] { ffCustom = v }
            if let v = env["YTD_FFEXT"] { ffExt = v }
            if env["YTD_FFDROP"] != nil { ffKeep = false }
            if let v = env["YTD_ADVINLINE"] { advTab = Int(v) ?? 0 }
            if env["YTD_FAKEHISTORY"] != nil {
                ytdlpHistory = [SavedCommand(text: "--sponsorblock-remove all --embed-chapters", pinned: true),
                                SavedCommand(text: "-f 137+140 --merge-output-format mkv")]
                ffHistory = [SavedCommand(text: "-vf hflip -c:a copy", ext: "mov")]
            }
            if env["YTD_SELFTEST"] != nil {
                var out = "SELFTEST\n"
                for raw in ["yt-dlp -f 'bv*+ba' --embed-chapters https://youtu.be/abc", "--proxy http://1.2.3.4:8080 -r 5M https://youtu.be/x",
                            "yt-dlp -q --print title -o \"%(title)s.%(ext)s\" --sponsorblock-remove sponsor “https://youtu.be/q”",
                            "yt-dlp \\\n  -x --audio-format mp3 \\\n  https://youtu.be/z", "—embed-subs --sub-langs he,en"] {
                    let r = parseYtdlpArgs(raw)
                    out += "  YT [\(raw)] → args=\(r.args) removed=\(r.removed) link=\(r.link ?? "nil")\n"
                }
                for raw in ["ffmpeg -y -i in.mp4 -vf hflip -c:a copy out.mov", "-c:v libx264 -crf 18", "-vf \"scale=1280:-2,fps=30\" -b:v 4M x.webm",
                            "-ss 10 -t 5 -c copy clip.mp4", "-q:a 0.5"] {
                    let r = parseFFmpegArgs(raw)
                    out += "  FF [\(raw)] → args=\(r.args) ext=\(r.ext ?? "nil")\n"
                }
                for raw in ["https://youtu.be/abc?t=5", "look at this https://www.youtube.com/watch?v=abc, nice",
                            "youtube.com/watch?v=abc", "www.youtube.com/shorts/xyz", "https://www.youtube.com/@Blender",
                            "https://www.youtube.com/@Blender/", "https://www.youtube.com/channel/UC123",
                            "https://www.youtube.com/@Blender/streams", "hello world", "v1.2", ""] {
                    out += "  LINK [\(raw)] → \(normalizeLink(raw) ?? "nil")\n"
                }
                out += "  TOOLS standalone=\(Tools.isStandalone) " + ["yt-dlp", "ffmpeg", "ffprobe", "deno"].map { "\($0)=\(Tools.find($0) ?? "nil")" }.joined(separator: " ") + "\n"
                out += "  PATH \(Tools.environment["PATH"] ?? "")\n"
                for raw in ["12", "145", "90", "1230", "13000", "1:30", "01:45", "1.5", "1m30s", "inf", "abc", "0"] {
                    out += "  TIME [\(raw)] → \(parseTypedTime(raw).map { "\($0) = \(fieldTime($0))" } ?? "nil")\n"
                }
                let errs: [(String, String?)] = [
                    ("ERROR: [youtube] x: Sign in to confirm you’re not a bot. Use --cookies-from-browser or --cookies", nil),
                    ("ERROR: [youtube] x: Sign in to confirm your age. This video may be inappropriate for some users.", nil),
                    ("ERROR: [youtube] x: Private video. Sign in if you've been granted access to this video", nil),
                    ("ERROR: [youtube] x: Video unavailable. This video has been removed by the uploader", nil),
                    ("ERROR: [youtube] x: Video unavailable. The uploader has not made this video available in your country", nil),
                    ("ERROR: unable to download video data: HTTP Error 403: Forbidden", nil),
                    ("ERROR: [youtube] x: Unable to download webpage: HTTP Error 429: Too Many Requests", nil),
                    ("ERROR: [youtube] x: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided, or not known>", nil),
                    ("ERROR: [download] Got error: The read operation timed out. Giving up after 10 retries", nil),
                    ("ERROR: unable to write data: [Errno 28] No space left on device", nil),
                    ("ERROR: unable to open for writing: [Errno 63] File name too long: 'x.part'", nil),
                    ("ERROR: unable to open for writing: [Errno 13] Permission denied: '/x/y.part'", nil),
                    ("ERROR: could not find chrome cookies database in '/Users/x/Library/Application Support/Google/Chrome'", nil),
                    ("ERROR: [Errno 1] Operation not permitted: '/Users/x/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies'", nil),
                    ("ERROR: [youtube] x: Requested format is not available. Use --list-formats", nil),
                    ("ERROR: [youtube] x: nsig extraction failed: Some formats may be missing", nil),
                    ("ERROR: [youtube] x: The page needs to be reloaded.", nil),
                    ("ERROR: Postprocessing: Conversion failed!", "EmbedThumbnail"),
                    ("ERROR: Postprocessing: Conversion failed!", "VideoConvertor"),
                    ("ERROR: Postprocessing: Conversion failed!", "Merger"),
                    ("ERROR: ffmpeg exited with code 1", nil),
                    ("ERROR: [youtube] x: This live event will begin in 3 hours.", nil),
                    ("ERROR: [youtube] x: Join this channel to get access to members-only content like this video", nil),
                    ("ERROR: [youtube] x: This video is DRM protected", nil),
                    ("ERROR: fragment 12 not found, unable to continue", nil),
                ]
                for (e, pp) in errs {
                    let f = classify(e, lastPP: pp)
                    out += "  ERR \(f) ← \(e.dropFirst(7).prefix(70)) | \(friendlyError(e, f).prefix(60))\n"
                }
                FileHandle.standardError.write(out.data(using: .utf8)!)
            }
            if let secs = env["YTD_FETCHREPORT"].flatMap({ Double($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + secs) {
                    guard let m = AppModel.shared else { return }
                    let t = "FETCH|link=\(m.link ?? "nil")|info=\(m.info?.title ?? "nil")|res=\(m.info?.maxHeight ?? 0)|live=\(m.info?.liveStatus ?? "-")|playlist=\(m.playlist?.entries.count ?? 0)|error=\(m.fetchError ?? "nil")|retry=\(m.fetchCanRetry)|login=\(m.fetchNeedsLogin)|canDownload=\(m.canDownload)|codecs=\(m.codecChoices.map { m.codecLabel($0) + ($0 == m.originalCodec ? " (original)" : "") })\n"
                    FileHandle.standardError.write(t.data(using: .utf8)!)
                }
            }
            if let secs = env["YTD_CANCEL_AFTER"].flatMap({ Double($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + secs) {
                    guard let m = AppModel.shared, let j = m.jobs.first(where: { $0.isActive }) else { return }
                    m.cancel(j)
                }
            }
            if env["YTD_RESUME"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    guard let m = AppModel.shared else { return }
                    let t = "RESTORED|" + m.jobs.map { "\($0.state):\($0.info.title.prefix(18)):\($0.detail.prefix(24))" }.joined(separator: "|") + "\n"
                    FileHandle.standardError.write(t.data(using: .utf8)!)
                    m.retryAll()
                }
            }
            if env["YTD_APPUPDATE"] != nil {       // check, then press "Update & relaunch"
                Task {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    while let m = AppModel.shared, m.appUpdate == .checking || m.appUpdate == .idle {
                        if m.appUpdate == .idle { await m.checkAppUpdate() }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    FileHandle.standardError.write("APPUPDATE \(String(describing: AppModel.shared?.appUpdate))\n".data(using: .utf8)!)
                    if env["YTD_APPUPDATE"] == "install" { AppModel.shared?.installAppUpdate() }
                }
            }
            if env["YTD_UPDATECHECK"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { AppModel.shared?.checkForUpdates() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                    FileHandle.standardError.write("UPDATESTATE \(String(describing: AppModel.shared?.updateState))\n".data(using: .utf8)!)
                }
            }
            if env["YTD_AUTODL"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                    guard let m = AppModel.shared else { return }
                    if env["YTD_PLAYLIST"] != nil { m.wholePlaylist = true }
                    if let n = env["YTD_CHAPTERS"].flatMap({ Int($0) }), let cs = m.info?.chapters {
                        m.useRanges = true
                        m.ranges = [TimeRange()]
                        cs.prefix(n).forEach { m.addChapter($0) }
                    } else if m.useRanges, let start = m.ranges[0].parsed?.0 {
                        m.ranges[0].end = formatTime(start + 5)
                    }
                    m.startDownload()
                }
            }
            for (i, delay) in [3.0, 11.0, 20.0, 45.0].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    let main = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 && $0.sheetParent == nil })
                    for (w, suffix) in [(main, ""), (main?.attachedSheet, "s"), (NSApp.modalWindow, "m")] {
                        guard let v = w?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(prefix)\(i)\(suffix).png"))
                    }
                }
            }
        }
    }

    func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastPasteboardChange else { return }
        lastPasteboardChange = pb.changeCount
        guard let s = pb.string(forType: .string)?.trimmed, looksLikeURL(s) else { return }
        if url.trimmed.isEmpty { url = s }
    }

    func pasteFromClipboard() {
        if let s = NSPasteboard.general.string(forType: .string)?.trimmed { url = s }
    }

    // MARK: tools & updates

    func checkTools() {
        missing = ["yt-dlp", "ffmpeg", "deno"].filter { Tools.find($0) == nil }
    }

    func installMissing() {
        guard let brew = Tools.find("brew") else {
            NSWorkspace.shared.open(URL(string: "https://brew.sh")!)
            return
        }
        installing = true
        installLine = L("מתקין \(missing.joined(separator: ", "))…", "Installing \(missing.joined(separator: ", "))…")
        let pkgs = missing
        Task {
            _ = await runProcess(brew, ["install"] + pkgs, onLine: { line, _ in
                DispatchQueue.main.async { AppModel.shared?.installLine = line }
            })
            installing = false
            checkTools()
            version = await currentVersion()
            if !missing.isEmpty { installLine = L("ההתקנה נכשלה. נסה בטרמינל: brew install \(missing.joined(separator: " "))", "Install failed. Try in Terminal: brew install \(missing.joined(separator: " "))") }
        }
    }

    func currentVersion() async -> String {
        guard let yt = Tools.find("yt-dlp") else { return "" }
        return (await runProcess(yt, ["--version"])).out.trimmed
    }

    /// Runs on every launch: one quick request for the latest yt-dlp release.
    /// Only if it's newer than the installed one do we run the (slower) real update.
    private func checkForUpdateOnLaunch() async {
        guard let latest = await latestReleaseTag() else { return }
        let installed = await currentVersion()
        guard !installed.isEmpty, latest > installed else { updateState = .upToDate; return }
        // Homebrew can lag a few hours behind a new release; don't retry the same version on every launch.
        let d = UserDefaults.standard
        if d.string(forKey: "pendingTag") == latest,
           Date().timeIntervalSince1970 - d.double(forKey: "pendingTagTime") < 2 * 3600 {
            updateState = .notYet(latest)
            return
        }
        updateState = .updating
        await update(force: true)
        if version < latest {
            d.set(latest, forKey: "pendingTag")
            d.set(Date().timeIntervalSince1970, forKey: "pendingTagTime")
            updateState = .notYet(latest)
        } else {
            updateState = .updated
        }
    }

    /// Step 1 (the Settings button): only look, don't change anything.
    func checkForUpdates() {
        if appUpdate != .installing { Task { await checkAppUpdate() } }
        guard updateState != .checking, updateState != .updating else { return }
        updateState = .checking
        Task {
            let installed = await currentVersion()
            version = installed
            guard let latest = await latestReleaseTag(), !installed.isEmpty else { updateState = .failed; return }
            updateState = latest > installed ? .available(latest) : .upToDate
        }
    }

    /// Step 2: install the version found in step 1.
    func installUpdate() {
        guard case .available(let latest) = updateState else { return }
        updateState = .updating
        Task {
            await update(force: true)
            updateState = version >= latest ? .updated : .notYet(latest)
        }
    }

    // MARK: yt-dlp from GitHub (while Homebrew lags behind)

    /// After a failed download: if yt-dlp has a newer release, find out whether Homebrew has it yet,
    /// so the GitHub offer can appear when it doesn't. At most once every 10 minutes.
    private func checkAfterFailure() {
        githubBannerHidden = false
        switch updateState { case .checking, .updating, .notYet: return; default: break }
        if let t = lastFailureCheck, Date().timeIntervalSince(t) < 600 { return }
        lastFailureCheck = Date()
        Task {
            guard let latest = await latestReleaseTag() else { return }
            let installed = await currentVersion()
            guard !installed.isEmpty, latest > installed else { return }
            if autoUpdate { await checkForUpdateOnLaunch() } else { updateState = .available(latest) }
        }
    }

    /// Takes the latest yt-dlp straight from GitHub (the official macOS build, checked against the
    /// release's SHA2-256SUMS) and uses it until Homebrew has that version too.
    func installYtdlpFromGitHub() {
        switch updateState { case .checking, .updating: return; default: break }
        updateState = .updating
        githubInstalling = true
        Task {
            let ok = await downloadGitHubYtdlp()
            version = await currentVersion()
            updateState = ok ? .updated : .githubFailed
            githubInstalling = false
            githubJustInstalled = ok
            checkTools()
        }
    }

    private func downloadGitHubYtdlp() async -> Bool {
        guard let tag = await latestReleaseTag() else { return false }
        let base = "https://github.com/yt-dlp/yt-dlp/releases/download/\(tag)/"
        guard let sumsURL = URL(string: base + "SHA2-256SUMS"), let zipURL = URL(string: base + "yt-dlp_macos.zip"),
              let (sums, r1) = try? await URLSession.shared.data(from: sumsURL),
              (r1 as? HTTPURLResponse)?.statusCode == 200,
              let line = String(decoding: sums, as: UTF8.self).split(separator: "\n")
                  .first(where: { $0.hasSuffix(" yt-dlp_macos.zip") }),
              let expected = line.split(separator: " ").first.map({ String($0).lowercased() }),
              let (tmp, r2) = try? await URLSession.shared.download(from: zipURL)
        else { return false }
        let fm = FileManager.default
        defer { try? fm.removeItem(at: tmp) }
        guard (r2 as? HTTPURLResponse)?.statusCode == 200,
              let zip = try? Data(contentsOf: tmp, options: .mappedIfSafe),
              SHA256.hash(data: zip).map({ String(format: "%02x", $0) }).joined() == expected else { return false }
        let dir = Tools.githubDir, staging = dir + ".new"
        try? fm.removeItem(atPath: staging)
        try? fm.createDirectory(atPath: staging, withIntermediateDirectories: true)
        // the first run of new files is slow (macOS checks them), so do it here and not in the next download
        guard (await runProcess("/usr/bin/ditto", ["-x", "-k", tmp.path, staging])).status == 0,
              (await runProcess(staging + "/yt-dlp_macos", ["--version"])).out.trimmed == tag else {
            try? fm.removeItem(atPath: staging)
            return false
        }
        while jobs.contains(where: { $0.process?.isRunning == true }) {      // never swap yt-dlp under a download
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        try? fm.removeItem(atPath: dir)
        do { try fm.moveItem(atPath: staging, toPath: dir) } catch { try? fm.removeItem(atPath: staging); return false }
        return true
    }

    /// Removes the GitHub copy once Homebrew's (or the system's, or — standalone — the app's own) yt-dlp is at least as new.
    private func dropGitHubYtdlpIfCaughtUp() async {
        let gh = Tools.githubYtdlp
        guard FileManager.default.isExecutableFile(atPath: gh), let sys = Tools.baseYtdlp else { return }
        let ghVersion = (await runProcess(gh, ["--version"])).out.trimmed
        let sysVersion = (await runProcess(sys, ["--version"])).out.trimmed
        guard !sysVersion.isEmpty, sysVersion >= ghVersion else { return }
        while jobs.contains(where: { $0.process?.isRunning == true }) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        try? FileManager.default.removeItem(atPath: Tools.githubDir)
        version = await currentVersion()
    }

    /// Standalone build: a downloaded app is quarantined, and so is every tool inside it. Once the user has opened
    /// it (Open Anyway), take the flag off the whole bundle so the tools inside run without a Gatekeeper check each
    /// (the owner accepted this for the cask too). An app still running from where it was downloaded is
    /// "translocated" to a read-only copy: it can't update itself there, so ask to move it to Applications.
    private func releaseFromQuarantine() {
        let path = Bundle.main.bundlePath
        if path.contains("/AppTranslocation/") {
            guard ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] == nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let a = NSAlert()
                a.messageText = L("כדאי להעביר את YTD לתיקיית היישומים", "Move YTD to the Applications folder")
                a.informativeText = L("גרור את YTD לתיקיית Applications ופתח אותו משם — אחרת הוא לא יוכל להתעדכן.",
                                      "Drag YTD into Applications and open it from there — otherwise it can't update itself.")
                a.runModal()
            }
            return
        }
        Task.detached { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/xattr"), arguments: ["-dr", "com.apple.quarantine", path]) }
    }

    // MARK: what's new

    private var isTestRun: Bool { ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] != nil }

    /// On launch: if this version is newer than the last one whose notes were seen, offer them (one line, folded).
    /// A new install shows nothing. The first version with this feature can't know what came before, so an
    /// existing user (yt-dlp has been checked before) sees this version's notes only.
    /// Notes already read in the preview before updating aren't offered again.
    func offerWhatsNewAfterUpdate() {
        let env = ProcessInfo.processInfo.environment, d = UserDefaults.standard, current = appVersion
        let seen = env["YTD_WHATSNEWSEEN"] ?? d.string(forKey: "whatsNewSeen")       // test hook: pretend this was seen last
        if seen == nil && d.object(forKey: "lastUpdate") == nil && env["YTD_WHATSNEWSEEN"] == nil { markWhatsNewSeen(); return }
        if let s = seen, !Self.isNewer(current, than: s) { return }
        if let p = d.string(forKey: "whatsNewPreviewed"), !Self.isNewer(current, than: p), env["YTD_WHATSNEWSEEN"] == nil {
            markWhatsNewSeen(); return
        }
        let list = WhatsNew.between(WhatsNew.bundled, after: seen ?? WhatsNew.bundled.dropFirst().first?.version, upTo: current)
        guard !list.isEmpty else { markWhatsNewSeen(); return }
        whatsNewEntries = list
        whatsNewMode = .updated(current)
        whatsNewOpen = env["YTD_WHATSNEWOPEN"] != nil
        whatsNewShowAll = env["YTD_WHATSNEWOPEN"] == "all"
    }

    private func markWhatsNewSeen() {
        guard !isTestRun else { return }          // test runs never write settings
        UserDefaults.standard.set(appVersion, forKey: "whatsNewSeen")
    }

    func toggleWhatsNew() {
        withAnimation(.easeOut(duration: 0.2)) { whatsNewOpen.toggle(); if !whatsNewOpen { whatsNewShowAll = false } }
        if whatsNewOpen, case .updated = whatsNewMode { markWhatsNewSeen() }
    }

    func closeWhatsNew() {
        if case .updated = whatsNewMode { markWhatsNewSeen() }
        withAnimation(.easeOut(duration: 0.2)) { whatsNewMode = nil; whatsNewOpen = false; whatsNewShowAll = false }
    }

    /// Before updating: the new release's notes for the versions between this one and `latest`.
    private func fetchPreviewNotes(upTo latest: String) async {
        let env = ProcessInfo.processInfo.environment
        guard let url = URL(string: env["YTD_WHATSNEWURL"] ?? WhatsNew.remoteURL),     // test hook: another file
              let (data, resp) = try? await URLSession.shared.data(from: url),
              url.isFileURL || (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
        let all = WhatsNew.decode(data)
        previewNotes = WhatsNew.between(all, after: appVersion, upTo: latest)
        previewAll = WhatsNew.between(all, after: nil, upTo: latest)
        if env["YTD_WHATSNEWOPEN"] == "preview" { showPreview() }
    }

    /// What the open banner lists: the new versions, or with "Earlier versions" every version there is.
    var whatsNewShown: [WhatsNewVersion] {
        guard whatsNewShowAll else { return whatsNewEntries }
        if case .preview = whatsNewMode { return previewAll }
        return WhatsNew.between(WhatsNew.bundled, after: nil, upTo: appVersion)
    }
    /// More versions exist than the ones offered.
    var whatsNewHasEarlier: Bool {
        let all: [WhatsNewVersion]
        if case .preview = whatsNewMode { all = previewAll } else { all = WhatsNew.between(WhatsNew.bundled, after: nil, upTo: appVersion) }
        return all.count > whatsNewEntries.count
    }

    func showPreview() {
        guard case .available(let v) = appUpdate, !previewNotes.isEmpty else { return }
        whatsNewEntries = previewNotes
        withAnimation(.easeOut(duration: 0.2)) { whatsNewMode = .preview(v); whatsNewOpen = true }
        if !isTestRun { UserDefaults.standard.set(v, forKey: "whatsNewPreviewed") }
    }

    // MARK: updating YTD itself

    static let appRepo = "eliyahillel/YTD"

    var appVersion: String {
        ProcessInfo.processInfo.environment["YTD_APPVERSION"]          // test hook: pretend to be older
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
    }

    enum BrewKind { case formula, cask }
    /// How Homebrew installed this copy, if it did (so the update button can update it in place):
    /// the cask puts the ready-made app in /Applications, the older formula built it inside the Cellar.
    var brewKind: BrewKind? {
        if Tools.isStandalone { return nil }        // updates itself with Sparkle, even if a cask was installed before
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        if path.contains("/Cellar/ytd/") { return .formula }
        if path == "/Applications/YTD.app", let brew = Tools.find("brew") {
            let prefix = ((brew as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            if FileManager.default.fileExists(atPath: prefix + "/Caskroom/ytd") { return .cask }
        }
        return nil
    }
    var brewInstalled: Bool { brewKind != nil }
    /// This copy can update itself in place (Homebrew, or Sparkle in the standalone build).
    var canSelfUpdate: Bool { brewInstalled || Tools.isStandalone }

    /// "1.0.10" is newer than "1.0.9".
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    private func latestAppVersion() async -> String? {
        guard let url = URL(string: "https://api.github.com/repos/\(Self.appRepo)/tags?per_page=100") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let versions = list.compactMap { $0["name"] as? String }
            .map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
            .filter { $0.range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression) != nil }
        return versions.max { Self.isNewer($1, than: $0) }
    }

    func checkAppUpdate() async {
        guard appUpdate != .installing, appUpdate != .checking else { return }
        appUpdate = .checking
        guard let latest = await latestAppVersion() else { appUpdate = .failed; return }
        appUpdate = Self.isNewer(latest, than: appVersion) ? .available(latest) : .upToDate
        if case .available(let v) = appUpdate { await fetchPreviewNotes(upTo: v) }
    }

    /// Homebrew copy: upgrade in place and relaunch. Any other copy: open the project page.
    func installAppUpdate() {
        guard case .available = appUpdate else { return }
        #if STANDALONE
        AppUpdater.check()         // Sparkle shows the new version, downloads, checks its signature, installs, reopens
        return
        #endif
        guard let kind = brewKind, let brew = Tools.find("brew") else {
            if let u = URL(string: "https://github.com/\(Self.appRepo)") { NSWorkspace.shared.open(u) }
            return
        }
        appUpdate = .installing
        Task {
            while hasActive { try? await Task.sleep(nanoseconds: 2_000_000_000) }   // let downloads finish first
            _ = await runProcess(brew, ["update", "--quiet"])
            let r = await runProcess(brew, kind == .cask ? ["upgrade", "--cask", "eliyahillel/tap/ytd"]
                                                         : ["upgrade", "--formula", "eliyahillel/tap/ytd"])
            let prefix = ((brew as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            let app = kind == .cask ? "/Applications/YTD.app" : prefix + "/opt/ytd/YTD.app"
            let plist = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
            let now = plist?["CFBundleShortVersionString"] as? String ?? ""
            guard Self.isNewer(now, than: appVersion) else {
                let why = (r.err + "\n" + r.out).split(separator: "\n").last { $0.contains("Error") }.map(String.init)
                appUpdate = .installFailed(why ?? L("Homebrew לא התקין את הגרסה החדשה", "Homebrew didn't install the new version"))
                return
            }
            // The user already approved YTD once and asked for this update from inside it (their choice, 2026-12-01):
            // don't make macOS ask "Open Anyway" again for every new version.
            if kind == .cask { _ = await runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app]) }
            // reopen the new copy a moment after this one quits
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app]
            try? p.run()
            saveHistory()
            NSApp.terminate(nil)
        }
    }

    private func latestReleaseTag() async -> String? {
        guard let url = URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String else { return nil }
        return tag
    }

    func startUpdate(force: Bool) {
        guard updateTask == nil else { return }
        updateTask = Task {
            await performUpdate(force: force)
            updateTask = nil
        }
    }

    func waitForUpdate() async {
        if let t = updateTask { await t.value }
    }

    func update(force: Bool) async {
        if updateTask == nil { startUpdate(force: force) }
        await waitForUpdate()
    }

    private func performUpdate(force: Bool) async {
        // never replace yt-dlp while a download is using it
        while jobs.contains(where: { $0.process?.isRunning == true }) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        updating = true
        updateNote = L("בודק עדכונים…", "Checking for updates…")
        let before = await currentVersion()
        if Tools.isStandalone {
            // no Homebrew here: a newer yt-dlp comes straight from GitHub (checked against its SHA2-256SUMS);
            // ffmpeg and deno are updated with the app itself
            if let latest = await latestReleaseTag(), latest > before { _ = await downloadGitHubYtdlp() }
        } else if let brew = Tools.find("brew"), (await runProcess(brew, ["list", "--versions", "yt-dlp"])).status == 0 {
            if force { _ = await runProcess(brew, ["update", "--quiet"]) }
            var pkgs = ["yt-dlp"]
            if (await runProcess(brew, ["list", "--versions", "deno"])).status == 0 { pkgs.append("deno") }
            _ = await runProcess(brew, ["upgrade", "--quiet"] + pkgs)
        } else if let yt = Tools.findSystem("yt-dlp") {
            _ = await runProcess(yt, ["-U"])
        }
        await dropGitHubYtdlpIfCaughtUp()
        if let yt = Tools.find("yt-dlp") { _ = await runProcess(yt, ["--rm-cache-dir"]) }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdate")
        version = await currentVersion()
        updateNote = (!before.isEmpty && before != version) ? L("עודכן עכשיו", "Just updated") : L("מעודכן", "Up to date")
        updating = false
        checkTools()
    }

    // MARK: fetch video info

    /// The usable link inside whatever is in the field (nil = no link there).
    var link: String? { normalizeLink(url) }

    private func scheduleFetch() {
        fetchTask?.cancel()
        fetchProcess?.terminate()
        fetchProcess = nil
        info = nil
        fetchError = nil
        fetchCanRetry = false
        fetchNeedsLogin = false
        pendingDownload = false
        playlistTask?.cancel()
        playlist = nil
        wholePlaylist = false
        guard let u = link else {
            fetching = false
            return      // not a link (yet): say so only if Download is pressed
        }
        fetching = true
        fetchTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            await fetchInfo(u, attempt: 1, useCookies: true)
        }
    }

    /// "Try again" on a failed preview.
    func refetch() { scheduleFetch() }

    func loginAndRefetch(_ browser: String) {
        cookiesBrowser = browser
        scheduleFetch()
    }

    /// One request for a video's details. Never hangs: gives up after 75 seconds.
    private func fetchJSON(_ u: String, useCookies: Bool, clientStep: Int, playlist: Bool = false, track: Bool = true)
        async -> (obj: [String: Any]?, err: String, timedOut: Bool) {
        guard let yt = Tools.find("yt-dlp") else { return (nil, "yt-dlp missing", false) }
        var args = ["--ignore-config", playlist ? "--yes-playlist" : "--no-playlist", "--flat-playlist", "-J",
                    "--no-warnings", "--socket-timeout", "20"]
        var cookieFile: URL?
        defer { if let f = cookieFile { try? FileManager.default.removeItem(at: f) } }
        if useCookies {
            let c = await cookieArgs()
            if let e = c.error { return (nil, "ERROR: could not read the cookies database: \(e)", false) }
            args += c.args
            cookieFile = c.file
        }
        if clientStep == 1 { args += ["--extractor-args", "youtube:player_client=web_embedded"] }
        let timedOut = Flag()
        let box = ProcBox()
        let timer = Task {
            try? await Task.sleep(nanoseconds: 75_000_000_000)
            if !Task.isCancelled { timedOut.on = true; box.p?.terminate() }
        }
        let r = await runProcess(yt, args + [u], started: { p in
            box.p = p
            if track { DispatchQueue.main.async { AppModel.shared?.fetchProcess = p } }
        })
        timer.cancel()
        if r.status == 0, let data = r.out.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return (obj, "", false)
        }
        return (nil, r.err, timedOut.on)
    }

    private func fetchInfo(_ u: String, attempt: Int, useCookies: Bool) async {
        await waitForUpdate()
        guard !Task.isCancelled, link == u else { return }
        guard Tools.find("yt-dlp") != nil else { fetching = false; return }
        let res = await fetchJSON(u, useCookies: useCookies, clientStep: 0)
        guard !Task.isCancelled, link == u else { return }
        fetchProcess = nil

        if let obj = res.obj {
            if (obj["_type"] as? String) == "playlist" {
                // A link to a playlist (or a channel) itself: the only thing to download is all of it.
                fetching = false
                if let pl = PlaylistInfo(json: obj) {
                    playlist = pl
                    wholePlaylist = true
                    if pendingDownload { startDownload() }
                } else {
                    pendingDownload = false
                    fetchError = L("הפלייליסט ריק או לא זמין.", "The playlist is empty or unavailable.")
                }
                return
            }
            var v = VideoInfo(json: obj, url: u)
            // YouTube sometimes answers with a crippled list (360p only). Ask another way before believing it.
            if isYouTube(u), v.looksDegraded {
                let alt = await fetchJSON(u, useCookies: useCookies, clientStep: 1)
                guard !Task.isCancelled, link == u else { return }
                if let o2 = alt.obj {
                    var v2 = VideoInfo(json: o2, url: u)
                    if (v2.maxHeight ?? 0) > (v.maxHeight ?? 0) { v2.clientStep = 1; v = v2 }
                }
            }
            fetching = false
            if v.liveStatus == "is_upcoming" {
                pendingDownload = false
                fetchCanRetry = true
                fetchError = L("השידור הזה עוד לא התחיל. נסה שוב כשהוא יעלה לאוויר.", "This stream hasn't started yet. Try again once it's live.")
                return
            }
            info = v
            if v.isLive { useRanges = false }
            if pendingDownload { startDownload() } else if !v.isLive { applyTimestamp(from: u) }
            loadPlaylistIfLinked(u)
            return
        }

        // --- it failed: fix what can be fixed before bothering the user
        let f: Failure = res.timedOut ? .network : classify(res.err, lastPP: nil)
        switch f {
        case .cookies where useCookies && !cookiesBrowser.isEmpty:
            // the browser account can't be read → a public video doesn't need it anyway
            await fetchInfo(u, attempt: attempt, useCookies: false)
            return
        case .offline, .network:
            if Net.shared.online, attempt < 3 {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
                await fetchInfo(u, attempt: attempt + 1, useCookies: useCookies)
                return
            }
        case .botCheck, .extraction, .rateLimited:
            if !forcedUpdateThisSession {
                forcedUpdateThisSession = true
                await throttledUpdate()
                await fetchInfo(u, attempt: attempt + 1, useCookies: useCookies)
                return
            }
        default:
            break
        }
        guard !Task.isCancelled, link == u else { return }
        fetching = false
        pendingDownload = false
        fetchCanRetry = f != .unavailable
        if (f == .auth || f == .botCheck), !cookiesBrowser.isEmpty, let problem = cookieProblem {
            fetchNeedsLogin = true
            fetchError = L("הסרטון דורש התחברות, אבל לא הצלחתי לקרוא את החשבון: \(problem)", "This video needs a sign-in, but the account couldn't be read: \(problem)")
        } else if (f == .auth || f == .botCheck) && cookiesBrowser.isEmpty {
            fetchNeedsLogin = true
            fetchError = f == .auth
                ? L("הסרטון הזה דורש התחברות ליוטיוב (הגבלת גיל, חברי ערוץ או סרטון פרטי).", "This video needs a YouTube sign-in (age-restricted, members-only or private).")
                : L("יוטיוב חושד שזו הורדה אוטומטית. התחברות דרך הדפדפן בדרך כלל פותרת את זה.", "YouTube suspects an automated download. Signing in through your browser usually fixes it.")
        } else if res.timedOut {
            fetchError = L("יוטיוב לא ענה בזמן. בדוק את החיבור ונסה שוב.", "YouTube didn't answer in time. Check your connection and try again.")
        } else {
            fetchError = friendlyError(res.err, f)
        }
        // offline → pick the link up again by itself when the connection is back
        if !Net.shared.online {
            Task {
                while link == u, fetchError != nil, !fetching {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if Net.shared.online, link == u, fetchError != nil { scheduleFetch(); return }
                }
            }
        }
    }

    /// The link is a single video that sits inside a playlist → fetch the playlist too, so we can ask.
    private func loadPlaylistIfLinked(_ u: String) {
        guard let r = u.range(of: #"[?&]list=([A-Za-z0-9_-]+)"#, options: .regularExpression) else { return }
        let listID = u[r].split(separator: "=").last.map(String.init) ?? ""
        // "Mix"/radio lists (RD…) are endless auto-generated queues, not real playlists.
        guard !listID.hasPrefix("RD") else { return }
        playlistTask = Task {
            let res = await fetchJSON(u, useCookies: true, clientStep: 0, playlist: true, track: false)
            guard !Task.isCancelled, link == u, let obj = res.obj,
                  let pl = PlaylistInfo(json: obj), pl.entries.count > 1 else { return }
            playlist = pl
        }
    }

    private func applyTimestamp(from u: String) {
        guard let m = u.range(of: #"[?&#]t=[0-9hms.]+"#, options: .regularExpression) else { return }
        let raw = u[m].split(separator: "=").last.map(String.init) ?? ""
        guard let t = parseTime(raw), t > 0 else { return }
        if let d = info?.duration, t >= d - 0.5 { return }
        useRanges = true
        ranges = [TimeRange(start: fieldTime(t), end: "")]
    }

    // MARK: queue

    /// Why a time range can't be used, or nil when it's fine.
    func rangeProblem(_ r: TimeRange) -> String? {
        guard let p = r.parsed else { return L("זמן לא תקין", "Invalid time") }
        if let d = info?.duration, p.0 >= d - 0.5 {
            return L("ההתחלה אחרי סוף הסרטון (\(formatTime(d)))", "Starts after the video ends (\(formatTime(d)))")
        }
        return nil
    }

    func startDownload() {
        if link == nil {
            if !url.trimmed.isEmpty { fetchError = L("זה לא נראה כמו קישור", "That doesn't look like a link") }
            return
        }
        guard canDownload else { return }
        if firstDownloadFolderNotice() { return }
        rememberCommands()
        if downloadsPlaylist, let pl = playlist {
            pendingDownload = false
            if pl.entries.count > 50 {
                let alert = NSAlert()
                alert.messageText = L("להוריד \(pl.entries.count) סרטונים?", "Download \(pl.entries.count) videos?")
                alert.informativeText = L("זו רשימה גדולה. ההורדה תיקח זמן ומקום בדיסק.", "This is a large list. It will take time and disk space.")
                alert.addButton(withTitle: L("הורד הכול", "Download all"))
                alert.addButton(withTitle: L("ביטול", "Cancel"))
                if alert.runModal() != .alertFirstButtonReturn { return }
            }
            let o = currentOptions
            for (i, entry) in pl.entries.enumerated() {
                let job = Job(info: entry, opts: o, range: nil)
                job.folder = pl.folderName
                job.index = i + 1
                jobs.insert(job, at: 0)
            }
            url = ""
            useRanges = false
            ranges = [TimeRange()]
            saveHistory()
            pump()
            return
        }
        guard let info else { pendingDownload = true; return }
        pendingDownload = false
        var specs: [(range: (Double, Double?)?, name: String?)] = [(range: nil, name: nil)]
        if useRanges && !info.isLive {
            specs = ranges.compactMap { r -> (range: (Double, Double?)?, name: String?)? in
                guard var p = r.parsed else { return nil }
                let name = chapterName(for: p)
                // an end past the video's length simply means "to the end"
                if let d = info.duration, let e = p.1, e >= d - 0.5 { p.1 = nil }
                return (range: p, name: name)
            }
        }
        for s in specs {
            var o = currentOptions
            o.exactCut = s.range != nil
            let job = Job(info: info, opts: o, range: s.range)
            job.rangeName = s.name
            jobs.insert(job, at: 0)
        }
        url = ""
        useRanges = false
        ranges = [TimeRange()]
        saveHistory()
        pump()
    }

    func pump() {
        updateBadge()
        keepAwake(hasActive)
        guard !jobs.contains(where: { $0.isActive }) else { return }
        guard let next = jobs.last(where: { $0.state == .queued }) else { return }
        next.state = .running
        Task {
            await run(next)
            // be gentle with the site when going through a whole list
            if next.folder != nil, jobs.contains(where: { $0.state == .queued }) {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            pump()
        }
    }

    /// A long download must not die because the Mac went to sleep.
    private func keepAwake(_ on: Bool) {
        if on, awakeToken == nil {
            awakeToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                               reason: "Downloading")
        } else if !on, let t = awakeToken {
            ProcessInfo.processInfo.endActivity(t)
            awakeToken = nil
        }
    }

    func cancel(_ job: Job, byUser: Bool = true) {
        job.cancelRequested = true
        job.cancelledByUser = byUser
        if job.state == .queued {
            job.state = .cancelled
            job.detail = L("בוטל", "Cancelled")
            updateBadge()
        } else if let p = job.process, p.isRunning {
            p.interrupt()
            // a live recording needs time to finish writing its file
            let grace: Double = job.info.isLive ? 45 : 5
            DispatchQueue.main.asyncAfter(deadline: .now() + grace) { if p.isRunning { killTree(p) } }
        }
        // otherwise the download is between attempts (waiting to retry) and its loop will notice
    }

    func cancelAll(byUser: Bool = false) {
        jobs.forEach { if $0.isActive || $0.state == .queued { cancel($0, byUser: byUser) } }
    }

    /// Called when the app quits: stop every child process so nothing keeps running unseen.
    func killAll() {
        saveHistory()
        fetchProcess?.terminate()
        for j in jobs { if let p = j.process, p.isRunning { p.interrupt() } }
    }

    func retry(_ job: Job, browser: String? = nil, overwrite: Bool = false) {
        if let browser { cookiesBrowser = browser }
        job.fix = Remedies()
        job.fix.extractStep = job.startStep
        job.fix.forceOverwrite = overwrite
        job.state = .queued
        job.detail = L("ממתין בתור", "Waiting in queue")
        job.progress = nil
        job.needsCookies = false
        job.needsFolder = false
        job.warning = false
        job.alreadyExisted = false
        job.cancelRequested = false
        job.cancelledByUser = false
        saveHistory()
        pump()
    }

    /// Everything that failed or was left unfinished.
    var resumable: [Job] { jobs.filter { $0.state == .failed || $0.state == .cancelled } }

    func retryFailed() {
        for j in jobs where j.state == .failed { retry(j) }
    }

    func retryAll() {
        for j in resumable {
            j.fix = Remedies()
            j.fix.extractStep = j.startStep
            j.state = .queued
            j.detail = L("ממתין בתור", "Waiting in queue")
            j.progress = nil
            j.needsCookies = false
            j.needsFolder = false
            j.cancelRequested = false
            j.cancelledByUser = false
        }
        saveHistory()
        pump()
    }

    func remove(_ job: Job) {
        if job.isActive || job.state == .queued { cancel(job) }
        jobs.removeAll { $0.id == job.id }
        saveHistory()
        updateBadge()
    }

    func clearFinished() {
        jobs.removeAll { [.done, .failed, .cancelled].contains($0.state) }
        saveHistory()
    }

    // MARK: history (finished downloads survive a relaunch)

    private var historyURL: URL? {
        let env = ProcessInfo.processInfo.environment
        if let p = env["YTD_HISTORY"] { return URL(fileURLWithPath: p) }
        if env["YTD_SNAPSHOT"] != nil { return nil }       // test runs never touch the real history
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("YTD", isDirectory: true)
        let old = support.appendingPathComponent("YT Downloader", isDirectory: true)   // name before 1.0.1
        if !FileManager.default.fileExists(atPath: dir.path) { try? FileManager.default.moveItem(at: old, to: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    func loadHistory() {
        guard let u = historyURL, let data = try? Data(contentsOf: u) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let items = try? dec.decode([HistoryItem].self, from: data) else { return }
        jobs = items.map { Job(history: $0) }
    }

    func saveHistory() {
        guard let u = historyURL else { return }
        let items = jobs.filter { $0.worthKeeping }.prefix(400).map { $0.historyItem }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(Array(items)) { try? data.write(to: u, options: .atomic) }
    }

    /// Earlier finished downloads of the video that's in the link field now.
    var previousDownloads: [Job] {
        guard let id = info?.id else { return [] }
        return jobs.filter { $0.state == .done && $0.info.id == id }
    }

    // MARK: chapters

    func addChapter(_ c: Chapter) {
        let r = TimeRange(start: fieldTime(c.start), end: fieldTime(c.end))
        if ranges.count == 1, ranges[0].start.trimmed.isEmpty, ranges[0].end.trimmed.isEmpty { ranges = [r] }
        else { ranges.append(r) }
    }

    func addAllChapters() {
        guard let cs = info?.chapters, !cs.isEmpty else { return }
        ranges = cs.map { TimeRange(start: fieldTime($0.start), end: fieldTime($0.end)) }
    }

    /// If a clip covers exactly one chapter, the file is named after that chapter.
    private func chapterName(for seg: (Double, Double?)?) -> String? {
        guard let seg, let end = seg.1 else { return nil }
        return info?.chapters.first { abs($0.start - seg.0) < 1.0 && abs($0.end - end) < 1.0 }?.title
    }

    // MARK: download engine

    private func cookiesActive(_ job: Job) -> Bool { !cookiesBrowser.isEmpty && !job.fix.noCookies }

    private func buildArgs(_ job: Job, attempt: Int, cookies: [String] = []) -> [String] {
        var dir = (job.outDir ?? outputDir).replacingOccurrences(of: "%", with: "%%")
        if let f = job.folder { dir += "/" + f.replacingOccurrences(of: "%", with: "%%") }
        let num = job.index.map { String(format: "%02d - ", $0) } ?? ""
        // byte limits keep the whole name under the 255-byte file-name cap, also with Hebrew titles
        let title = "%(title).\(job.fix.shortName ? 60 : 120)B"
        var a = ["--ignore-config", "--no-playlist", "--no-mtime", "-N", "4", "--newline", "--progress",
                 // patience with a flaky connection, and never a silently damaged file
                 "--socket-timeout", "30", "--retries", "10", "--fragment-retries", "15", "--retry-sleep", "exp=1:20",
                 "--abort-on-unavailable-fragments",
                 "--progress-template", "download:PROG|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s",
                 "--progress-template", "postprocess:POST|%(progress.postprocessor)s",
                 "--print", "before_dl:SEL|%(height)s|%(width)s|%(formats.:.vcodec)j",
                 "--print", "before_dl:BASE|%(filename)s",
                 "--print", "after_move:FINAL|%(filepath)s"]
        if let ff = Tools.find("ffmpeg") { a += ["--ffmpeg-location", ff] }
        // where relative names land (a parameter's own "-o", files per chapter…)
        a += ["-P", (job.outDir ?? outputDir) + (job.folder.map { "/" + $0 } ?? "")]
        a += cookies
        switch job.fix.extractStep {
        case 1: a += ["--extractor-args", "youtube:player_client=web_embedded"]
        case 2: a += ["--force-ipv4"]
        case 3: a += ["--extractor-args", "youtube:player_client=tv_simply,android_vr,mweb"]
        default: break
        }
        if job.fix.forceOverwrite { a.append("--force-overwrites") }
        var o = job.opts
        if job.fix.noEmbed { o.embed = false }
        a += o.args(softwareEncode: job.fix.softwareEncode)
        if let r = job.range, !job.info.isLive {
            let end = r.1.map { String(format: "%.3f", $0) } ?? "inf"
            // An exact cut re-encodes the clip
            a += ["--download-sections", "*" + String(format: "%.3f", r.0) + "-" + end, "--force-keyframes-at-cuts"]
            // video: at high quality instead of ffmpeg's defaults. Audio: ffmpeg picks the codec that fits the
            // container it gets (Opus in WebM, AAC in M4A) — forcing AAC into WebM fails with "Invalid argument".
            if job.opts.kind == .video {
                a += ["--downloader-args", "ffmpeg_o:-c:v libx264 -crf 16 -preset fast -c:a aac -b:a 256k"]
            }
        }
        let suffix = job.rangeFileLabel.map { " [\($0.replacingOccurrences(of: "%", with: "%%"))]" } ?? ""
        // File name ends with what was downloaded, e.g. "[1080p60 H264]" or "[MP3]"
        let tag: String
        if job.opts.overridesFormat {
            tag = " [%(height&{}p |)s%(format_id)s]"         // the streams the user picked, e.g. "[1080p 137+140]"
        } else if job.opts.kind == .audio {
            tag = " [\(job.opts.audioFormat.rawValue.uppercased())]"
        } else {
            let c = (job.opts.exactCut || job.opts.codec == .h264) ? "H264" : job.opts.codec.title
            tag = " [%(height&{}p|)s%(fps&{:.0f}|)s \(c)]"
        }
        let name = "\(title)\(suffix)\(tag)\(job.nameSuffix)"
        if job.opts.hasExtras {
            // Extras → everything in its own folder
            let folder = "\(dir)/\(num)\(title)\(suffix)\(job.nameSuffix)"
            if job.opts.infoFile {
                let meta = "URL: %(webpage_url)s\nChannel: %(uploader)s\nDate: %(upload_date>%Y-%m-%d)s\nViews: %(view_count)s\nComments: %(comment_count)s\nDescription:\n----------------------------------------\n%(description)s"
                a += ["--print-to-file", meta, "\(folder)/_info.txt"]
            }
            a += ["-o", "\(folder)/\(name).%(ext)s"]
        } else {
            a += ["-o", "\(dir)/\(num)\(name).%(ext)s"]
        }
        let extra = job.opts.extra ?? []
        if extra.contains("--split-chapters"), !extra.contains(where: { $0.hasPrefix("chapter:") }) {
            a += ["-o", "chapter:\(dir)/\(num)\(title) - %(section_number)02d %(section_title).80B.%(ext)s"]
        }
        a += faultArgs(attempt)
        a += extra                  // last, so they win over the app's own choices
        return a + [job.info.url]
    }

    /// Test hook: YTD_FAULT breaks the first attempt on purpose, to prove the recovery works.
    private func faultArgs(_ attempt: Int) -> [String] {
        guard attempt == 1, let f = ProcessInfo.processInfo.environment["YTD_FAULT"] else { return [] }
        switch f {
        case "network": return ["--proxy", "http://127.0.0.1:9"]
        case "lowres": return ["--extractor-args", "youtube:player_client=mweb"]
        case "embed": return ["--postprocessor-args", "EmbedThumbnail:-this_flag_does_not_exist 1"]
        case "convert": return ["--postprocessor-args", "VideoConvertor:-c:v no_such_encoder"]
        default: return []
        }
    }

    private func handle(_ line: String, _ job: Job, isErr: Bool) {
        guard job.isActive else { return }
        job.lastActivity = Date()
        if isErr, line.hasPrefix("ERROR:") {
            var e = String(line.dropFirst(6)).trimmed
            if let r = e.range(of: #"^\[[^\]]+\] [^:]+: "#, options: .regularExpression) { e.removeSubrange(r) }
            job.errorLine = e
        }
        if line.hasPrefix("PROG|") {
            let p = line.split(separator: "|", omittingEmptySubsequences: false).map { String($0).trimmed }
            guard p.count >= 4 else { return }
            job.sawProgress = true
            job.state = .running
            if let v = Double(p[1].replacingOccurrences(of: "%", with: "")) { job.progress = v / 100 }
            var parts: [String] = []
            if !["NA", "N/A", "Unknown"].contains(p[2]) && !p[2].isEmpty { parts.append(p[2]) }
            if !["NA", "N/A", "Unknown"].contains(p[3]) && !p[3].isEmpty { parts.append(L("נותרו \(p[3])", "\(p[3]) left")) }
            job.detail = parts.isEmpty ? L("מוריד…", "Downloading…") : parts.joined(separator: " · ")
            if job.info.isLive { job.detail = L("מקליט שידור חי…", "Recording live stream…"); job.progress = nil }
        } else if line.hasPrefix("POST|") {
            let name = String(line.dropFirst(5)).trimmed
            job.lastPP = name
            switch name {
            case "Merger": job.detail = L("ממזג וידאו ואודיו…", "Merging video and audio…")
            case "VideoConvertor": job.detail = L("ממיר ל-H.264 (זה לוקח זמן)…", "Converting to H.264 (this takes a while)…")
            case "ExtractAudio": job.detail = L("ממיר ל-MP3…", "Converting to MP3…")
            case "FFmpegSubtitlesConvertor", "SubtitlesConvertor": job.detail = L("ממיר כתוביות…", "Converting subtitles…")
            case "MoveFiles", "MoveFilesAfterDownload": return
            default: job.detail = L("מעבד…", "Processing…")
            }
            job.state = .processing
            job.progress = nil
        } else if line.hasPrefix("SEL|") {
            checkSelectedQuality(line, job)
        } else if line.hasPrefix("BASE|") {
            job.basePath = String(line.dropFirst(5))
            // A file with this exact name is already there. yt-dlp would skip it or overwrite it without asking,
            // depending on the case; stop here and decide ourselves, before anything is touched.
            if !job.fix.forceOverwrite, job.qualityAbort == nil, job.existingFile == nil,
               let target = finalPath(job), FileManager.default.fileExists(atPath: target) {
                job.existingFile = target
                job.process?.interrupt()
            }
        } else if line.hasPrefix("FINAL|") {
            job.output = String(line.dropFirst(6))
        } else if isErr, !line.contains("Unknown codec") {
            job.note(line)
        }
    }

    /// yt-dlp tells us what it is about to download. If YouTube handed out far less than the video has,
    /// stop right here (before wasting the download) and try to get the real thing.
    private func checkSelectedQuality(_ line: String, _ job: Job) {
        let p = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard p.count == 4, job.opts.kind == .video, !job.opts.overridesFormat, let h = Int(p[1]), h > 0 else { return }
        let w = Int(p[2]) ?? 0
        let sel = w > 0 ? min(w, h) : h
        job.selectedRes = sel
        if sel > (job.fix.bestRes ?? 0) { job.fix.bestRes = sel; job.fix.bestStep = job.fix.extractStep }
        guard !job.fix.acceptLow, job.qualityAbort == nil else { return }
        let codecs = ((try? JSONSerialization.jsonObject(with: Data(p[3].utf8))) as? [Any] ?? []).compactMap { $0 as? String }
        let videoFormats = codecs.filter { $0 != "none" }.count
        let cap = job.opts.maxHeight == 0 ? Int.max : job.opts.maxHeight
        var want = job.expectedRes
        var certain = want != nil
        // No baseline (playlist entry) or the baseline itself was crippled: one lonely 360p stream is the tell-tale.
        if isYouTube(job.info.url), videoFormats <= 2, sel <= 360, cap > 360, (want ?? 0) <= 360 {
            want = min(cap, 720)
            certain = false
        }
        if let want, sel < want - 16 {
            job.qualityAbort = QualityGap(got: sel, want: want, certain: certain)
            job.note("quality check: about to get \(sel)p, expected \(want)p → stopping to try another route")
            job.process?.interrupt()
        }
    }

    /// Things that would make the download fail no matter what; cheaper to find out before starting.
    private func preflight(_ job: Job) -> String? {
        let fm = FileManager.default
        var dir = job.outDir ?? outputDir
        if let f = job.folder { dir += "/" + f }
        do { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        catch { job.needsFolder = true; return folderMessage() }
        let test = dir + "/.ytd-write-test-\(UUID().uuidString)"
        guard fm.createFile(atPath: test, contents: Data("x".utf8)) else { job.needsFolder = true; return folderMessage() }
        try? fm.removeItem(atPath: test)
        if let free = try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < 300_000_000 {
            let s = fileSize(free)
            return L("נשארו רק \(s) פנויים בדיסק. פנה מקום ונסה שוב.", "Only \(s) free on the disk. Free up space and try again.")
        }
        return nil
    }

    private func folderMessage() -> String {
        let p = (outputDir as NSString).abbreviatingWithTildeInPath
        return L("אי אפשר לשמור בתיקייה \(p). בחר תיקייה אחרת, או אשר לאפליקציה גישה בהגדרות המערכת ← פרטיות ואבטחה ← קבצים ותיקיות.",
                 "Can't save to \(p). Choose another folder, or allow the app in System Settings → Privacy & Security → Files and Folders.")
    }

    /// Fills in a video's real formats (playlist entries and restored downloads start without them).
    private func loadFormats(_ job: Job) async {
        let res = await fetchJSON(job.info.url, useCookies: cookiesActive(job), clientStep: job.fix.extractStep == 1 ? 1 : 0, track: false)
        guard let obj = res.obj, (obj["_type"] as? String) != "playlist" else { return }
        let full = VideoInfo(json: obj, url: job.info.url)
        job.info = full
        job.opts.maxH264 = full.maxH264
        job.opts.videoMax = full.maxHeight
    }

    private func expectedDuration(_ job: Job) -> Double? {
        let d = job.info.duration
        guard let r = job.range else { return d }
        let end = min(r.1 ?? .infinity, d ?? .infinity)
        guard end.isFinite else { return nil }
        return max(0, end - r.0)
    }

    /// The name the finished file will have.
    private func finalPath(_ job: Job) -> String? {
        guard let base = job.basePath else { return nil }
        return (base as NSString).deletingPathExtension + "." + (job.opts.kind == .audio ? job.opts.audioFormat.rawValue : "mp4")
    }

    /// Where the finished file should be when yt-dlp stopped before reporting it.
    private func guessOutput(_ job: Job) -> String? {
        guard let p = finalPath(job) else { return nil }
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    /// Don't trust the exit code: open the file and see that it is what was asked for.
    private func validate(_ job: Job, existed: Bool) async -> Verdict {
        guard let out = job.output ?? guessOutput(job), FileManager.default.fileExists(atPath: out) else { return .missing }
        job.output = out
        let size = ((try? FileManager.default.attributesOfItem(atPath: out))?[.size] as? NSNumber)?.int64Value ?? 0
        if size < 2048 { return .corrupt }
        guard Tools.find("ffprobe") != nil else { return .ok }
        guard let p = await probeMedia(out) else { return .corrupt }
        // a file with this exact name was already there: is it really this video?
        if existed, let src = p.source, let id = job.info.id, !id.isEmpty, !src.contains(id) { return .otherVideo }
        if job.opts.overridesFormat {
            if !p.hasVideo && !p.hasAudio { return .corrupt }     // the user picked the streams; any real media is fine
        } else if job.opts.kind == .video {
            if !p.hasVideo && job.info.maxHeight != nil { return .noVideo }
            if !p.hasAudio && job.info.hasAudio == true { return .noAudio }
        } else if !p.hasAudio {
            return .corrupt
        }
        var want = expectedDuration(job)
        if ProcessInfo.processInfo.environment["YTD_FAULT"] == "truncated", job.fix.validationTries == 0, let w = want { want = w + 60 }
        if !job.info.isLive, !job.opts.changesLength, let want, let got = p.duration, got < want - max(2.5, want * 0.02) {
            return .truncated(got: got, want: want)
        }
        return .ok
    }

    /// Kills a download that has stopped making any progress (no output and no file growing).
    private func startWatchdog(_ job: Job) -> Task<Void, Never> {
        let limit = Double(ProcessInfo.processInfo.environment["YTD_STALL_SECS"] ?? "") ?? 240
        return Task {
            var lastSize: Int64 = -2
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(min(20, limit / 3) * 1_000_000_000))
                guard !Task.isCancelled, let p = job.process, p.isRunning else { continue }
                let size = partialSize(job)
                if size != lastSize { lastSize = size; job.lastActivity = Date() }
                if Date().timeIntervalSince(job.lastActivity) > limit {
                    job.stalled = true
                    job.note("watchdog: nothing happened for \(Int(limit))s → restarting")
                    p.interrupt()
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if p.isRunning { killTree(p) }
                    return
                }
            }
        }
    }

    /// Files belonging to this download that are still being written.
    private func workFiles(_ job: Job) -> [URL] {
        guard let base = job.basePath else { return [] }
        let u = URL(fileURLWithPath: base)
        let stem = u.deletingPathExtension().lastPathComponent
        let items = (try? FileManager.default.contentsOfDirectory(at: u.deletingLastPathComponent(),
                                                                  includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix(stem) }
    }

    private func partialSize(_ job: Job) -> Int64 {
        guard job.basePath != nil else { return -1 }
        return workFiles(job).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Removes half-written pieces after the user cancels (finished files are never touched).
    private func cleanPartials(_ job: Job) {
        guard let base = job.basePath else { return }
        let stem = URL(fileURLWithPath: base).deletingPathExtension().lastPathComponent
        for f in workFiles(job) {
            let rest = String(f.lastPathComponent.dropFirst(stem.count))
            let partial = rest.hasSuffix(".part") || rest.hasSuffix(".ytdl") || rest.contains(".part-Frag")
                || rest.range(of: #"^\.f[0-9]+\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil
                || rest.range(of: #"^\.temp\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil
            // a cover image fetched only to be embedded (the user didn't ask to keep it)
            let strayCover = !job.opts.thumb && [".webp", ".jpg", ".png"].contains(rest)
            if partial || strayCover { try? FileManager.default.removeItem(at: f) }
        }
    }

    /// Waits with a visible countdown. false = the user cancelled meanwhile.
    private func pause(_ job: Job, _ seconds: Double, _ text: (Int) -> String) async -> Bool {
        var left = Int(seconds)
        while left > 0 {
            if job.cancelRequested { return false }
            job.detail = text(left)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            left -= 1
        }
        return !job.cancelRequested
    }

    private func waitForNetwork(_ job: Job) async -> Bool {
        while !Net.shared.online {
            if job.cancelRequested { return false }
            job.detail = L("אין חיבור לאינטרנט. ההורדה תמשיך לבד כשהחיבור יחזור.",
                           "No internet connection. The download continues by itself once it's back.")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return !job.cancelRequested
    }

    /// Updating yt-dlp fixes most "YouTube changed something" failures, but not more than once in ten minutes.
    private func throttledUpdate() async {
        guard ProcessInfo.processInfo.environment["YTD_NOUPDATE"] == nil,
              Date().timeIntervalSince(lastForcedUpdate) > 600 else { return }
        lastForcedUpdate = Date()
        await update(force: true)
    }

    /// Next thing to try when yt-dlp couldn't get the video out of the site. false = nothing left.
    private func applyExtractionRemedy(_ job: Job) async -> Bool {
        if !job.fix.updated {
            job.fix.updated = true
            job.detail = L("נכשל. בודק אם יש עדכון ל-yt-dlp ומנסה שוב…", "Failed. Checking for a yt-dlp update and retrying…")
            await throttledUpdate()
            return true
        }
        while job.fix.extractStep < 3 {
            job.fix.extractStep += 1
            // the client routes only exist on YouTube; IPv4 (step 2) can help anywhere
            if isYouTube(job.info.url) || job.fix.extractStep == 2 {
                job.detail = L("מנסה דרך אחרת (\(job.fix.extractStep) מתוך 3)…", "Trying another route (\(job.fix.extractStep) of 3)…")
                return true
            }
        }
        return false
    }

    /// Next thing to try when YouTube offered less quality than the video has. false = nothing left.
    private func applyQualityRemedy(_ job: Job, _ gap: QualityGap) async -> Bool {
        job.detail = L("יוטיוב הציע רק \(gap.got)p. מנסה לקבל איכות מלאה…", "YouTube offered only \(gap.got)p. Trying to get full quality…")
        if !job.fix.updated {
            job.fix.updated = true
            await throttledUpdate()
            return true
        }
        if job.fix.extractStep < 2 {
            job.fix.extractStep += 1
            return true
        }
        return false
    }

    private func fail(_ job: Job, _ message: String) {
        job.state = .failed
        job.progress = nil
        job.detail = message
        job.note("FAILED: \(message)")
        lastFailure = Date()
        checkAfterFailure()
        saveHistory()
        debugReport(job)
        notify(L("ההורדה נכשלה", "Download failed"), job.info.title)
    }

    private func markCancelled(_ job: Job) {
        job.state = .cancelled
        job.progress = nil
        job.detail = L("בוטל", "Cancelled")
        saveHistory()
        debugReport(job)
    }

    private func debugReport(_ job: Job) {
        guard ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] != nil else { return }
        let text = "RESULT|\(job.state)|\(job.detail)|\(job.output ?? "-")|warning=\(job.warning)\n" + job.log.map { "  LOG " + $0 }.joined(separator: "\n") + "\n"
        FileHandle.standardError.write(text.data(using: .utf8)!)
    }

    /// Everything needed to understand a failure, for pasting into a message.
    func copyDetails(_ job: Job) {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let head = ["YTD · yt-dlp \(version) · macOS \(os)", "URL: \(job.info.url)",
                    "Options: \(job.subtitle)", "Status: \(job.detail)", ""]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((head + job.log).joined(separator: "\n"), forType: .string)
        lastPasteboardChange = NSPasteboard.general.changeCount
    }

    private func run(_ job: Job) async {
        job.state = .running
        job.ffDone = false
        job.errorLine = ""
        job.progress = nil
        job.warning = false
        job.alreadyExisted = false
        job.needsCookies = false
        job.needsFolder = false
        job.fileMissing = false
        job.qualityUncertain = false
        job.detail = updating ? L("ממתין לעדכון yt-dlp…", "Waiting for yt-dlp update…") : L("מתחבר…", "Connecting…")
        job.note("=== \(job.info.url) | \(job.subtitle)")
        await waitForUpdate()

        if let problem = preflight(job) { fail(job, problem); return }

        // Playlist entries don't know their formats; look them up when the choice depends on it
        if job.info.formatsUnknown, job.opts.kind == .video, job.opts.codec == .h264,
           job.opts.maxHeight == 0 || job.opts.maxHeight > 1080 {
            job.detail = L("בודק אילו איכויות זמינות…", "Checking available qualities…")
            await loadFormats(job)
        }

        let fault = ProcessInfo.processInfo.environment["YTD_FAULT"]
        var attempt = 0
        var lastError = ""
        while true {
            if job.cancelRequested { markCancelled(job); return }
            guard let yt = Tools.find("yt-dlp") else { fail(job, L("yt-dlp לא מותקן", "yt-dlp is not installed")); return }
            attempt += 1
            if attempt > 14 { fail(job, friendlyError(lastError)); return }      // never loop forever

            job.state = .running
            job.progress = nil
            if attempt == 1 { job.detail = L("מתחבר…", "Connecting…") }
            job.basePath = nil
            job.output = nil
            job.sawProgress = false
            job.stalled = false
            job.lastPP = nil
            job.qualityAbort = nil
            job.existingFile = nil
            job.lastActivity = Date()
            job.note("--- attempt \(attempt): \(job.fix.describe)")

            let stallTest = attempt == 1 && fault == "stall"
            // the signed-in account: a private file for this one run, gone as soon as yt-dlp exits
            var cookies: (args: [String], file: URL?, error: String?) = ([], nil, nil)
            if cookiesActive(job) {
                cookies = await cookieArgs()
                if let e = cookies.error {
                    job.note("browser account not readable: \(e) → continuing without it")
                    job.fix.noCookies = true
                }
            }
            let watchdog = startWatchdog(job)
            let r = await runProcess(stallTest ? "/bin/sleep" : yt, stallTest ? ["600"] : buildArgs(job, attempt: attempt, cookies: cookies.args),
                                     started: { p in DispatchQueue.main.async { job.process = p } },
                                     onLine: { line, isErr in
                                         DispatchQueue.main.async { AppModel.shared?.handle(line, job, isErr: isErr) }
                                     })
            watchdog.cancel()
            job.process = nil
            if let f = cookies.file { try? FileManager.default.removeItem(at: f) }
            let err = r.err.split(separator: "\n")
                .filter { !$0.hasPrefix("POST|") && !$0.contains("Unknown codec") }.joined(separator: "\n")
            if !err.isEmpty { lastError = err }
            job.note("exit code \(r.status)")
            // a mistake in the advanced parameters won't fix itself by retrying: say which one
            if r.status != 0, !(job.opts.extra ?? []).isEmpty,
               let bad = err.split(separator: "\n").first(where: { $0.contains("yt-dlp: error:") || $0.contains("Unsafe conversion")
                                                                    || $0.contains("Invalid format specification") || $0.contains("Requested format is not available") }) {
                fail(job, L("yt-dlp לא קיבל את הפרמטרים המתקדמים: \(bad)", "yt-dlp rejected the advanced parameters: \(bad)"))
                return
            }

            if job.cancelRequested {
                // stopping a live recording keeps what was recorded so far
                if job.info.isLive, await validate(job, existed: false) == .ok {
                    finish(job, note: L("ההקלטה נשמרה", "Recording saved"))
                    return
                }
                if job.cancelledByUser { cleanPartials(job) }
                markCancelled(job)
                return
            }

            // We stopped it ourselves because a file with this name already exists: look at what it is
            if job.qualityAbort == nil, let existing = job.existingFile {
                job.existingFile = nil
                job.output = existing
                switch await validate(job, existed: true) {
                case .ok:
                    job.alreadyExisted = true
                    finish(job, note: L("הקובץ כבר היה קיים", "File already existed"))
                    return
                case .otherVideo:
                    // same name, different video → keep both
                    job.dupCount += 1
                    job.nameSuffix = " (\(job.dupCount + 1))"
                    job.note("a different video already uses this file name → saving as\(job.nameSuffix)")
                    job.output = nil
                    continue
                default:
                    // a broken or partial leftover from an earlier try → replace it
                    job.note("the existing file is incomplete or damaged → replacing it")
                    job.fix.forceOverwrite = true
                    job.output = nil
                    continue
                }
            }

            // We stopped it ourselves because YouTube offered too little: try to get the real quality
            if let gap = job.qualityAbort {
                job.qualityAbort = nil
                cleanPartials(job)
                if await applyQualityRemedy(job, gap) { continue }
                // nothing gave more → take the best there was, and say so
                job.fix.acceptLow = true
                job.qualityUncertain = !gap.certain
                if let best = job.fix.bestStep { job.fix.extractStep = best }
                continue
            }

            let failure: Failure? = job.stalled ? .network : (r.status == 0 ? nil : classify(err, lastPP: job.lastPP))
            let existed = false      // an existing file was already dealt with above, before anything was downloaded

            // Judge by the file, not only by the exit code: yt-dlp can report an error after the video itself is
            // safely on disk (a subtitle or cover failed), and can report success for a broken file.
            if failure == nil || (job.output != nil && failure != .convert) {
                switch await validate(job, existed: existed) {
                case .ok:
                    if failure == nil {
                        job.alreadyExisted = existed
                        let (note, warn) = successNote(job, existed: existed)
                        finish(job, note: note, warning: warn)
                    } else {
                        finish(job, note: L("הסרטון ירד, אבל חלק מהתוספות נכשלו", "The video was saved, but some extras failed"), warning: true)
                    }
                    return
                case .otherVideo:
                    // same name, different video → keep both
                    job.dupCount += 1
                    job.nameSuffix = " (\(job.dupCount + 1))"
                    job.note("a different video already uses this file name → saving as\(job.nameSuffix)")
                    continue
                case .truncated(let got, let want):
                    job.note("file is short: \(formatTime(got)) of \(formatTime(want))")
                    if let last = job.fix.lastDuration, abs(last - got) < 1.5 {
                        // the same length twice: this is simply how long the video is
                        let (note, warn) = successNote(job, existed: false)
                        finish(job, note: note, warning: warn)
                        return
                    }
                    job.fix.lastDuration = got
                    if job.fix.validationTries < 2 {
                        job.fix.validationTries += 1
                        job.fix.forceOverwrite = true
                        job.detail = L("הקובץ ירד חלקי (\(formatTime(got)) מתוך \(formatTime(want))). מוריד שוב…",
                                       "The file came out short (\(formatTime(got)) of \(formatTime(want))). Downloading again…")
                        continue
                    }
                    fail(job, L("הקובץ ירד חלקי: \(formatTime(got)) מתוך \(formatTime(want))", "The file is incomplete: \(formatTime(got)) of \(formatTime(want))"))
                    return
                case .corrupt, .noVideo:
                    job.note("downloaded file is unreadable or has no picture")
                    if job.fix.validationTries < 2 {
                        job.fix.validationTries += 1
                        job.fix.forceOverwrite = true
                        job.detail = L("הקובץ שירד פגום. מוריד שוב…", "The downloaded file is damaged. Downloading again…")
                        continue
                    }
                    fail(job, L("הקובץ שירד פגום", "The downloaded file is damaged"))
                    return
                case .noAudio:
                    job.note("downloaded file has no sound")
                    if job.fix.validationTries < 1 {
                        job.fix.validationTries += 1
                        job.fix.forceOverwrite = true
                        job.detail = L("הקובץ ירד בלי אודיו. מוריד שוב…", "The file came without sound. Downloading again…")
                        continue
                    }
                    finish(job, note: L("ירד בלי אודיו", "Saved without sound"), warning: true)
                    return
                case .missing:
                    if failure == nil { lastError = "yt-dlp finished without producing a file" }
                }
            }

            job.progress = nil
            let f = failure ?? .extraction
            job.note("problem: \(f)")
            switch f {
            case .unavailable:
                fail(job, friendlyError(lastError, f))
                return
            case .diskFull:
                fail(job, friendlyError(lastError, f))
                return
            case .folder:
                job.needsFolder = true
                fail(job, folderMessage())
                return
            case .nameTooLong:
                if !job.fix.shortName { job.fix.shortName = true; continue }
                fail(job, friendlyError(lastError, f))
                return
            case .auth:
                if cookiesActive(job) {
                    let b = browsers.first { $0.id == cookiesBrowser }?.name ?? cookiesBrowser
                    fail(job, L("החשבון שמחובר ב-\(b) לא נותן גישה לסרטון הזה", "The account signed in to \(b) doesn't have access to this video"))
                } else {
                    job.needsCookies = true
                    let why = cookieProblem.map { L(" (החשבון לא נקרא: \($0))", " (the account couldn't be read: \($0))") } ?? ""
                    fail(job, L("הסרטון דורש התחברות ליוטיוב", "This video requires signing in to YouTube") + why)
                }
                return
            case .convert:
                if !job.fix.softwareEncode {
                    job.fix.softwareEncode = true
                    job.detail = L("ההמרה המהירה נכשלה. מנסה המרה רגילה (איטית יותר)…", "Fast conversion failed. Trying the regular (slower) one…")
                    continue
                }
                // both encoders failed → better the original than nothing
                if let base = job.basePath {
                    let mkv = (base as NSString).deletingPathExtension + ".mkv"
                    if FileManager.default.fileExists(atPath: mkv) {
                        job.output = mkv
                        finish(job, note: L("ההמרה ל-H.264 נכשלה. הקובץ נשמר בקודק המקורי (MKV).", "Converting to H.264 failed. Saved in the original codec (MKV)."), warning: true)
                        return
                    }
                }
                fail(job, friendlyError(lastError, f))
                return
            case .postprocess:
                if !job.fix.cleanRetry { job.fix.cleanRetry = true; job.fix.forceOverwrite = true; continue }
                fail(job, friendlyError(lastError, f))
                return
            case .offline, .network:
                if !(await waitForNetwork(job)) { markCancelled(job); return }
                job.fix.networkTries += 1
                let waits: [Double] = [3, 8, 20, 40]
                if job.fix.networkTries <= waits.count {
                    let ok = await pause(job, waits[job.fix.networkTries - 1]) { s in
                        L("החיבור נפל. ממשיך מאותה נקודה בעוד \(s) שניות…", "Connection dropped. Resuming in \(s)s…")
                    }
                    if !ok { markCancelled(job); return }
                    continue
                }
                if job.fix.extractStep < 2 { job.fix.extractStep = 2; continue }      // last idea: IPv4 only
                fail(job, friendlyError(lastError, f))
                return
            case .rateLimited:
                job.fix.rateTries += 1
                let waits: [Double] = [20, 60, 120]
                if job.fix.rateTries <= waits.count {
                    let ok = await pause(job, waits[job.fix.rateTries - 1]) { s in
                        L("יוטיוב מגביל זמנית את ההורדות. מנסה שוב בעוד \(s) שניות…", "YouTube is limiting downloads for now. Retrying in \(s)s…")
                    }
                    if !ok { markCancelled(job); return }
                    continue
                }
                fallthrough
            case .cookies, .embed, .botCheck, .extraction:
                if f == .cookies, cookiesActive(job) {
                    // the browser account can't be read → most videos don't need it
                    job.fix.noCookies = true
                    continue
                }
                if f == .embed, !job.fix.noEmbed {
                    job.fix.noEmbed = true
                    job.detail = L("מסיים בלי תמונת עטיפה…", "Finishing without cover art…")
                    continue
                }
                if await applyExtractionRemedy(job) { continue }
                if (f == .botCheck || f == .rateLimited) && !cookiesActive(job) {
                    job.needsCookies = true
                    fail(job, L("יוטיוב חוסם כרגע הורדות בלי התחברות. התחבר דרך הדפדפן ונסה שוב.", "YouTube is blocking downloads without a sign-in right now. Sign in through your browser and retry."))
                    return
                }
                fail(job, friendlyError(lastError, f))
                return
            }
        }
    }

    /// The closing line of a successful download: plain "done", or what had to be given up to get there.
    private func successNote(_ job: Job, existed: Bool) -> (String?, Bool) {
        if job.fix.acceptLow, let got = job.selectedRes {
            return (job.qualityUncertain
                    ? L("ירד ב-\(got)p. ייתכן שזו האיכות המרבית של הסרטון, וייתכן שיוטיוב מגביל כרגע.", "Saved at \(got)p. That may be the video's top quality, or YouTube may be limiting right now.")
                    : L("ירד רק ב-\(got)p. יוטיוב לא נותן כרגע את האיכות המלאה. נסה שוב מאוחר יותר.", "Only \(got)p. YouTube isn't giving full quality right now. Try again later."), true)
        }
        if existed { return (L("הקובץ כבר היה קיים", "File already existed"), false) }
        if job.fix.noEmbed && job.opts.embed { return (L("הושלם, בלי תמונת עטיפה", "Done, without cover art"), false) }
        if job.fix.noCookies && !cookiesBrowser.isEmpty {
            return (L("הושלם. לא הצלחתי לקרוא את החשבון מהדפדפן, אז ירד בלעדיו.", "Done. Couldn't read the browser account, so it was downloaded without it."), false)
        }
        return (nil, false)
    }

    private func finish(_ job: Job, note: String?, warning: Bool = false) {
        // the advanced ffmpeg step runs on the finished file first
        if let step = job.opts.ffmpeg, !job.ffDone, !job.alreadyExisted, let input = job.output {
            job.ffDone = true
            job.state = .processing
            Task {
                let (n, w) = await runFFmpeg(job, step, input)
                finish(job, note: n ?? note, warning: w || warning)
            }
            return
        }
        job.state = .done
        job.progress = 1
        job.warning = warning
        var size = ""
        if let out = job.output,
           let bytes = (try? FileManager.default.attributesOfItem(atPath: out))?[.size] as? NSNumber {
            size = fileSize(bytes.int64Value)
        }
        job.detail = [note ?? L("הושלם", "Done"), size].filter { !$0.isEmpty }.joined(separator: " · ")
        job.date = Date()
        cleanPartials(job)      // nothing half-made stays next to the finished file
        job.note("DONE: \(job.detail)")
        saveHistory()
        debugReport(job)
        notify(L("ההורדה הושלמה", "Download complete"), job.info.title)
    }

    /// Runs the ffmpeg step. Returns a note to show and whether it's a warning; the original stays if anything fails.
    private func runFFmpeg(_ job: Job, _ step: FFStep, _ input: String) async -> (String?, Bool) {
        guard let ff = Tools.find("ffmpeg") else { return (L("ffmpeg לא נמצא. נשמר הקובץ המקורי.", "ffmpeg not found. The original file was kept."), true) }
        let base = (input as NSString).deletingPathExtension
        let ext = step.ext.isEmpty ? (input as NSString).pathExtension : step.ext
        var out = "\(base) [\(step.tag)].\(ext)"
        var n = 2
        while FileManager.default.fileExists(atPath: out) { out = "\(base) [\(step.tag)] (\(n)).\(ext)"; n += 1 }
        let duration = (await probeMedia(input))?.duration ?? expectedDuration(job)
        job.detail = L("מעבד עם ffmpeg…", "Processing with ffmpeg…")
        job.progress = nil
        job.note("ffmpeg: " + shellJoin(step.args) + " → " + out)
        var lastErr = ""
        let r = await runProcess(ff, ["-hide_banner", "-nostdin", "-y", "-i", input] + step.args + ["-progress", "pipe:1", "-nostats", out],
                                 started: { p in DispatchQueue.main.async { job.process = p } },
                                 onLine: { line, isErr in
                                     if isErr { if !line.trimmed.isEmpty { lastErr = line }; return }
                                     guard line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)), let d = duration, d > 0 else { return }
                                     DispatchQueue.main.async {
                                         job.progress = min(1, us / 1_000_000 / d)
                                         job.detail = L("מעבד עם ffmpeg · \(Int(min(1, us / 1_000_000 / d) * 100))%", "Processing with ffmpeg · \(Int(min(1, us / 1_000_000 / d) * 100))%")
                                     }
                                 })
        job.process = nil
        let size = ((try? FileManager.default.attributesOfItem(atPath: out))?[.size] as? NSNumber)?.int64Value ?? 0
        if job.cancelRequested || r.status != 0 || size < 512 {
            try? FileManager.default.removeItem(atPath: out)
            job.note("ffmpeg failed (\(r.status)): \(lastErr)")
            if job.cancelRequested {
                job.cancelRequested = false
                return (L("העיבוד בוטל. נשמר הקובץ המקורי.", "Processing cancelled. The original file was kept."), true)
            }
            return (L("העיבוד ב-ffmpeg נכשל, נשמר הקובץ המקורי: \(lastErr)", "ffmpeg processing failed, the original file was kept: \(lastErr)"), true)
        }
        if !step.keepOriginal {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: input), resultingItemURL: nil)
        }
        job.output = out
        return (nil, false)
    }

    // MARK: helpers

    func reveal(_ job: Job) {
        if let out = job.output, FileManager.default.fileExists(atPath: out) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: out)])
        } else {
            if job.state == .done { job.detail = L("הקובץ לא נמצא. הוא הועבר או נמחק.", "File not found. It was moved or deleted."); job.fileMissing = true }
            openOutputFolder()
        }
    }

    func openFile(_ job: Job) {
        guard job.state == .done else { return }
        if let out = job.output, FileManager.default.fileExists(atPath: out) {
            NSWorkspace.shared.open(URL(fileURLWithPath: out))
        } else {
            job.detail = L("הקובץ לא נמצא. הוא הועבר או נמחק.", "File not found. It was moved or deleted.")
            job.fileMissing = true
            NSSound.beep()
        }
    }

    func openOutputFolder() {
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: outputDir))
    }

    static let defaultFolder = NSHomeDirectory() + "/Downloads/YTD"

    private var folderNoticeDone = false

    /// The first download: say where files go, and offer another folder right there.
    /// true = the notice is up; the download starts once it's answered.
    private func firstDownloadFolderNotice() -> Bool {
        let env = ProcessInfo.processInfo.environment
        if env["YTD_SNAPSHOT"] != nil && env["YTD_FOLDERNOTICE"] == nil { return false }    // test runs never stop for it
        guard !folderNoticeDone, !UserDefaults.standard.bool(forKey: "folderNoticeShown"),
              let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil && $0.frame.height > 200 })
        else { return false }
        folderNoticeDone = true
        save("folderNoticeShown", true)
        let alert = NSAlert()
        let path = (outputDir as NSString).abbreviatingWithTildeInPath
        if outputDir == AppModel.defaultFolder {
            alert.messageText = L("ההורדות נשמרות בתיקייה YTD שבתוך \"הורדות\"", "Downloads are saved in a YTD folder inside Downloads")
        } else {
            alert.messageText = L("ההורדות נשמרות ב-\u{2066}\(path)\u{2069}", "Downloads are saved in \(path)")
        }
        alert.informativeText = L("אפשר לבחור תיקייה אחרת עכשיו, או בכל זמן בהגדרות.", "You can choose another folder now, or anytime in Settings.")
        alert.addButton(withTitle: L("המשך", "Continue"))
        alert.addButton(withTitle: L("בחר תיקייה אחרת…", "Choose another folder…"))
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard let m = AppModel.shared else { return }
                if response == .alertSecondButtonReturn { m.chooseOutputFolder() }
                m.startDownload()
            }
        }
        return true
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: outputDir)
        panel.prompt = L("בחר", "Choose")
        if panel.runModal() == .OK, let u = panel.url { outputDir = u.path }
    }

    private func updateBadge() {
        let n = jobs.filter { $0.isActive || $0.state == .queued }.count
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        if n > 0 { startDockAnimation() }
    }

    // The Dock icon's arrow fills with the overall progress while downloads run.
    private var dockTimer: Timer?
    private var dockFill: Double = 0
    private var dockPhase: CGFloat = 0

    private func startDockAnimation() {
        guard dockTimer == nil else { return }
        dockFill = 0
        dockTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared?.dockTick() }
        }
        RunLoop.main.add(dockTimer!, forMode: .common)
    }

    private func dockTick() {
        let active = jobs.filter { $0.isActive || $0.state == .queued }
        guard !active.isEmpty else {
            dockTimer?.invalidate(); dockTimer = nil
            NSApp.applicationIconImage = nil          // back to the icon in the bundle
            return
        }
        // the average of what's known; nothing known yet (fetching, converting, live) → the running light
        let known = active.filter { $0.state == .running }.compactMap(\.progress)
        if known.isEmpty {
            dockPhase = (dockPhase + 1.0 / 22).truncatingRemainder(dividingBy: 1)
            NSApp.applicationIconImage = dockIcon(fill: nil, phase: dockPhase)
        } else {
            let target = known.reduce(0, +) / Double(known.count)
            dockFill += (target - dockFill) * 0.18     // glide toward it instead of jumping
            NSApp.applicationIconImage = dockIcon(fill: dockFill, phase: 0)
        }
    }

    private func notify(_ title: String, _ body: String) {
        if soundOn { NSSound(named: soundName)?.play() }
        guard !NSApp.isActive else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        NSApp.requestUserAttention(.informationalRequest)
    }
}

// MARK: - DaVinci bridge

/// The DaVinci Resolve panel hands downloads to YTD through files: it writes a request to
/// `bridge/jobs/<id>.json`, YTD downloads it like any other job and keeps `bridge/status/<id>.json` current.
/// The panel then imports the finished file into the Resolve project.
enum Bridge {
    static var dir: String {
        ProcessInfo.processInfo.environment["YTD_BRIDGEDIR"]                     // test hook
            ?? NSHomeDirectory() + "/Library/Application Support/YTD/bridge"
    }
    static var jobsDir: String { dir + "/jobs" }
    static var statusDir: String { dir + "/status" }
    /// Test copies stay away from the real bridge unless given their own folder.
    static var enabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["YTD_SNAPSHOT"] == nil || env["YTD_BRIDGEDIR"] != nil
    }
}

struct BridgeRequest: Decodable {
    let id: String
    let url: String
    let kind: String?          // "video" | "audio"
    let maxHeight: Int?        // 0 = best
    let codec: String?         // h264 | vp9 | av1
    let audioFormat: String?   // m4a | mp3
    let outDir: String
    let start: Double?         // a part of the video, in seconds
    let end: Double?
    let handles: Double?       // extra seconds kept on both sides of the part
    let subs: String?          // nil/"off" | "creator" (only the creator's) | "auto" (also automatic ones)
    let cancel: Bool?
    let target: String?        // with cancel: the request to stop
}

extension AppModel {
    func startBridge() {
        guard Bridge.enabled, bridgeTimer == nil else { return }
        try? FileManager.default.createDirectory(atPath: Bridge.jobsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: Bridge.statusDir, withIntermediateDirectories: true)
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared?.bridgeTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        bridgeTimer = t
    }

    func bridgeTick() {
        let fm = FileManager.default
        if let names = try? fm.contentsOfDirectory(atPath: Bridge.jobsDir) {
            for n in names.sorted() where n.hasSuffix(".json") {
                let p = Bridge.jobsDir + "/" + n
                guard let d = fm.contents(atPath: p) else { continue }
                try? fm.removeItem(atPath: p)
                guard let r = try? JSONDecoder().decode(BridgeRequest.self, from: d),
                      !r.id.isEmpty, r.id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { continue }
                if r.cancel == true {
                    let target = r.target ?? r.id
                    if let j = jobs.first(where: { $0.bridgeID == target }) { cancel(j) } else { bridgeCancelled.insert(target) }
                } else {
                    takeBridgeRequest(r)
                }
            }
        }
        for j in jobs where j.bridgeID != nil { writeBridgeStatus(j) }
    }

    private func takeBridgeRequest(_ r: BridgeRequest) {
        writeBridge(r.id, ["id": r.id, "state": "fetching", "url": r.url,
                           "detail": L("קורא את פרטי הסרטון…", "Reading the video's details…")])
        Task {
            let (found, problem) = await bridgeFetch(r.url)
            if bridgeCancelled.remove(r.id) != nil {        // cancelled while the details were being read
                writeBridge(r.id, ["id": r.id, "state": "cancelled", "url": r.url, "detail": L("בוטל", "Cancelled")])
                return
            }
            guard let info = found else {
                writeBridge(r.id, ["id": r.id, "state": "failed", "url": r.url, "detail": problem])
                return
            }
            var o = DownloadOptions(kind: r.kind == "audio" ? .audio : .video, maxHeight: r.maxHeight ?? 0,
                                    codec: VideoCodec(rawValue: r.codec ?? "") ?? .h264,
                                    audioFormat: AudioFormat(rawValue: r.audioFormat ?? "") ?? .m4a,
                                    subs: r.subs == "creator" || r.subs == "auto", thumb: false, infoFile: false,
                                    maxH264: info.maxH264, videoMax: info.maxHeight)
            o.embed = embedMeta
            o.autoSubs = r.subs == "auto"
            var range: (Double, Double?)?
            if let start = r.start {
                let h = max(0, r.handles ?? 0)
                var end: Double? = r.end.map { $0 + h }
                if let d = info.duration, let e = end, e >= d - 0.5 { end = nil }    // past the end = to the end
                range = (max(0, start - h), end)
                o.exactCut = true
            }
            let job = Job(info: info, opts: o, range: range)
            job.outDir = r.outDir
            job.bridgeID = r.id
            jobs.insert(job, at: 0)
            writeBridgeStatus(job)
            saveHistory()
            pump()
        }
    }

    /// The video's details for a panel request (the main window's preview is not involved).
    private func bridgeFetch(_ u: String) async -> (VideoInfo?, String) {
        await waitForUpdate()
        var res = await fetchJSON(u, useCookies: true, clientStep: 0, track: false)
        if res.obj == nil, case .cookies = classify(res.err, lastPP: nil) {
            res = await fetchJSON(u, useCookies: false, clientStep: 0, track: false)
        }
        guard let obj = res.obj else {
            if res.timedOut { return (nil, L("האתר לא ענה. בדוק את החיבור ונסה שוב.", "The site didn't answer. Check the connection and try again.")) }
            return (nil, friendlyError(res.err, classify(res.err, lastPP: nil)))
        }
        if (obj["_type"] as? String) == "playlist" {
            return (nil, L("פלייליסטים עוד לא נתמכים בפאנל. אפשר להוריד אותם בחלון של YTD.",
                           "Playlists aren't supported in the panel yet. You can download them in the YTD window."))
        }
        var v = VideoInfo(json: obj, url: u)
        if isYouTube(u), v.looksDegraded {
            let alt = await fetchJSON(u, useCookies: true, clientStep: 1, track: false)
            if let o2 = alt.obj {
                var v2 = VideoInfo(json: o2, url: u)
                if (v2.maxHeight ?? 0) > (v.maxHeight ?? 0) { v2.clientStep = 1; v = v2 }
            }
        }
        if v.isLive || v.liveStatus == "is_upcoming" {
            return (nil, L("שידורים חיים עוד לא נתמכים בפאנל. אפשר להקליט אותם בחלון של YTD.",
                           "Live streams aren't supported in the panel yet. You can record them in the YTD window."))
        }
        return (v, "")
    }

    private func writeBridgeStatus(_ j: Job) {
        guard let id = j.bridgeID else { return }
        let state: String
        switch j.state {
        case .queued: state = "queued"
        case .running: state = "running"
        case .processing: state = "processing"
        case .done: state = "done"
        case .failed: state = "failed"
        case .cancelled: state = "cancelled"
        }
        var d: [String: Any] = ["id": id, "state": state, "detail": j.detail, "url": j.info.url,
                                "title": j.info.title, "uploader": j.info.uploader,
                                "kind": j.opts.kind == .audio ? "audio" : "video",
                                "chapters": j.info.chapters.map { ["title": $0.title, "start": $0.start, "end": $0.end] }]
        if let p = j.progress { d["progress"] = p }
        if let o = j.output { d["file"] = o }
        if let v = j.info.id { d["videoID"] = v }
        if let t = j.info.thumbnail { d["thumbnail"] = t.absoluteString }
        if let u = j.info.uploadDate { d["uploadDate"] = u }
        if let du = j.info.duration { d["duration"] = du }
        if let r = j.range {
            d["rangeStart"] = r.0
            if let e = r.1 { d["rangeEnd"] = e }
        }
        writeBridge(id, d)
    }

    private func writeBridge(_ id: String, _ d: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) else { return }
        let text = String(decoding: data, as: UTF8.self)
        if bridgeLast[id] == text { return }
        bridgeLast[id] = text
        try? FileManager.default.createDirectory(atPath: Bridge.statusDir, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: Bridge.statusDir + "/" + id + ".json"), options: .atomic)
    }
}

// MARK: - DaVinci Resolve panel (install)

/// The panel's files ship inside YTD (Resources/DaVinciPlugin). Resolve only loads plugins from its own
/// plugin folder (a system folder; it ignores links), so installing creates our folder there once, owned
/// by the user — the only step that needs the admin password. After that YTD writes the files itself, and
/// every YTD update refreshes the panel without asking again.
enum ResolvePlugin {
    static let id = "com.eliyahillel.ytd"
    static let resolveRoot = "/Library/Application Support/Blackmagic Design/DaVinci Resolve"
    static var systemDir: String { resolveRoot + "/Workflow Integration Plugins" }
    static var dir: String { systemDir + "/" + id }
    static var resolveInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Applications/DaVinci Resolve/DaVinci Resolve.app")
    }
    /// A link left by an early test build doesn't count: Resolve ignores links.
    private static var isLink: Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: dir)) != nil }
    static var installed: Bool { !isLink && FileManager.default.fileExists(atPath: dir + "/manifest.xml") }

    /// Blackmagic's bridge library, from the user's own Resolve installation (not shipped with YTD).
    private static var nodeLibrary: String? {
        let base = resolveRoot + "/Developer/Workflow Integrations/Examples/"
        return ["SamplePromisePlugin", "SamplePlugin", "CompatibleSamplePlugin"]
            .map { base + $0 + "/WorkflowIntegration.node" }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Writes the panel's files into its folder. nil = fine, otherwise what went wrong.
    static func refreshFiles() -> String? {
        let fm = FileManager.default
        guard let src = Bundle.main.resourcePath.map({ $0 + "/DaVinciPlugin" }), fm.fileExists(atPath: src) else {
            return L("קובצי הפאנל חסרים בתוך YTD", "The panel's files are missing from YTD")
        }
        guard let lib = nodeLibrary else {
            return L("לא נמצא DaVinci Resolve Studio במחשב", "DaVinci Resolve Studio wasn't found on this Mac")
        }
        guard !isLink, fm.isWritableFile(atPath: dir) else { return L("אין הרשאה לתיקיית הפאנל", "No permission for the panel's folder") }
        do {
            for name in try fm.contentsOfDirectory(atPath: dir) { try fm.removeItem(atPath: dir + "/" + name) }
            for name in try fm.contentsOfDirectory(atPath: src) { try fm.copyItem(atPath: src + "/" + name, toPath: dir + "/" + name) }
            try fm.copyItem(atPath: lib, toPath: dir + "/WorkflowIntegration.node")
            try? stamp.write(toFile: dir + "/.ytd-stamp", atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    /// Identifies this YTD build; the panel's files are rewritten only when it changes
    /// (rewriting them on every launch pulled files from under a panel that was open).
    private static var stamp: String {
        let exe = Bundle.main.executablePath ?? ""
        let date = (try? FileManager.default.attributesOfItem(atPath: exe))?[.modificationDate] as? Date
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return version + " " + String(Int(date?.timeIntervalSince1970 ?? 0))
    }
    static var upToDate: Bool {
        installed && (try? String(contentsOfFile: dir + "/.ytd-stamp", encoding: .utf8)) == stamp
    }

    /// Runs a shell line as admin (macOS asks for the password itself).
    private static func asAdmin(_ line: String) -> String? {
        let esc = line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(esc)\" with administrator privileges")?.executeAndReturnError(&err)
        guard let e = err else { return nil }
        if (e[NSAppleScript.errorNumber] as? Int) == -128 { return L("בוטל", "Cancelled") }
        return e[NSAppleScript.errorMessage] as? String ?? L("ההתקנה נכשלה", "The install failed")
    }

    private static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func install() -> String? {
        if isLink || !FileManager.default.isWritableFile(atPath: dir) {
            if let e = asAdmin("/bin/rm -f \(q(dir)); /bin/mkdir -p \(q(dir)) && /usr/sbin/chown \(getuid()):\(getgid()) \(q(dir))") { return e }
        }
        return refreshFiles()
    }

    static func uninstall() -> String? {
        asAdmin("/bin/rm -rf \(q(dir))")
    }
}

extension AppModel {
    func installResolvePlugin() {
        pluginNote = nil
        if let e = ResolvePlugin.install() { pluginNote = e }
        pluginInstalled = ResolvePlugin.installed
    }

    func uninstallResolvePlugin() {
        pluginNote = nil
        if let e = ResolvePlugin.uninstall() { pluginNote = e }
        pluginInstalled = ResolvePlugin.installed
    }

    /// Keeps an installed panel in step with this YTD version.
    func refreshResolvePlugin() {
        guard ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] == nil, ResolvePlugin.installed,
              !ResolvePlugin.upToDate else { return }
        _ = ResolvePlugin.refreshFiles()
    }
}

// MARK: - Views

struct ContentView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if ProcessInfo.processInfo.environment["YTD_ADVINLINE"] != nil {
                AdvancedView()      // test runs: the panel in the main window, where snapshots can see it
            } else if ProcessInfo.processInfo.environment["YTD_SETTINGSINLINE"] != nil {
                SettingsView()      // test runs: the settings window's content, where snapshots can see it
            } else {
            if !m.missing.isEmpty { MissingToolsBanner() }
            if m.missing.isEmpty && m.showGitHubOffer { GitHubYtdlpBanner() }
            if m.whatsNewMode != nil { WhatsNewBanner() }
            InputSection()
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 22)
            Divider()
            DownloadsList()
                .frame(maxHeight: .infinity)
                .clipped()          // a banner on top must never push the list over the footer
            FooterBar()
            }
        }
        .frame(minWidth: 660, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: URL.self) { items, _ in
            guard let u = items.first else { return false }
            m.url = u.absoluteString
            return true
        }
        .onAppear { m.onLaunch() }
        .sheet(isPresented: $m.showAdvanced) { AdvancedView().environmentObject(m) }
    }
}

struct MissingToolsBanner: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
            Text(m.installing ? m.installLine : L("חסרים רכיבים: \(m.missing.joined(separator: ", "))", "Missing components: \(m.missing.joined(separator: ", "))"))
                .lineLimit(1)
            Spacer()
            if m.installing {
                ProgressView().controlSize(.small)
            } else {
                Button(Tools.find("brew") == nil ? L("התקן Homebrew", "Install Homebrew") : L("התקן", "Install")) { m.installMissing() }
                    .controlSize(.large)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.orange.opacity(0.12))
    }
}

/// Shown after a failed download when a newer yt-dlp is out but Homebrew doesn't have it yet.
/// The versions' notes: an icon and one line per change; a small version heading when there are several.
struct WhatsNewList: View {
    let versions: [WhatsNewVersion]
    var alwaysHeadings = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(versions) { v in
                VStack(alignment: .leading, spacing: 8) {
                    if versions.count > 1 || alwaysHeadings {
                        Text(L("גרסה \(v.version)", "Version \(v.version)"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    ForEach(v.items.indices, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: v.items[i].icon).foregroundStyle(Color.accentColor).frame(width: 20)
                            Text(v.items[i].text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

/// One line at the top of the main window: "YTD is now version X" after an update, "What's new in X" before one.
/// Folded; "What's new" opens the notes in place (never a window in the way of paste → Enter).
struct WhatsNewBanner: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles").foregroundStyle(Color.accentColor).font(.title3)
                Text(title).fontWeight(.medium)
                Spacer()
                Button(m.whatsNewOpen ? L("הסתר", "Hide") : L("מה חדש", "What's new")) { m.toggleWhatsNew() }
                Button { m.closeWhatsNew() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help(L("סגור", "Close"))
            }
            if m.whatsNewOpen {
                // several skipped versions can be long: scroll inside the line instead of pushing the window apart
                ScrollView {
                    WhatsNewList(versions: m.whatsNewShown, alwaysHeadings: m.whatsNewShowAll)
                        .padding(.leading, 36)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: listHeight)
                .transition(.opacity)
                HStack {
                    if m.whatsNewHasEarlier {
                        Button(m.whatsNewShowAll ? L("רק מה שחדש", "Only what's new") : L("גרסאות קודמות", "Earlier versions")) {
                            withAnimation(.easeOut(duration: 0.2)) { m.whatsNewShowAll.toggle() }
                        }
                        .buttonStyle(.borderless)
                        .padding(.leading, 36)
                    }
                    Spacer()
                    if case .preview = m.whatsNewMode {
                        Button(m.canSelfUpdate ? L("עדכן ופתח מחדש", "Update & reopen") : L("לדף הפרויקט", "Project page")) {
                            m.installAppUpdate()
                            m.closeWhatsNew()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.accentColor.opacity(0.08))
    }

    /// About the list's own height (a line ≈ 26pt, a version heading ≈ 26pt), never more than 190pt.
    private var listHeight: CGFloat {
        let shown = m.whatsNewShown
        let rows = shown.reduce(0) { $0 + $1.items.count }
        let heads = shown.count > 1 || m.whatsNewShowAll ? shown.count : 0
        return min(190, CGFloat(rows) * 26 + CGFloat(heads) * 26)
    }

    private var title: String {
        switch m.whatsNewMode {
        case .updated(let v): return L("האפליקציה עודכנה לגרסה \(v)", "YTD is now version \(v)")
        case .preview(let v): return L("מה חדש בגרסה \(v)", "What's new in version \(v)")
        case nil: return ""
        }
    }
}

struct GitHubYtdlpBanner: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: m.githubJustInstalled ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(m.githubJustInstalled ? Color.green : Color.accentColor).font(.title3)
            Text(message).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if m.githubInstalling {
                ProgressView().controlSize(.small)
            } else if m.githubJustInstalled {
                if m.jobs.contains(where: { $0.state == .failed }) {
                    Button(L("נסה שוב את מה שנכשל", "Retry what failed")) { m.retryFailed(); m.githubBannerHidden = true }
                        .controlSize(.large)
                }
            } else {
                Button(L("עדכן מ-GitHub", "Update from GitHub")) { m.installYtdlpFromGitHub() }
                    .controlSize(.large)
            }
            if !m.githubInstalling {
                Button { m.githubBannerHidden = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help(L("סגור", "Close"))
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background((m.githubJustInstalled ? Color.green : Color.accentColor).opacity(0.10))
    }

    private var message: String {
        if m.githubInstalling { return L("מוריד את yt-dlp מ-GitHub…", "Downloading yt-dlp from GitHub…") }
        if m.githubJustInstalled { return L("הותקנה גרסה \(m.version) של yt-dlp.", "yt-dlp is now version \(m.version).") }
        if m.updateState == .githubFailed {
            return L("ההורדה מ-GitHub נכשלה. יש חיבור לאינטרנט?", "The download from GitHub failed. Are you online?")
        }
        if case .notYet(let v) = m.updateState {
            return L("יצאה גרסה חדשה של yt-dlp (\(v)) ועוד לא הגיעה ל-Homebrew. ייתכן שהיא מתקנת את הכשל.",
                     "A new yt-dlp (\(v)) is out but hasn't reached Homebrew yet. It may fix the failure.")
        }
        return ""
    }
}

/// Soft rounded panel used for the preview, clip editor and download rows.
/// One set of measures for both windows: softly rounded, never full capsules.
/// Matches the system controls and grouped sections of the settings window.
enum UI {
    static let control: CGFloat = 7    // buttons, pills, chips, the Video/Audio switch
    static let field: CGFloat = 12     // the link field = control + its 5pt inset, so the button sits concentric
    static let card: CGFloat = 10      // cards, panels, banners (like the settings sections)
    static let small: CGFloat = 8      // thumbnails, code, list rows
    static let badge: CGFloat = 5      // small counters and tags
    static let gap: CGFloat = 14       // between rows of the top section
}

struct Card: ViewModifier {
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: UI.card).fill(Color.primary.opacity(0.05)))
    }
}

/// Optional add-ons: lighter than the main choices — outlined, filled only when switched on.
struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { ChipBody(configuration: configuration) }

    struct ChipBody: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let on = configuration.isOn
            // drawn by hand (no system button underneath), so nothing but the capsule shows
            configuration.label
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(on ? Color.accentColor : Color.primary.opacity(0.85))
                .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(on ? Color.accentColor.opacity(0.16) : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: UI.control, style: .continuous).strokeBorder(on ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.16), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: UI.control, style: .continuous))
                // a soft press: colors ease in, the chip dips and springs back
                .animation(.easeOut(duration: 0.18), value: on)
                .phaseAnimator([CGFloat(1), 0.96], trigger: on) { v, scale in v.scaleEffect(scale) } animation: { phase in
                    phase == 1 ? .spring(response: 0.28, dampingFraction: 0.75) : .easeOut(duration: 0.07)
                }
                .onTapGesture { if enabled { configuration.isOn.toggle() } }
                .opacity(enabled ? 1 : 0.4)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        }
    }
}
/// The main action: drawn by hand so it is the same capsule on every macOS version
/// (the system draws this kind of button differently on every macOS version).
struct CapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { CapsuleBody(configuration: configuration) }

    struct CapsuleBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.accentColor.opacity(enabled ? 1 : 0.45)))
                .overlay(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.black.opacity(configuration.isPressed ? 0.15 : 0)))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .contentShape(RoundedRectangle(cornerRadius: UI.control, style: .continuous))
        }
    }
}

/// Video / Audio: a capsule switch whose highlight slides to the chosen side.
struct KindToggle: View {
    @EnvironmentObject var m: AppModel
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            segment(.video, L("וידאו", "Video"), "film")
            segment(.audio, L("אודיו", "Audio"), "music.note")
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: UI.control, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        .fixedSize()
    }

    private func segment(_ kind: MediaKind, _ title: String, _ icon: String) -> some View {
        let on = m.kind == kind
        return Button {
            guard !on else { return }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { m.kind = kind }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 13, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.75))
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background {
                if on { RoundedRectangle(cornerRadius: UI.control - 2, style: .continuous).fill(Color.accentColor).matchedGeometryEffect(id: "thumb", in: ns) }
            }
            .contentShape(RoundedRectangle(cornerRadius: UI.control - 2, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension View {
    func card(padding: CGFloat = 14) -> some View { modifier(Card(padding: padding)) }
}

// Link field + download button, preview, one row of options, optional clip editor.
struct InputSection: View {
    @EnvironmentObject var m: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: UI.gap) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                TextField(L("הדבק קישור ולחץ Enter", "Paste a link and press Enter"), text: $m.url)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    // Hebrew (and the Hebrew placeholder) hugs the right edge; a pasted link reads left-to-right
                    .multilineTextAlignment(Lang.hebrew && linkIsLatin ? .trailing : .leading)
                    .focused($focused)
                    .onSubmit { m.startDownload() }
                if m.fetching { ProgressView().controlSize(.small) }
                if !m.url.isEmpty {
                    Button { m.url = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 14)) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.tertiary)
                }
                Button { m.startDownload() } label: {
                    Label(downloadTitle, systemImage: m.pendingDownload ? "hourglass" : "arrow.down")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 6)
                        .frame(minWidth: 76)
                }
                .buttonStyle(CapsuleButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!m.canDownload)
            }
            // the same inset on every side, so the button's corners sit concentric in the field's
            .padding(.leading, 18)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: UI.field, style: .continuous).fill(Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: UI.field, style: .continuous)
                .strokeBorder(focused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: focused ? 2 : 1))

            if m.info != nil || m.fetchError != nil || m.playlist != nil { PreviewRow() }
            if m.info != nil, m.playlist != nil { PlaylistQuestion() }
            if let prev = m.previousDownloads.first { AlreadyDownloaded(job: prev, more: m.previousDownloads.count - 1) }

            ControlsRow()

            if m.useRanges && !m.downloadsPlaylist && m.info?.isLive != true { RangeEditor() }

            if m.info?.isLive == true {
                Label(L("זה שידור חי. ההקלטה מתחילה מעכשיו ונמשכת עד שתעצור אותה, והקובץ נשמר כשעוצרים.",
                        "This is a live stream. Recording starts now and runs until you stop it; the file is saved when you stop."),
                      systemImage: "dot.radiowaves.left.and.right")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if m.currentOptions.needsConversion {
                Label(L("\(conversionRes) ב-H.264 דורש המרה במחשב, וזה איטי. כדי לקבל את הקובץ מהר: 1080p, או VP9/AV1.",
                        "\(conversionRes) in H.264 has to be converted on your Mac, which is slow. For a fast download pick 1080p, or VP9/AV1."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var conversionRes: String {
        m.currentOptions.targetHeight.map(qualityLabel) ?? L("האיכות הזו", "This quality")
    }

    /// True when the field holds left-to-right text (a link); empty or Hebrew text stays right-aligned.
    private var linkIsLatin: Bool {
        guard let first = m.url.unicodeScalars.first(where: { CharacterSet.letters.contains($0) }) else { return false }
        return !(0x0590...0x08FF).contains(first.value)
    }

    private var downloadTitle: String {
        if m.pendingDownload { return L("ממתין", "Waiting") }
        if m.downloadsPlaylist, let pl = m.playlist { return L("הורד \(pl.entries.count)", "Download \(pl.entries.count)") }
        let n = m.useRanges ? m.ranges.count : 1
        return n > 1 ? L("הורד \(n)", "Download \(n)") : L("הורד", "Download")
    }
}

struct Chip: View {
    let text: String
    let symbol: String
    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: UI.badge, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

struct PreviewRow: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if let i = m.info {
            HStack(spacing: 16) {
                AsyncImage(url: i.thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) }
                    placeholder: { Color.primary.opacity(0.06) }
                    .frame(width: 176, height: 99)
                    .clipShape(RoundedRectangle(cornerRadius: UI.small))
                VStack(alignment: .leading, spacing: 8) {
                    Text(i.title).font(.title3.weight(.semibold)).lineLimit(2)
                    if !i.uploader.isEmpty {
                        Text(i.uploader).font(.body).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        if i.isLive { Chip(text: L("שידור חי", "LIVE"), symbol: "dot.radiowaves.left.and.right") }
                        if let d = i.duration { Chip(text: formatTime(d), symbol: "clock") }
                        if let h = i.maxHeight { Chip(text: qualityLabel(h), symbol: "sparkles.tv") }
                        if let f = i.fps, f > 30 { Chip(text: "\(f)fps", symbol: "speedometer") }
                        if !i.chapters.isEmpty {
                            Chip(text: L("\(i.chapters.count) פרקים", "\(i.chapters.count) chapters"), symbol: "list.bullet")
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .card()
        } else if let pl = m.playlist {
            HStack(spacing: 16) {
                AsyncImage(url: pl.entries.first?.thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) }
                    placeholder: { Color.primary.opacity(0.06) }
                    .frame(width: 176, height: 99)
                    .clipShape(RoundedRectangle(cornerRadius: UI.small))
                VStack(alignment: .leading, spacing: 8) {
                    Text(pl.title).font(.title3.weight(.semibold)).lineLimit(2)
                    Chip(text: L("פלייליסט · \(pl.entries.count) סרטונים", "Playlist · \(pl.entries.count) videos"), symbol: "list.and.film")
                    Text(L("כל הסרטונים יירדו לתיקייה בשם הפלייליסט", "All videos will be saved to a folder named after the playlist")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .card()
        } else if let e = m.fetchError {
            HStack(spacing: 12) {
                Label(e, systemImage: "exclamationmark.triangle.fill")
                    .font(.body)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if m.fetchNeedsLogin {
                    Menu {
                        ForEach(installedBrowsers, id: \.id) { b in Button(b.name) { m.loginAndRefetch(b.id) } }
                    } label: { Text(L("התחבר דרך…", "Sign in via…")) }
                    .fixedSize()
                }
                if m.fetchCanRetry {
                    Button(L("נסה שוב", "Try again")) { m.refetch() }
                }
            }
            .controlSize(.large)
            .card()
        }
    }
}

/// Shown when this video was already downloaded before (from the saved history).
struct AlreadyDownloaded: View {
    @ObservedObject var job: Job
    let more: Int
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("כבר הורדת את הסרטון הזה", "You already downloaded this video")
                     + (more > 0 ? L(" (\(more + 1) פעמים)", " (\(more + 1) times)") : ""))
                    .font(.headline)
                Text("\(job.date.formatted(date: .abbreviated, time: .shortened)) · \(job.subtitle)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(L("הצג ב-Finder", "Show in Finder")) { m.reveal(job) }
                .controlSize(.large)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: UI.card).fill(Color.orange.opacity(0.12)))
    }
}

/// Shown when the pasted link is one video out of a playlist.
struct PlaylistQuestion: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if let pl = m.playlist {
            HStack(spacing: 12) {
                Image(systemName: "list.and.film").font(.title3).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("הסרטון הזה הוא חלק מפלייליסט. מה להוריד?", "This video is part of a playlist. What should be downloaded?")).font(.headline)
                    Text(L("\(pl.title) · \(pl.entries.count) סרטונים", "\(pl.title) · \(pl.entries.count) videos")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Picker("", selection: $m.wholePlaylist) {
                    Text(L("רק את הסרטון הזה", "Just this video")).tag(false)
                    Text(L("את כל הפלייליסט (\(pl.entries.count))", "The whole playlist (\(pl.entries.count))")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .controlSize(.large)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: UI.card).fill(Color.accentColor.opacity(0.12)))
        }
    }
}

struct ControlsRow: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: UI.gap) {
            HStack(spacing: 10) {
                KindToggle()

                FormatPills()
                Spacer(minLength: 0)
            }

            // Extras: one click each, state always visible
            HStack(spacing: 8) {
                Text(L("להוריד גם:", "Also get:")).foregroundStyle(.secondary)
                Toggle(isOn: $m.wantSubs) { Label(L("כתוביות", "Subtitles"), systemImage: "captions.bubble") }
                    .help(L("כתוביות בעברית ובאנגלית (קובצי SRT)", "Hebrew and English subtitles (SRT files)"))
                Toggle(isOn: $m.wantThumb) { Label(L("תמונה", "Thumbnail"), systemImage: "photo") }
                    .help(L("התמונה הממוזערת של הסרטון (JPG)", "The video's thumbnail (JPG)"))
                Toggle(isOn: $m.wantInfo) { Label(L("תיאור", "Description"), systemImage: "doc.text") }
                    .help(L("קובץ טקסט עם התיאור, הערוץ, התאריך ומספר הצפיות", "A text file with the description, channel, date and view count"))
                Spacer(minLength: 0)
                Toggle(isOn: $m.useRanges) { Label(L("רק קטע", "Clip only"), systemImage: "scissors") }
                    .help(L("הורד רק קטע מהסרטון", "Download only part of the video"))
                    .disabled(m.downloadsPlaylist || m.info?.isLive == true)
                // lit while advanced parameters are on, so they're never forgotten
                Toggle(isOn: Binding(get: { m.advancedCount > 0 }, set: { _ in m.showAdvanced = true })) {
                    Label(m.advancedCount > 0 ? L("מתקדם · \(m.advancedCount)", "Advanced · \(m.advancedCount)") : L("מתקדם", "Advanced"),
                          systemImage: "slider.horizontal.3")
                }
                .help(L("פרמטרים של yt-dlp ועיבוד ב-ffmpeg", "yt-dlp parameters and ffmpeg processing"))
            }
            .toggleStyle(ChipToggleStyle())
        }
        .controlSize(.large)
    }

}

// MARK: - Quality pills: one pill (audio format) that splits into two (resolution + codec) like a drop

final class PillWidths: ObservableObject { @Published var w: [Int: CGFloat] = [:] }

struct PillWidthKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue()) { $1 } }
}

struct FormatPills: View {
    @EnvironmentObject var m: AppModel
    @StateObject private var widths = PillWidths()

    var body: some View {
        // YTD_SPLIT (test runs) freezes the animation at a point, to check its frames
        let frozen = ProcessInfo.processInfo.environment["YTD_SPLIT"].flatMap { Double($0) }.map { CGFloat($0) }
        SplitPills(split: frozen ?? (m.kind == .video ? 1 : 0), w: widths.w)
            // slower than the toggle, so the stretch and the division can be seen
            .animation(.timingCurve(0.45, 0, 0.4, 1, duration: 0.55), value: m.kind)
            .onPreferenceChange(PillWidthKey.self) { v in
                if v != widths.w { withAnimation(.snappy(duration: 0.2)) { widths.w = v } }
            }
    }
}

/// Draws both pill backgrounds in one blurred + thresholded layer, so as the second pill
/// leaves the first they stay joined by a stretching neck that snaps — then settle apart.
struct SplitPills: View, Animatable {
    @EnvironmentObject var m: AppModel
    @Environment(\.layoutDirection) private var dir
    var split: CGFloat
    var w: [Int: CGFloat]
    var animatableData: CGFloat { get { split } set { split = newValue } }

    static let h: CGFloat = 30, gap: CGFloat = 10, pad: CGFloat = 10

    var body: some View {
        let s = split, c = min(max(split, 0), 1)
        let wRes = w[0] ?? 90, wCodec = w[1] ?? 90, wAud = w[2] ?? 90
        let full = wRes + Self.gap + wCodec
        // 1) the single pill stretches to nearly the full length  2) it pinches and divides in two
        // linear inside: the one timing curve below sets the pace, so nothing slows down twice
        let t1 = min(max(s / 0.45, 0), 1)
        let t2 = (s - 0.45) / 0.55
        let t2c = min(max(t2, 0), 1)
        let stretched = wAud + (full * 0.94 - wAud) * t1
        // the halves pull a little further apart than their final places (the neck stretches and snaps), then settle back
        let pull = 16 * sin(.pi * min(max(t2c, 0), 1))
        let aRight = stretched + (wRes - stretched) * t2c - pull
        let bLeft = stretched * 0.5 + (wRes + Self.gap - stretched * 0.5) * t2c + pull
        let bRight = stretched + (full - stretched) * t2c
        let wA = max(aRight, 1)
        let xB = bLeft, wB = max(bRight - bLeft, 1)
        // thinner while stretched and at the moment of division, full again once apart
        let thin = 1 - 0.1 * t1 * (1 - min(max(t2, 0), 1)) - 0.12 * sin(.pi * min(max(t2, 0), 1))
        let hA = Self.h * thin, hB = Self.h * thin
        let total = max(wA, bRight)
        let rtl = dir == .rightToLeft
        let place = { (x: CGFloat, width: CGFloat) -> CGFloat in rtl ? total - x - width : x }
        let fill = Color.primary.opacity(0.08)
        let p = Self.pad

        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                ctx.addFilter(.alphaThreshold(min: 0.5, color: fill))
                ctx.addFilter(.blur(radius: 4))   // also rounds the corners: drawn 4pt sharper above to end up at UI.control
                ctx.drawLayer { l in
                    l.fill(RoundedRectangle(cornerRadius: UI.control - 4, style: .continuous).path(in: CGRect(x: place(0, wA) + p, y: p + (Self.h - hA) / 2, width: wA, height: hA)), with: .color(.black))
                    if s > 0.01 && wB > 1 {
                        l.fill(RoundedRectangle(cornerRadius: UI.control - 4, style: .continuous).path(in: CGRect(x: place(xB, wB) + p, y: p + (Self.h - hB) / 2, width: wB, height: hB)), with: .color(.black))
                    }
                }
            }
            .frame(width: total + 2 * p, height: Self.h + 2 * p)
            .offset(x: -p, y: -p)
            .allowsHitTesting(false)

            pill(0, resolutionMenu, width: wA)
                .offset(x: place(0, wA))
                .opacity(Double(min(max((c - 0.6) / 0.3, 0), 1)))
                .allowsHitTesting(s > 0.5)
            pill(2, audioMenu, width: wA)
                .offset(x: place(0, wA))
                .opacity(Double(min(max((0.3 - c) / 0.25, 0), 1)))
                .allowsHitTesting(s <= 0.5)
            pill(1, codecMenu, width: wB)
                .offset(x: place(xB, wB))
                .opacity(Double(min(max((s - 0.7) / 0.3, 0), 1)))
                .allowsHitTesting(s > 0.5)
        }
        .frame(width: total, height: Self.h, alignment: .topLeading)
        .environment(\.layoutDirection, .leftToRight)   // positions are mirrored by hand above
    }

    private func pill<V: View>(_ id: Int, _ menu: V, width: CGFloat) -> some View {
        // the menu draws its own image before the text, so the arrows are drawn after it here
        HStack(spacing: 5) {
            menu.fixedSize()
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                .allowsHitTesting(false)
        }
        .environment(\.layoutDirection, dir)
            .fixedSize()
            .background(GeometryReader { g in Color.clear.preference(key: PillWidthKey.self, value: [id: g.size.width + 28]) })
            .frame(width: width, height: Self.h)
            .clipped()
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 13))
    }

    private var resolutionMenu: some View {
        Menu {
            Picker("", selection: $m.maxHeight) {
                Text(bestLabel).tag(0)
                Divider()
                ForEach(m.resolutionChoices, id: \.self) { Text(resLabel($0)).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label(m.maxHeight == 0 ? bestLabel : resLabel(m.maxHeight)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help(L("רזולוציה", "Resolution"))
    }

    private var codecMenu: some View {
        Menu {
            Picker("", selection: $m.codec) {
                ForEach(m.codecChoices, id: \.self) { c in
                    Text(m.codecLabel(c) + (c == m.originalCodec ? L(" (מקורי)", " (original)") : "")).tag(c)
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label(m.codecLabel(m.codec)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help(L("H.264 נפתח בכל תוכנה. VP9 ו-AV1 מגיעים עד 4K בלי המרה, אבל לא כל תוכנה פותחת אותם (QuickTime לא מנגן VP9).", "H.264 opens in every app. VP9 and AV1 go up to 4K without conversion, but not every app can open them (QuickTime can't play VP9)."))
    }

    private var audioMenu: some View {
        Menu {
            Picker("", selection: $m.audioFormat) {
                ForEach(AudioFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label(m.audioFormat.title) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
    }

    private var bestLabel: String {
        if let h = m.info?.maxHeight { return L("הכי טוב (\(qualityLabel(h)))", "Best (\(qualityLabel(h)))") }
        return L("הכי טוב", "Best")
    }

    private func resLabel(_ h: Int) -> String {
        var s = heightLabel(h)
        if m.codec == .h264, let info = m.info, h > info.maxH264 { s += L(" · המרה", " · converted") }
        return s
    }
}

/// A clip-time field: when you leave it (or press Enter) what you typed is written out as a time — 12 → 00:12.
struct ClockField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .focused($focused)
            .onSubmit(tidy)
            .onChange(of: focused) { _, now in if !now { tidy() } }
    }

    private func tidy() {
        if let t = parseTypedTime(text) { text = fieldTime(t) }
    }
}

struct RangeEditor: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($m.ranges) { $r in
                HStack(spacing: 10) {
                    Image(systemName: "scissors").foregroundStyle(Color.accentColor)
                    Text(L("מ-", "From"))
                    ClockField(placeholder: "00:00", text: $r.start).frame(width: 96)
                    Text(L("עד", "to"))
                    ClockField(placeholder: L("הסוף", "end"), text: $r.end).frame(width: 96)
                    if let problem = m.rangeProblem(r) {
                        Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    } else if let p = r.parsed {
                        Text(p.1.map { L("משך \(formatTime($0 - p.0))", "Length \(formatTime($0 - p.0))") } ?? L("עד סוף הסרטון", "to the end of the video"))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if m.ranges.count > 1 {
                        Button { m.ranges.removeAll { $0.id == r.id } } label: {
                            Image(systemName: "minus.circle.fill").font(.title3)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
                .textFieldStyle(.roundedBorder)
            }
            HStack {
                Button { m.ranges.append(TimeRange()) } label: { Label(L("קטע נוסף", "Another clip"), systemImage: "plus") }
                    .buttonStyle(.borderless)
                if let chapters = m.info?.chapters, !chapters.isEmpty {
                    Menu {
                        ForEach(chapters) { c in
                            Button("\(formatTime(c.start))  \(c.title)") { m.addChapter(c) }
                        }
                        Divider()
                        Button(L("כל \(chapters.count) הפרקים, קובץ לכל פרק", "All \(chapters.count) chapters, one file each")) {
                            m.addAllChapters()
                        }
                    } label: {
                        Label(L("בחר פרק", "Pick a chapter"), systemImage: "list.bullet")
                    }
                    .fixedSize()
                }
                Spacer()
                Text(m.kind == .video && m.codec != .h264
                     ? L("קטע נחתך במדויק, ולכן נשמר כ-H.264 ולא כ-\(m.codec.title)", "Clips are cut exactly, so they are saved as H.264 rather than \(m.codec.title)")
                     : L("אפשר לכתוב 1:30 · 1:02:03 · 90 · 1m30s", "You can type 1:30 · 1:02:03 · 90 · 1m30s"))
                    .font(.callout).foregroundStyle(.tertiary)
            }
        }
        .controlSize(.large)
        .card()
    }
}

struct EmptyState: View {
    var body: some View {
        VStack(spacing: 30) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.14)).frame(width: 96, height: 96)
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 18) {
                Tip(symbol: "music.note.list",
                    title: L("פלייליסט שלם", "Whole playlists"),
                    text: L("קישור לפלייליסט מוריד את כל הסרטונים לתיקייה אחת, ממוספרים לפי הסדר.",
                            "A playlist link downloads every video into one folder, numbered in order."))
                Tip(symbol: "scissors",
                    title: L("רק קטע", "Just a part"),
                    text: L("לפי זמנים או לפי פרק. קישור עם זמן מתחיל את הקטע משם.",
                            "By time or chapter. A link with a timestamp starts the clip there."))
                Tip(symbol: "dot.radiowaves.left.and.right",
                    title: L("שידורים חיים", "Live streams"),
                    text: L("מקליט מהרגע שלוחצים עד שעוצרים, והקובץ נשמר כשעוצרים.",
                            "Records from when you press Download until you stop, then saves the file."))
                Tip(symbol: "doc.on.clipboard",
                    title: L("בלי להדביק", "No pasting needed"),
                    text: L("העתקת קישור? הוא נכנס לבד כשחוזרים לאפליקציה.",
                            "Copied a link? It fills in by itself when you come back to the app."))
                Tip(symbol: "lock.open",
                    title: L("סרטונים נעולים", "Locked videos"),
                    text: L("הגבלת גיל או חברי ערוץ: בהגדרות מתחברים דרך הדפדפן.",
                            "Age-restricted or members-only: sign in through your browser in Settings."))
            }
            .frame(maxWidth: 520)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Tip: View {
    let symbol: String
    let title: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.accentColor.opacity(0.14)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        .frame(height: 40)
    }
}

struct DownloadsList: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Group {
            if m.jobs.isEmpty {
                EmptyState()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(L("הורדות", "Downloads")).font(.title3.weight(.semibold))
                            Text("\(m.jobs.count)")
                                .font(.callout.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: UI.badge, style: .continuous).fill(Color.primary.opacity(0.08)))
                            Spacer()
                            if m.resumable.count > 1 {
                                Button(L("המשך הכול (\(m.resumable.count))", "Continue all (\(m.resumable.count))")) { m.retryAll() }
                                    .buttonStyle(.borderless)
                            }
                            if m.jobs.contains(where: { [.done, .failed, .cancelled].contains($0.state) }) {
                                Button(L("נקה רשימה", "Clear list")) { m.clearFinished() }.buttonStyle(.borderless)
                            }
                        }
                        .padding(.bottom, 2)
                        ForEach(m.jobs) { JobRow(job: $0) }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                }
            }
        }
        .frame(minHeight: 200, maxHeight: .infinity)
    }
}

struct JobRow: View {
    @ObservedObject var job: Job
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Color.primary.opacity(0.06)
                if let t = job.info.thumbnail {
                    AsyncImage(url: t) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.clear }
                }
                if job.opts.kind == .audio {
                    Image(systemName: "music.note").font(.title2).foregroundStyle(.white).shadow(radius: 3)
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: UI.small))

            VStack(alignment: .leading, spacing: 6) {
                Text(job.info.title).font(.headline).lineLimit(1)
                Text(job.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if job.isActive {
                    if let p = job.progress { ProgressView(value: p).tint(.accentColor) }
                    else { ProgressView().progressViewStyle(.linear) }
                }
                HStack(spacing: 5) {
                    statusIcon
                    Text(job.detail)
                        .foregroundStyle(job.state == .failed ? Color.red : (job.warning ? Color.orange : Color.secondary))
                        .lineLimit(3)
                }
                .font(.callout)
                if job.state == .failed, !job.errorLine.isEmpty, !job.detail.contains(job.errorLine.prefix(40)) {
                    Text(job.errorLine)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                        .help(job.errorLine)
                }
            }
            Spacer(minLength: 8)
            actions
        }
        .card(padding: 12)
        .overlay(RoundedRectangle(cornerRadius: UI.card)
            .stroke(job.hovering ? Color.accentColor.opacity(0.35) : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onHover { job.hovering = $0 }
        .onTapGesture(count: 2) { m.openFile(job) }
        .onDrag {      // drag a finished file into DaVinci, Finder or any app
            guard job.state == .done, let o = job.output, FileManager.default.fileExists(atPath: o),
                  let p = NSItemProvider(contentsOf: URL(fileURLWithPath: o)) else { return NSItemProvider() }
            return p
        }
        .contextMenu {
            if job.state == .done {
                Button(L("פתח", "Open")) { m.openFile(job) }
                Button(L("הצג ב-Finder", "Show in Finder")) { m.reveal(job) }
            }
            Button(L("העתק קישור", "Copy link")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(job.info.url, forType: .string)
            }
            Button(L("העתק את יומן ההורדה", "Copy the download log")) { m.copyDetails(job) }
            Divider()
            Button(L("הסר מהרשימה", "Remove from list")) { m.remove(job) }
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch job.state {
        case .done where job.fileMissing: Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
        case .done where job.warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        default: EmptyView()
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch job.state {
            case .queued, .running, .processing:
                if job.info.isLive && job.isActive {
                    Button { m.cancel(job) } label: { Image(systemName: "stop.circle.fill") }
                        .help(L("עצור ושמור את מה שהוקלט", "Stop and keep what was recorded"))
                } else {
                    Button { m.cancel(job) } label: { Image(systemName: "xmark.circle.fill") }.help(L("בטל", "Cancel"))
                }
            case .done:
                if job.alreadyExisted {
                    Button { m.retry(job, overwrite: true) } label: { Image(systemName: "arrow.down.circle.fill") }
                        .help(L("הורד שוב והחלף את הקובץ הקיים", "Download again and replace the existing file"))
                }
                Button { m.openFile(job) } label: { Image(systemName: "play.circle.fill") }.help(L("פתח", "Open"))
                Button { m.reveal(job) } label: { Image(systemName: "folder.circle.fill") }.help(L("הצג ב-Finder", "Show in Finder"))
            case .failed where job.needsCookies:
                Menu {
                    ForEach(installedBrowsers, id: \.id) { b in Button(b.name) { m.retry(job, browser: b.id) } }
                } label: { Text(L("נסה עם החשבון מ…", "Retry with account from…")) }
                .fixedSize()
            case .failed where job.needsFolder:
                Button(L("בחר תיקייה", "Choose folder")) {
                    m.chooseOutputFolder()
                    m.retry(job)
                }
                .buttonStyle(.bordered)
                .font(.body)
            case .failed:
                Button { m.copyDetails(job) } label: { Image(systemName: "doc.on.clipboard.fill") }
                    .help(L("העתק את פרטי התקלה (לשליחה לבדיקה)", "Copy the failure details (to send for a look)"))
                Button { m.retry(job) } label: { Image(systemName: "arrow.clockwise.circle.fill") }.help(L("נסה שוב", "Try again"))
            case .cancelled:
                Button { m.retry(job) } label: { Image(systemName: "arrow.clockwise.circle.fill") }
                    .help(job.restored ? L("המשך", "Continue") : L("נסה שוב", "Try again"))
            }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 26))
        .foregroundStyle(.secondary)
    }
}

struct FooterBar: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 14) {
            Button { m.openOutputFolder() } label: {
                Label((m.outputDir as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
            }
            .help(L("פתח את תיקיית ההורדות", "Open the downloads folder"))
            if m.updating {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L("מעדכן את yt-dlp…", "Updating yt-dlp…"))
                }
            }
            Spacer()
            switch m.appUpdate {
            case .available(let v):
                Button { m.installAppUpdate() } label: {
                    Label(L("גרסה \(v) זמינה · עדכן", "Version \(v) is out · Update"), systemImage: "arrow.down.circle.fill")
                }
                .foregroundStyle(Color.accentColor)
                .help(m.canSelfUpdate ? L("מעדכן ופותח את האפליקציה מחדש", "Updates and reopens the app")
                                      : L("פותח את דף הפרויקט", "Opens the project page"))
                if !m.previewNotes.isEmpty && m.whatsNewMode == nil {
                    Button(L("מה חדש?", "What's new?")) { m.showPreview() }
                        .help(L("מה תקבל בעדכון, לפני שמעדכנים", "What the update brings, before you update"))
                }
            case .installing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(m.hasActive ? L("YTD יתעדכן כשההורדות יסתיימו", "YTD will update when downloads finish")
                                     : L("מעדכן את YTD…", "Updating YTD…"))
                }
            default:
                EmptyView()
            }
            SettingsLink { Label(L("הגדרות", "Settings"), systemImage: "gearshape") }.help(L("הגדרות (⌘,)", "Settings (⌘,)"))
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.04))
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Form {
            Section(L("שפה", "Language")) {
                Picker(L("שפת הממשק", "Interface language"), selection: $m.language) {
                    Text(L("לפי המערכת", "System")).tag("system")
                    Text("עברית").tag("he")
                    Text("English").tag("en")
                }
            }
            Section(L("מראה", "Appearance")) {
                Picker(L("ערכת צבעים", "Color theme"), selection: $m.appearance) {
                    Text(L("לפי המערכת", "System")).tag("system")
                    Text(L("בהיר", "Light")).tag("light")
                    Text(L("כהה", "Dark")).tag("dark")
                }
                .pickerStyle(.segmented)
            }
            Section(L("צליל", "Sound")) {
                Toggle(L("צליל בסוף הורדה", "Play a sound when a download ends"), isOn: $m.soundOn)
                Picker(L("צליל", "Sound"), selection: $m.soundName) {
                    ForEach(AppModel.systemSounds, id: \.self) { Text($0).tag($0) }
                }
                .disabled(!m.soundOn)
            }
            Section(L("שמירה", "Saving")) {
                LabeledContent(L("תיקיית הורדות", "Downloads folder")) {
                    HStack {
                        Text((m.outputDir as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                        Button(L("שנה…", "Change…")) { m.chooseOutputFolder() }
                    }
                }
                Toggle(L("הטמע פרטים ותמונת עטיפה בתוך הקובץ", "Embed details and cover art in the file"), isOn: $m.embedMeta)
            }
            Section {
                Picker(L("חשבון יוטיוב מדפדפן", "YouTube account from browser"), selection: $m.cookiesBrowser) {
                    Text(L("ללא", "None")).tag("")
                    ForEach(browsers.filter { b in installedBrowsers.contains { $0.id == b.id } || b.id == m.cookiesBrowser }, id: \.id) {
                        Text($0.name).tag($0.id)
                    }
                }
                let profiles = browserProfiles(m.cookiesBrowser)
                if profiles.count > 1 {
                    Picker(L("פרופיל", "Profile"), selection: m.cookiesProfileBinding) {
                        ForEach(profiles) { Text($0.name).tag($0.id) }
                    }
                }
                if let problem = m.cookieProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } header: {
                Text(L("סרטונים שדורשים התחברות", "Videos that require sign-in"))
            } footer: {
                Text(L("נחוץ רק לסרטונים עם הגבלת גיל, לחברי ערוץ או כשיוטיוב שואל \"האם אתה רובוט\". YTD קורא מהפרופיל רק את העוגיות של יוטיוב וגוגל, לקובץ זמני שנמחק בסוף כל הורדה. מומלץ פרופיל נפרד שמחובר לחשבון גוגל משני: כך החשבון הראשי לא בסיכון. בפעם הראשונה macOS יבקש לאשר ל-YTD גישה למפתח של הדפדפן. Safari דורש Full Disk Access, ובו yt-dlp קורא בעצמו את כל העוגיות.",
                       "Only needed for age-restricted or members-only videos, or when YouTube asks whether you are a robot. YTD reads only YouTube and Google cookies from the profile, into a temporary file that's deleted after every download. A separate profile signed in to a secondary Google account is best: your main account stays out of it. The first time, macOS asks you to let YTD use the browser's key. Safari needs Full Disk Access, and with it yt-dlp reads all of Safari's cookies itself."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack(spacing: 10) {
                    if m.pluginInstalled {
                        Label(L("YTDavinci מותקן", "YTDavinci is installed"), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        Spacer()
                        Button(L("הסר", "Remove")) { m.uninstallResolvePlugin() }
                    } else {
                        Text(ResolvePlugin.resolveInstalled ? L("הורדה מתוך DaVinci, ישר לפרויקט", "Download from inside DaVinci, straight into the project")
                                                            : L("DaVinci Resolve לא נמצא במחשב", "DaVinci Resolve wasn't found on this Mac"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("התקן את YTDavinci", "Install YTDavinci")) { m.installResolvePlugin() }
                            .disabled(!ResolvePlugin.resolveInstalled)
                    }
                }
                if let note = m.pluginNote {
                    Label(note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } header: {
                Text("DaVinci Resolve")
            } footer: {
                Text(L("ל-DaVinci Resolve Studio. בהתקנה macOS מבקש סיסמת מנהל פעם אחת. אחרי ההתקנה פותחים מחדש את DaVinci, והפאנל נמצא ב-Workspace › Workflow Integrations › YTDavinci.",
                       "For DaVinci Resolve Studio. macOS asks for an admin password once. Then restart DaVinci; the panel is in Workspace › Workflow Integrations › YTDavinci."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("עדכונים", "Updates")) {
                Toggle(L("בדוק עדכונים בכל פתיחה של האפליקציה", "Check for updates every time the app opens"), isOn: $m.autoUpdate)
                HStack(spacing: 10) {
                    Text("YTD").fontWeight(.semibold).frame(width: 52, alignment: .leading)
                    appStatus
                    Spacer()
                    Button(L("מה חדש", "What's new")) { m.settingsWhatsNew = true }
                        .popover(isPresented: $m.settingsWhatsNew) {
                            ScrollView {        // every version, newest first
                                WhatsNewList(versions: WhatsNew.bundled, alwaysHeadings: true)
                                    .padding(18)
                            }
                            .frame(width: 400, height: 360)
                        }
                    switch m.appUpdate {
                    case .checking, .installing:
                        ProgressView().controlSize(.small)
                    case .available:
                        Button(m.canSelfUpdate ? L("עדכן ופתח מחדש", "Update & reopen") : L("לדף הפרויקט", "Project page")) {
                            m.installAppUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                    default:
                        EmptyView()
                    }
                }
                HStack(spacing: 10) {
                    Text("yt-dlp").fontWeight(.semibold).frame(width: 52, alignment: .leading)
                    updateStatus
                    Spacer()
                    switch m.updateState {
                    case .checking, .updating:
                        ProgressView().controlSize(.small)
                    case .available(let v):
                        Button(L("עדכן ל-\(v)", "Update to \(v)")) { m.installUpdate() }
                            .buttonStyle(.borderedProminent)
                    case .notYet where m.failedRecently:
                        Button(L("עדכן מ-GitHub", "Update from GitHub")) { m.installYtdlpFromGitHub() }
                            .buttonStyle(.borderedProminent)
                    case .githubFailed:
                        Button(L("נסה שוב", "Try again")) { m.installYtdlpFromGitHub() }
                    default:
                        EmptyView()
                    }
                }
                HStack {
                    Spacer()
                    Button(L("בדוק עדכונים", "Check for updates")) { m.checkForUpdates() }
                        .disabled(m.updateState == .checking || m.updateState == .updating
                                  || m.appUpdate == .checking || m.appUpdate == .installing)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension SettingsView {
    @ViewBuilder var appStatus: some View {
        switch m.appUpdate {
        case .idle:
            Text(L("גרסה \(m.appVersion)", "Version \(m.appVersion)"))
        case .checking:
            Text(L("בודק אם יש גרסה חדשה…", "Checking for a newer version…")).foregroundStyle(.secondary)
        case .upToDate:
            Label(L("הגרסה העדכנית ביותר (\(m.appVersion))", "Latest version (\(m.appVersion))"),
                  systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .available(let v):
            Label(m.brewInstalled
                    ? L("יש גרסה חדשה: \(v). מותקנת: \(m.appVersion)", "New version: \(v). Installed: \(m.appVersion)")
                    : L("יש גרסה חדשה: \(v). העותק הזה לא הותקן דרך Homebrew, אז מעדכנים מדף הפרויקט.",
                        "New version: \(v). This copy wasn't installed with Homebrew, so update it from the project page."),
                  systemImage: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .installing:
            Text(m.hasActive ? L("יתעדכן כשההורדות יסתיימו", "Will update when downloads finish")
                             : L("מעדכן… האפליקציה תיפתח מחדש", "Updating… the app will reopen"))
                .foregroundStyle(.secondary)
        case .failed:
            Label(L("הבדיקה נכשלה. יש חיבור לאינטרנט?", "Couldn't check. Are you online?"),
                  systemImage: "wifi.slash").foregroundStyle(.orange)
        case .installFailed(let why):
            Label(L("העדכון נכשל: \(why)", "Update failed: \(why)"),
                  systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder var updateStatus: some View {
        switch m.updateState {
        case .idle:
            Text(L("מותקנת גרסה \(m.version)", "Installed version \(m.version)"))
        case .checking:
            Text(L("בודק אם יש גרסה חדשה…", "Checking for a newer version…")).foregroundStyle(.secondary)
        case .upToDate:
            Label(L("אתה על הגרסה העדכנית ביותר (\(m.version))", "You're on the latest version (\(m.version))"),
                  systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .available(let v):
            Label(L("יש גרסה חדשה: \(v). מותקנת: \(m.version)", "New version available: \(v). Installed: \(m.version)"),
                  systemImage: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .updating:
            Text(L("מעדכן…", "Updating…")).foregroundStyle(.secondary)
        case .updated:
            Label(L("עודכן. עכשיו על הגרסה העדכנית ביותר (\(m.version))", "Updated. Now on the latest version (\(m.version))"),
                  systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .notYet(let v):
            Label(m.failedRecently
                    ? L("גרסה \(v) יצאה אבל עוד לא הגיעה ל-Homebrew. אפשר לקחת אותה ישר מ-GitHub.",
                        "Version \(v) is out but hasn't reached Homebrew yet. You can take it straight from GitHub.")
                    : L("גרסה \(v) יצאה אבל עוד לא הגיעה ל-Homebrew. נסה שוב בעוד כמה שעות.",
                        "Version \(v) is out but hasn't reached Homebrew yet. Try again in a few hours."),
                  systemImage: "clock").foregroundStyle(.orange)
        case .githubFailed:
            Label(L("ההורדה מ-GitHub נכשלה. יש חיבור לאינטרנט?", "The download from GitHub failed. Are you online?"),
                  systemImage: "wifi.slash").foregroundStyle(.orange)
        case .failed:
            Label(L("הבדיקה נכשלה. יש חיבור לאינטרנט?", "Couldn't check. Are you online?"),
                  systemImage: "wifi.slash").foregroundStyle(.orange)
        }
    }
}

// MARK: - Advanced panel

struct AdvancedView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $m.advTab) {
                Text("yt-dlp").tag(0)
                Text("ffmpeg").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
            .padding(.vertical, 14)
            Divider()
            ScrollView {
                Group {
                    if m.advTab == 0 { YtdlpPane() } else { FFmpegPane() }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button(L("אפס הכול", "Reset all")) { m.resetAdvanced() }
                    .disabled(m.advancedCount == 0)
                Spacer()
                Button(L("סיום", "Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 700, height: 660)
        .environment(\.layoutDirection, m.isRTL ? .rightToLeft : .leftToRight)
    }
}

/// Monospaced, always left-to-right: commands read wrong when mirrored.
struct CodeText: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: UI.small).fill(Color.primary.opacity(0.06)))
            .environment(\.layoutDirection, .leftToRight)
    }
}

struct YtdlpPane: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(L("הפרמטרים האלה נוספים לכל הורדה, מעל מה שנבחר במסך הראשי.",
                   "These parameters are added to every download, on top of what's chosen on the main screen."))
                .foregroundStyle(.secondary)

            ForEach(ProcessInfo.processInfo.environment["YTD_ADVCOMPACT"] == nil ? Array(advSections.indices) : [], id: \.self) { s in
                VStack(alignment: .leading, spacing: 14) {
                    Text(L(advSections[s].0, advSections[s].1)).font(.headline)
                    ForEach(ytdlpCatalog.filter { $0.section == s }) { AdvRow(o: $0) }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L("פרמטרים נוספים", "More parameters")).font(.headline)
                Text(L("כל פרמטר של yt-dlp, או פקודה שלמה שהעתקת. קישור שבתוך הפקודה עובר לשורת הקישור.",
                       "Any yt-dlp parameter, or a whole command you copied. A link inside the command moves to the link field."))
                    .font(.callout).foregroundStyle(.secondary)
                TextField("--embed-metadata --limit-rate 5M", text: $m.advText, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(2...6)
                    .textFieldStyle(.roundedBorder)
                    .environment(\.layoutDirection, .leftToRight)
                CommandHistory(list: m.ytdlpHistory, ffmpeg: false)
                Link(L("כל הפרמטרים של yt-dlp ↗", "All yt-dlp parameters ↗"),
                     destination: URL(string: "https://github.com/yt-dlp/yt-dlp#usage-and-options")!)
                    .font(.callout)
            }

            let x = m.ytdlpExtra
            if !x.removed.isEmpty {
                Label(L("הושמטו כי האפליקציה מנהלת אותם בעצמה: \u{2066}\(x.removed.joined(separator: " "))\u{2069}",
                        "Left out because the app handles them itself: \(x.removed.joined(separator: " "))"),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if !x.args.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("מה שיתווסף לפקודה", "Added to the command")).font(.headline)
                    CodeText(text: "yt-dlp … " + shellJoin(x.args))
                }
            }
        }
    }
}

struct AdvRow: View {
    let o: AdvOption
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(o.title).fontWeight(.medium)
                Text(o.help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(o.flags).font(.caption.monospaced()).foregroundStyle(.tertiary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Spacer(minLength: 12)
            control
        }
    }

    @ViewBuilder private var control: some View {
        switch o.kind {
        case .toggle:
            Toggle("", isOn: m.advBool(o.id)).toggleStyle(.switch).labelsHidden()
        case .text(let placeholder):
            HStack(spacing: 8) {
                if o.id == "format", let rows = m.info?.formatRows, !rows.isEmpty {
                    Button(L("בחר מהסרטון…", "Choose…")) { m.showFormats = true }
                        .popover(isPresented: $m.showFormats) {
                            FormatPicker(rows: rows, value: m.advString("format"))
                                .environment(\.layoutDirection, .leftToRight)
                        }
                }
                TextField(placeholder, text: m.advString(o.id))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 170)
                    .environment(\.layoutDirection, .leftToRight)
            }
        case .choice(let options):
            Picker("", selection: m.advString(o.id)) {
                Text(L("רגיל", "Default")).tag("")
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(width: 120)
        }
    }
}

/// The video's real formats; click a video row and an audio row (or one row that has both).
struct FormatPicker: View {
    let rows: [FormatRow]
    @Binding var value: String

    private var chosen: Set<String> { Set(value.split(separator: "+").map(String.init)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("לחץ על שורת וידאו ועל שורת אודיו. הן יתחברו לקובץ אחד.",
                   "Click a video row and an audio row. They'll be joined into one file."))
                .font(.callout).foregroundStyle(.secondary).padding(12)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 0) {
                    GridRow {
                        ForEach(["ID", "", L("רזולוציה", "Resolution"), "FPS", L("וידאו", "Video"), L("אודיו", "Audio"),
                                 "kbps", L("גודל", "Size"), ""], id: \.self) { Text($0).font(.caption.weight(.semibold)) }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    ForEach(rows.reversed()) { r in
                        GridRow {
                            Text(r.id).fontWeight(.semibold)
                            Text(r.ext)
                            Text(r.res)
                            Text(r.fps.map(String.init) ?? "")
                            Text(r.vcodec)
                            Text(r.acodec)
                            Text(r.kbps.map(String.init) ?? "")
                            Text(r.size.map { fileSize($0) } ?? "")
                            Text(r.note).foregroundStyle(.secondary)
                        }
                        .font(.system(.callout, design: .monospaced))
                        .padding(.vertical, 5)
                        .background(chosen.contains(r.id) ? Color.accentColor.opacity(0.22) : Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { pick(r) }
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .frame(width: 720, height: 420)
    }

    private func pick(_ r: FormatRow) {
        if r.kind == .both { value = chosen.contains(r.id) ? "" : r.id; return }
        let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var video = value.split(separator: "+").map(String.init).first { byId[$0]?.kind == .video }
        var audio = value.split(separator: "+").map(String.init).first { byId[$0]?.kind == .audio }
        if r.kind == .video { video = video == r.id ? nil : r.id } else { audio = audio == r.id ? nil : r.id }
        value = [video, audio].compactMap { $0 }.joined(separator: "+")
    }
}

struct FFmpegPane: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("כשההורדה מסתיימת, ffmpeg מעבד את הקובץ ושומר אותו כקובץ חדש לידו.",
                   "When the download finishes, ffmpeg processes the file and saves the result as a new file next to it."))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                RecipeCard(title: L("בלי עיבוד", "No processing"), help: L("הקובץ נשמר כמו שירד.", "The file is kept as downloaded."),
                           selected: m.ffRecipe.isEmpty) { m.ffRecipe = "" }
                ForEach(ffRecipes.filter { $0.make(m.kind, m.audioFormat) != nil && ProcessInfo.processInfo.environment["YTD_ADVCOMPACT"] == nil }) { r in
                    RecipeCard(title: r.title, help: r.help, selected: m.ffRecipe == r.id) { m.ffRecipe = r.id }
                }
                RecipeCard(title: L("פקודה משלך", "Your own command"),
                           help: L("כל מה ש-ffmpeg יודע לעשות: פילטרים, קודקים, חיתוך, מיפוי ערוצים.",
                                   "Anything ffmpeg can do: filters, codecs, trimming, stream mapping."),
                           selected: m.ffRecipe == "custom") { m.ffRecipe = "custom" }
            }

            if m.ffRecipe == "custom" {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("הפרמטרים שבין הקובץ שירד לקובץ החדש. אפשר גם להדביק פקודה שלמה: הקלט והפלט יוחלפו לבד.",
                           "The parameters between the downloaded file and the new one. You can also paste a whole command: its input and output are replaced automatically."))
                        .font(.callout).foregroundStyle(.secondary)
                    TextField("-vf hflip -c:v h264_videotoolbox -q:v 60 -c:a copy", text: $m.ffCustom, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(2...6)
                        .textFieldStyle(.roundedBorder)
                        .environment(\.layoutDirection, .leftToRight)
                    CommandHistory(list: m.ffHistory, ffmpeg: true)
                    HStack(spacing: 10) {
                        Text(L("סוג הקובץ החדש", "New file type"))
                        TextField(L("כמו המקור", "Same as source"), text: $m.ffExt)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                            .environment(\.layoutDirection, .leftToRight)
                        Spacer()
                        Link(L("התיעוד של ffmpeg ↗", "ffmpeg documentation ↗"),
                             destination: URL(string: "https://ffmpeg.org/ffmpeg.html")!)
                    }
                    .font(.callout)
                }
            }

            if !m.ffRecipe.isEmpty {
                Toggle(L("שמור גם את הקובץ המקורי", "Also keep the original file"), isOn: $m.ffKeep)
                if let step = m.ffStep {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("הפקודה שתרוץ", "The command that will run")).font(.headline)
                        CodeText(text: "ffmpeg -i 'video.mp4' \(shellJoin(step.args)) 'video [\(step.tag)].\(step.ext.isEmpty ? "mp4" : step.ext)'")
                    }
                } else if m.ffRecipe == "custom" {
                    Text(L("כתוב פרמטרים כדי להפעיל.", "Type some parameters to turn this on.")).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Recent and pinned commands under a command field: click to use, pin to keep on top, x to forget.
struct CommandHistory: View {
    let list: [SavedCommand]
    let ffmpeg: Bool
    @EnvironmentObject var m: AppModel

    var body: some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("פקודות אחרונות", "Recent commands")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(m.sortedCommands(list)) { c in
                    HStack(spacing: 8) {
                        Button { m.useCommand(c, ffmpeg: ffmpeg) } label: {
                            HStack(spacing: 6) {
                                Text(c.text).lineLimit(1).truncationMode(.middle)
                                if !c.ext.isEmpty { Text("→ .\(c.ext)").foregroundStyle(.secondary) }
                                Spacer(minLength: 0)
                            }
                            .font(.system(.callout, design: .monospaced))
                            .environment(\.layoutDirection, .leftToRight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("השתמש בפקודה הזו", "Use this command"))
                        Button { m.togglePin(c, ffmpeg: ffmpeg) } label: { Image(systemName: c.pinned ? "pin.fill" : "pin") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(c.pinned ? Color.accentColor : .secondary)
                            .help(c.pinned ? L("בטל הצמדה", "Unpin") : L("הצמד למעלה", "Pin to the top"))
                        Button { m.forget(c, ffmpeg: ffmpeg) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help(L("מחק מההיסטוריה", "Remove from history"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: UI.small).fill(Color.primary.opacity(c.pinned ? 0.07 : 0.035)))
                }
            }
        }
    }
}

struct RecipeCard: View {
    let title: String
    let help: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: UI.card).fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sparkle (standalone build)

#if STANDALONE
/// Updates of the standalone app: Sparkle reads the appcast (Info.plist `SUFeedURL`, a GitHub release asset),
/// checks the EdDSA signature against `SUPublicEDKey`, replaces the app and reopens it. YTD's own check shows the
/// "version X is out" line; pressing it opens Sparkle's window. Sparkle's own scheduled checks are off.
@MainActor
enum AppUpdater {
    final class Delegate: NSObject, SPUUpdaterDelegate {
        /// Test hook: YTD_FEED=<url> reads another appcast (a local one in tests).
        func feedURLString(for updater: SPUUpdater) -> String? { ProcessInfo.processInfo.environment["YTD_FEED"] }
    }
    static let delegate = Delegate()
    static var controller: SPUStandardUpdaterController?

    static func start() {
        let env = ProcessInfo.processInfo.environment
        // test runs leave Sparkle alone unless a test feed is given
        guard env["YTD_SNAPSHOT"] == nil || env["YTD_FEED"] != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
        if env["YTD_SPARKLECHECK"] != nil {          // test hook: open Sparkle's check after 3s
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { check() }
        }
    }

    static func check() { controller?.checkForUpdates(nil) }
}
#endif

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared?.killAll() }
        clearCookieFiles()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let m = AppModel.shared, m.hasActive else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = L("יש הורדות פעילות", "Downloads are in progress")
            alert.informativeText = L("לצאת ולבטל אותן?", "Quit and cancel them?")
            alert.addButton(withTitle: L("המשך להוריד", "Keep downloading"))
            alert.addButton(withTitle: L("צא", "Quit"))
            if alert.runModal() == .alertSecondButtonReturn {
                m.saveHistory()
                m.cancelAll()
                return .terminateNow
            }
            return .terminateCancel
        }
    }
}

@main
struct YTDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    init() {
        // Test hook: a test build may carry its test environment inside (Contents/Resources/ytd-test-env,
        // KEY=VALUE lines; build.sh YTD_TEST_ENV), so it stays a test run even when Sparkle reopens it after an
        // update without any environment. Real builds don't have the file.
        if let p = Bundle.main.path(forResource: "ytd-test-env", ofType: nil),
           let text = try? String(contentsOfFile: p, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let kv = line.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { setenv(kv[0], kv[1], 1) }
            }
        }
    }

    var body: some Scene {
        Window("YTD", id: "main") {
            ContentView()
                .environmentObject(model)
                .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
                .environment(\.locale, Locale(identifier: model.isRTL ? "he" : "en"))
        }
        .defaultSize(width: 760, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {}
            #if STANDALONE
            CommandGroup(after: .appInfo) {
                Button(L("בדוק אם יש עדכונים…", "Check for Updates…")) { AppUpdater.check() }
            }
            #endif
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environment(\.layoutDirection, model.isRTL ? .rightToLeft : .leftToRight)
                .environment(\.locale, Locale(identifier: model.isRTL ? "he" : "en"))
        }
    }
}
