// External tools, process runner, language, What's new, time & link helpers.

import Foundation
import Network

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

struct RunResult: Sendable {
    var status: Int32
    var out: String
    var err: String
}

/// Splits a byte stream into lines (on \n or \r). Always used from one serial queue.
final class LineReader: @unchecked Sendable {
    private var buffer = Data()
    private var scanned = 0          // bytes already searched, so one very long line (a big playlist's JSON) stays fast
    private let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }

    func feed(_ data: Data) {
        buffer.append(data)
        var start = buffer.startIndex
        var from = start + scanned
        while let i = buffer[from...].firstIndex(where: { $0 == 10 || $0 == 13 }) {
            if i > start { handler(String(decoding: buffer[start..<i], as: UTF8.self)) }
            start = i + 1
            from = start
        }
        if start > buffer.startIndex { buffer = Data(buffer[start...]) }
        scanned = buffer.count
    }

    func flush() {
        if !buffer.isEmpty {
            handler(String(decoding: buffer, as: UTF8.self))
            buffer.removeAll()
            scanned = 0
        }
    }
}

/// Thread-safe box for capturing mutable values across process callbacks.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: T) { lock.lock(); value = newValue; lock.unlock() }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

/// Runs a process; streams lines to `onLine` (on a serial background queue) and returns stdout/stderr.
/// Pass `captureOut: false` for long downloads that stream progress via `onLine` so stdout isn't buffered in RAM.
/// Uses POSIX DispatchSource read sources on one serial queue: deterministic EOF, zero NSFileHandle exceptions, zero races.
func runProcess(_ exe: String, _ args: [String],
                captureOut: Bool = true,
                maxErrBytes: Int = 512 * 1024,
                started: ((Process) -> Void)? = nil,
                onLine: (@Sendable (String, Bool) -> Void)? = nil) async -> RunResult {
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
        let state = LockedBox((out: "", err: "", outEOF: false, errEOF: false, exited: false, status: Int32(0), resumed: false))

        let outReader = LineReader { l in
            if captureOut { state.withLock { $0.out += l + "\n" } }
            onLine?(l, false)
        }
        let errReader = LineReader { l in
            state.withLock { s in
                s.err += l + "\n"
                if s.err.utf8.count > maxErrBytes { s.err = String(s.err.suffix(maxErrBytes / 2)) }
            }
            onLine?(l, true)
        }

        func maybeFinish() {
            let done: (Bool, RunResult) = state.withLock { s in
                guard s.exited, s.outEOF, s.errEOF, !s.resumed else { return (false, RunResult(status: 0, out: "", err: "")) }
                s.resumed = true
                return (true, RunResult(status: s.status, out: s.out, err: s.err))
            }
            if done.0 { cont.resume(returning: done.1) }
        }

        func makeReaderSource(handle: FileHandle, reader: LineReader, isErr: Bool) -> DispatchSourceRead {
            let fd = handle.fileDescriptor
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            var buf = [UInt8](repeating: 0, count: 16384)
            src.setEventHandler {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    reader.feed(Data(buf[0..<n]))
                } else {
                    reader.flush()
                    src.cancel()
                }
            }
            src.setCancelHandler {
                try? handle.close()
                state.withLock { if isErr { $0.errEOF = true } else { $0.outEOF = true } }
                maybeFinish()
            }
            return src
        }

        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            queue.async {
                state.withLock { s in s.exited = true; s.status = status }
                maybeFinish()
            }
        }
        do {
            try p.run()
            // Close parent's write ends so read sources see EOF as soon as the child exits
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            // Create DispatchSources only after p.run() succeeds (releasing a never-resumed DispatchSource traps in libdispatch)
            let outSrc = makeReaderSource(handle: outPipe.fileHandleForReading, reader: outReader, isErr: false)
            let errSrc = makeReaderSource(handle: errPipe.fileHandleForReading, reader: errReader, isErr: true)
            outSrc.resume()
            errSrc.resume()
            started?(p)
        } catch {
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            cont.resume(returning: RunResult(status: -1, out: "", err: error.localizedDescription))
        }
    }
}

/// Terminates child processes first (synchronously, before the parent dies and children reparent to launchd),
/// then terminates the parent process.
func killTree(_ p: Process, signal: String = "-TERM") {
    let pid = p.processIdentifier
    guard pid > 0 else { return }
    let k = Process()
    k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    k.arguments = [signal, "-P", "\(pid)"]
    k.standardOutput = FileHandle.nullDevice
    k.standardError = FileHandle.nullDevice
    if (try? k.run()) != nil {
        k.waitUntilExit()
    }
    if p.isRunning {
        if signal == "-INT" { p.interrupt() } else { p.terminate() }
    }
}

// MARK: - Language

/// Interface language: Hebrew or English. Default follows the system language.
enum Lang {
    private static let lock = NSLock()
    private static var _hebrew = true
    static var hebrew: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _hebrew }
        set { lock.lock(); _hebrew = newValue; lock.unlock() }
    }
    static func resolve(_ setting: String) -> Bool {
        switch setting {
        case "he": return true
        case "en": return false
        default: return (Locale.preferredLanguages.first ?? "en").hasPrefix("he")
        }
    }
}

func L(_ he: String, _ en: String) -> String { Lang.hebrew ? he : en }

// MARK: - Version comparison

/// "1.0.10" is newer than "1.0.9"; also handles CalVer like "2026.12.12" vs "2026.02.04".
func isNewerVersion(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }
    let y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0
        let q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}

/// "1.2.2 1797765098" (version, build time): the later version, and for the same version the later build.
func isNewerStamp(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: " ").map(String.init), y = b.split(separator: " ").map(String.init)
    guard let va = x.first, let vb = y.first else { return false }
    if va != vb { return isNewerVersion(va, than: vb) }
    return (x.count > 1 ? Int(x[1]) ?? 0 : 0) > (y.count > 1 ? Int(y[1]) ?? 0 : 0)
}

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
            .sorted { isNewerVersion($0.version, than: $1.version) }      // newest first
    }
    static var bundled: [WhatsNewVersion] {
        guard let p = Bundle.main.path(forResource: "whatsnew", ofType: "json"),
              let d = FileManager.default.contents(atPath: p) else { return [] }
        return decode(d)
    }
    /// Versions after `after` (nil = none) up to and including `upTo`.
    static func between(_ list: [WhatsNewVersion], after: String?, upTo: String) -> [WhatsNewVersion] {
        list.filter { v in !isNewerVersion(v.version, than: upTo) && (after.map { a in isNewerVersion(v.version, than: a) } ?? true) }
    }
}

// MARK: - Time helpers

/// Longer than any video (over 100 days): a phone number or an id pasted by mistake, not a time.
private let longestTime = 10_000_000.0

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
        return total < longestTime ? total : nil
    }
    if s.range(of: #"^[0-9]+(\.[0-9]+)?(:[0-9]+(\.[0-9]+)?){0,2}$"#, options: .regularExpression) != nil {
        let total = s.split(separator: ":").reduce(0.0) { $0 * 60 + Double($1)! }
        return total < longestTime ? total : nil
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
        let total = n(0..<(d.count - 4)) * 3600 + n((d.count - 4)..<(d.count - 2)) * 60 + n((d.count - 2)..<d.count)
        return total < longestTime ? total : nil
    }
    return parseTime(raw)
}

/// How a clip time is shown in its field: 00:12, 01:45, 1:30:00 (fractions of a second are kept).
func fieldTime(_ exact: Double) -> String {
    let t = (exact * 1000).rounded() / 1000       // rounded before it is split, so 59.9999 is 01:00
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

final class Flag: @unchecked Sendable { var on = false }
final class ProcBox: @unchecked Sendable { var p: Process? }

// MARK: - Links

/// "http://m.youtube.com/@Name" → "https://www.youtube.com/@Name/videos": one address for a channel, however it was written.
private func channelVideos(_ home: Substring) -> String {
    "https://www.youtube.com/" + home.split(separator: "/", omittingEmptySubsequences: true).dropFirst(2).joined(separator: "/") + "/videos"
}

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
    // A channel's home page lists tabs, not videos → go straight to its videos. A shared link carries "?si=…" too.
    if l.range(of: #"^https?://(www\.|m\.)?youtube\.com/(@[^/?#]+|channel/[^/?#]+|c/[^/?#]+|user/[^/?#]+)(/featured|/home)?/?([?#].*)?$"#,
               options: .regularExpression) != nil,
       let home = l.range(of: #"^https?://[^/]+/(@[^/?#]+|(channel|c|user)/[^/?#]+)"#, options: .regularExpression) {
        l = channelVideos(l[home])
    }
    // …and so does the old short address, youtube.com/Name
    if let r = l.range(of: #"^https?://(www\.|m\.)?youtube\.com/[A-Za-z0-9_.-]+(?=/?([?#].*)?$)"#, options: .regularExpression),
       let name = l[r].split(separator: "/").last.map({ $0.lowercased() }),
       !["watch", "playlist", "shorts", "live", "embed", "results", "feed", "hashtag", "clip", "gaming", "premium", "music", "movies",
         "trending", "channel", "c", "user", "v", "redirect", "attribution_link", "post", "youtube.com", "www.youtube.com", "m.youtube.com"].contains(name) {
        l = channelVideos(l[r])
    }
    return l
}

/// The same video, however its link is written (youtu.be/…, shorts/…, with a time or a list): one key.
func videoKey(_ link: String) -> String {
    let re = try! NSRegularExpression(pattern: #"^https?://(?:www\.|m\.|music\.)?(?:youtube\.com/(?:watch\?(?:[^#]*&)?v=|shorts/|live/|embed/|v/)|youtu\.be/)([A-Za-z0-9_-]{6,})"#)
    guard let m = re.firstMatch(in: link, range: NSRange(link.startIndex..., in: link)), let r = Range(m.range(at: 1), in: link) else { return link }
    return "youtube " + link[r]
}

/// Every link in a text, in order, each video once. A text with one link gives what `normalizeLink` gives.
func linksIn(_ raw: String) -> [String] {
    // the same text twice in a row, whatever it ends with ("…/https://…")
    let text = raw.trimmed.replacingOccurrences(of: #"^(https?://\S+?)(?:\s*\1)+$"#, with: "$1", options: .regularExpression)
        // links that were pasted one right after the other, or with only a comma between them
        .replacingOccurrences(of: #"[,;|](?=https?://)"#, with: " ", options: .regularExpression)
        .replacingOccurrences(of: #"([A-Za-z0-9_-])(?=https?://)"#, with: "$1 ", options: .regularExpression)
    let re = try! NSRegularExpression(pattern: #"https?://[^\s<>"']+|(?<!\S)(?:www\.|m\.)?(?:youtube\.com|youtu\.be)/[^\s<>"']+"#)
    let found = re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { normalizeLink(String(text[Range($0.range, in: text)!])) }
    var seen = Set<String>()
    return (found.isEmpty ? [normalizeLink(text)] : found).compactMap { $0 }.filter { seen.insert(videoKey($0)).inserted }
}

/// The link field went from `before` to `after`: was the link that is already there pasted into it again (after it, before it or
/// in the middle of it)? → what was pasted, which is all the field should hold; nil = something else was typed or pasted.
func pastedAgain(_ before: String, _ after: String) -> String? {
    let b = Array(before), a = Array(after), n = a.count - b.count, keys = linksIn(before).map(videoKey)
    guard n > 0, !keys.isEmpty else { return nil }
    for k in 0...b.count {
        if k > 0, a[k - 1] != b[k - 1] { return nil }
        guard a[(k + n)...].elementsEqual(b[k...]) else { continue }
        let pasted = String(a[k..<(k + n)]).trimmed
        if pasted == before.trimmed || (pasted.split(whereSeparator: \.isWhitespace).allSatisfy { looksLikeURL(String($0)) } && linksIn(pasted).map(videoKey) == keys) { return pasted }
    }
    return nil
}

// MARK: - Searching the list

/// Every word of the search is somewhere in the text. Letter case, vowel points and quote marks don't matter.
func matchesSearch(_ query: String, _ text: String) -> Bool {
    func plain(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"[\x{05BE}\x{2010}-\x{2015}-]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\x{0591}-\x{05C7}"'`\x{05F3}\x{05F4}\x{2018}-\x{201F}]"#, with: "", options: .regularExpression)
    }
    let t = plain(text)
    return plain(query).split(whereSeparator: \.isWhitespace).allSatisfy { t.contains($0) }
}

/// "אנגלית" for "en", in the app's language.
func languageName(_ code: String) -> String {
    let c = code.hasSuffix("-orig") ? String(code.dropLast(5)) : code
    return Locale(identifier: Lang.hebrew ? "he" : "en").localizedString(forIdentifier: c) ?? c
}

func isYouTube(_ url: String) -> Bool { url.contains("youtube.com") || url.contains("youtu.be") }
