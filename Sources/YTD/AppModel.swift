// Main application state, settings, updates, What's new, preview fetching, queue, history, Dock icon.

import SwiftUI
import AppKit
import UserNotifications
import CryptoKit

// MARK: - Dock icon while downloading

/// Static background of the Dock icon (cached once at 256×256 — same geometry as Sources/makeicon.swift).
private let dockBaseIcon: NSImage = {
    NSImage(size: NSSize(width: 256, height: 256), flipped: false) { _ in
        let t = NSAffineTransform(); t.scale(by: 0.25); t.concat()
        func rounded(_ r: NSRect, _ rad: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad) }
        let body = NSRect(x: 100, y: 100, width: 824, height: 824)
        let red1 = NSColor(red: 1.0, green: 0.20, blue: 0.20, alpha: 1)
        let red2 = NSColor(red: 0.80, green: 0.0, blue: 0.05, alpha: 1)
        NSColor(white: 0.98, alpha: 1).setFill(); rounded(body, 185).fill()
        let edge = rounded(body.insetBy(dx: 1, dy: 1), 184); edge.lineWidth = 2
        NSColor(white: 0, alpha: 0.08).setStroke(); edge.stroke()
        let screen = NSRect(x: 190, y: 330, width: 644, height: 450)
        NSGradient(colors: [red1, red2])!.draw(in: rounded(screen, 130), angle: -90)
        red2.setFill(); rounded(NSRect(x: 330, y: 245, width: 364, height: 44), 22).fill()
        return true
    }
}()

/// The app icon (same geometry as Sources/makeicon.swift — keep the two in step), drawn live for the Dock.
/// `fill`: 0…1 how much of the arrow is filled (top → bottom, the way a download flows); nil = no progress
/// known, then a soft band of light runs down the arrow (`phase` 0…1).
func dockIcon(fill: Double?, phase: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
        dockBaseIcon.draw(in: rect)
        let t = NSAffineTransform(); t.scale(by: 0.25); t.concat()      // drawn in the 1024 space of makeicon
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
        let screen = NSRect(x: 190, y: 330, width: 644, height: 450)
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
        return true
    }
}

// MARK: - App model

@MainActor
final class AppModel: ObservableObject {
    static var shared: AppModel?

    // input
    @Published var url = "" {
        didSet {
            guard !settling, url.trimmed != oldValue.trimmed else { return }
            // the link that is already here was pasted again: it stays once
            if let once = pastedAgain(oldValue, url) {
                if oldValue == autoFilled { askAboutAutoPaste() }
                let twice = url, same = once == oldValue.trimmed
                // (not at once: SwiftUI wouldn't redraw a field whose text came back to what it was)
                DispatchQueue.main.async { [self] in
                    guard url == twice else { return }
                    settling = same                  // the same text: what was read about it stays
                    url = once
                    settling = false
                }
                return
            }
            if url != autoFilled { autoFilled = nil }
            // a pasted yt-dlp command: its parameters go to Advanced, its link stays here
            if let first = shellSplit(url).first, isYtdlpName(first) {
                let c = splitCommand(url)
                advText = c.params
                commandLink = c.link.flatMap { linksIn($0).first }
                url = c.link ?? ""
                return
            }
            if url.contains(where: \.isNewline) {          // the field has one line
                url = url.trimmed.replacingOccurrences(of: #"\s*[\r\n]+\s*"#, with: " ", options: .regularExpression)
                return
            }
            if !url.trimmed.isEmpty { files = [] }
            scheduleFetch()
        }
    }
    private var settling = false
    /// The text YTD put in the field by itself, for as long as it is there.
    private var autoFilled: String?
    /// Links that were copied fill in by themselves (Settings › Pasting).
    @Published var autoPaste = true { didSet { save("autoPaste", autoPaste); if !autoPaste { autoPasteQuestion = false } } }
    /// "Keep it" was answered: never asked again.
    private var autoPasteKept = false
    /// The user pasted a link that YTD had already filled in: do they want it to?
    @Published var autoPasteQuestion = false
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
        case afterRecording(String)      // waits for a live recording: yt-dlp can't be replaced while it records
    }
    /// A live recording is running. It can take hours, so nothing may wait for it.
    var liveRecording: Bool { jobs.contains { $0.info.isLive && $0.process?.isRunning == true } }
    /// When a download last failed. The offer to take yt-dlp from GitHub shows only within an hour of one.
    @Published var lastFailure: Date? { didSet { if let t = lastFailure { save("lastFailure", t.timeIntervalSince1970) } } }
    var failedRecently: Bool { lastFailure.map { Date().timeIntervalSince($0) < 3600 } ?? false }
    private var lastFailureCheck: Date?
    private var githubAfterRecording = false
    @Published var githubBannerHidden = false
    @Published var githubInstalling = false
    @Published var githubJustInstalled = false
    /// A development build of yt-dlp that may already have the fix.
    struct Nightly: Equatable { enum State { case offered, installing, failed }; var tag: String; var state = State.offered }
    @Published var nightly: Nightly?
    private var lastNightlyCheck: Date?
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
            if let link = c.link { commandLink = linksIn(link).first; url = link; advText = c.params }
        }
    }
    /// The link of a pasted yt-dlp command: parts of the command may be meant for it alone.
    private var commandLink: String?

    /// A part of a video (--download-sections) or a fixed file name in Advanced belongs to the video it was given for. It goes
    /// when that one's download starts, when another link takes its place, and when YTD opens.
    private func dropOneVideoParameters() {
        commandLink = nil
        let p = forOneVideo(parseYtdlpArgs(advText).args)
        if !p.once.isEmpty { advText = shellJoin(p.lasting) }
    }
    @Published var ffRecipe = "" { didSet { save("ffRecipe", ffRecipe) } }
    @Published var ffCustom = "" { didSet { save("ffCustom", ffCustom) } }
    @Published var ffExt = "" { didSet { save("ffExt", ffExt) } }
    @Published var ffKeep = true { didSet { save("ffKeep", ffKeep) } }
    @Published var ytdlpHistory: [SavedCommand] = [] { didSet { saveCommands("ytdlpHistory", ytdlpHistory) } }
    @Published var ffHistory: [SavedCommand] = [] { didSet { saveCommands("ffHistory", ffHistory) } }
    /// The size a "small" file may have, in megabytes, as typed.
    @Published var ffSize = "25" { didSet { save("ffSize", ffSize) } }
    @Published var playlist: PlaylistInfo?
    @Published var wholePlaylist = false
    /// The playlist's videos that aren't wanted, by link.
    @Published var skipped: Set<String> = []
    @Published var showPicker = false
    /// The language to hear the video in; nil = the original.
    @Published var audioLang: String?
    /// Files on this Mac to work on, instead of a link.
    @Published var files: [LocalFile] = []
    @Published var chosenFileRecipe = "mp4" { didSet { save("fileRecipe", chosenFileRecipe) } }
    /// The problem report that is open, if any.
    @Published var report: ReportTarget?
    private var playlistTask: Task<Void, Never>?
    @Published var useRanges = false
    @Published var ranges = [TimeRange()]

    // queue
    @Published var jobs: [Job] = []
    private var nextEnqueueOrder = 0
    private var enqueueOrders: [UUID: Int] = [:]

    // tools
    @Published var missing: [String] = []
    @Published var installing = false
    @Published var installLine = ""
    @Published var updating = false
    @Published var version = ""
    @Published var updateNote = ""

    // settings
    @Published var outputDir: String { didSet { save("outputDir", outputDir) } }
    @Published var cookiesBrowser: String {
        didSet {
            save("cookiesBrowser", cookiesBrowser)
            cachedProfiles = browserProfiles(cookiesBrowser)
        }
    }
    /// Which profile to sign in with, per browser.
    @Published var cookiesProfiles: [String: String] = [:] { didSet { save("cookiesProfiles", cookiesProfiles) } }
    /// Why the last attempt to read the browser account failed (nil = it worked or wasn't tried).
    @Published var cookieProblem: String?
    /// Cached browser/profile detection so SettingsView doesn't hit disk on every re-render.
    @Published var cachedInstalledBrowsers: [(id: String, name: String)] = []
    @Published var cachedProfiles: [BrowserProfile] = []
    @Published var autoUpdate: Bool { didSet { save("autoUpdate", autoUpdate) } }
    /// "system", "he" or "en"
    @Published var language: String {
        didSet { save("language", language); Lang.hebrew = Lang.resolve(language) }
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
    /// The keyboard shortcut that works in every program (off unless it was switched on).
    @Published var shortcutOn = false { didSet { save("shortcutOn", shortcutOn); applyShortcut() } }
    @Published var shortcut = Shortcut.standard { didSet { save("shortcut", [shortcut.keyCode, shortcut.modifiers]); applyShortcut() } }
    @Published var shortcutTaken = false        // another program has it
    /// "system", "light" or "dark"
    @Published var appearance: String { didSet { save("appearance", appearance); applyAppearance() } }
    func applyAppearance() {
        switch appearance {
        case "light": NSApp?.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp?.appearance = NSAppearance(named: .darkAqua)
        default: NSApp?.appearance = nil
        }
    }

    var reading = false                  // the details of links that wait in the queue
    private var fetchTask: Task<Void, Never>?
    var fetchProcess: Process?
    private var awakeToken: NSObjectProtocol?
    var lastForcedUpdate = Date.distantPast
    private var updateTask: Task<Void, Never>?
    var lastPasteboardChange = -1
    private var forcedUpdateThisSession = false
    var bridgeTimer: Timer?
    var openMain: (() -> Void)?      // opens the main window, also after it was closed (set by the window itself)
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
        ffSize = d.string(forKey: "ffSize") ?? "25"
        chosenFileRecipe = d.string(forKey: "fileRecipe") ?? "mp4"
        if let s = d.array(forKey: "shortcut") as? [Int], s.count == 2 { shortcut = Shortcut(keyCode: s[0], modifiers: s[1]) }
        shortcutOn = d.bool(forKey: "shortcutOn")
        autoPaste = d.object(forKey: "autoPaste") as? Bool ?? true
        autoPasteKept = d.bool(forKey: "autoPasteKept")
        ytdlpHistory = d.data(forKey: "ytdlpHistory").flatMap { try? JSONDecoder().decode([SavedCommand].self, from: $0) } ?? []
        ffHistory = d.data(forKey: "ffHistory").flatMap { try? JSONDecoder().decode([SavedCommand].self, from: $0) } ?? []
        if let t = d.object(forKey: "lastFailure") as? Double { lastFailure = Date(timeIntervalSince1970: t) }
        if let f = ProcessInfo.processInfo.environment["YTD_FAILEDAGO"], let secs = Double(f) { lastFailure = Date().addingTimeInterval(-secs) }   // test hook
        cachedInstalledBrowsers = detectInstalledBrowsers()
        cachedProfiles = browserProfiles(cookiesBrowser)
        AppModel.shared = self
        DispatchQueue.main.async { [weak self] in self?.applyAppearance() }
    }

    func refreshBrowserLists() {
        cachedInstalledBrowsers = detectInstalledBrowsers()
        cachedProfiles = browserProfiles(cookiesBrowser)
    }

    func save(_ key: String, _ value: Any) {
        // Test runs (YTD_SNAPSHOT) must never overwrite the user's saved choices
        guard ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] == nil else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    var currentOptions: DownloadOptions {
        var o = DownloadOptions(kind: kind, maxHeight: maxHeight, codec: codec, audioFormat: audioFormat,
                                subs: wantSubs, thumb: wantThumb, infoFile: wantInfo,
                                maxH264: info?.maxH264 ?? 1080, videoMax: info?.maxHeight)
        o.embed = embedMeta
        o.audioLang = audioLang
        o.subLangs = info?.subtitleTracks(auto: true)
        let x = ytdlpExtra.args
        o.extra = x.isEmpty ? nil : x
        o.ffmpeg = ffStep
        return o
    }
    /// The same choices for a video whose details aren't known yet (they describe the one in the link field).
    var optionsForOthers: DownloadOptions {
        var o = currentOptions
        o.maxH264 = 1080; o.videoMax = nil; o.subLangs = nil; o.audioLang = nil
        let x = withoutFixedName(o.extra ?? [])
        o.extra = x.isEmpty ? nil : x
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

    var ffStep: FFStep? { step(ffRecipe, kind, audioFormat, keep: ffKeep) }

    func step(_ recipe: String, _ kind: MediaKind, _ audioFormat: AudioFormat, keep: Bool) -> FFStep? {
        if recipe == "custom" {
            let p = parseFFmpegArgs(ffCustom)
            guard !p.args.isEmpty else { return nil }
            let e = ffExt.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return FFStep(args: p.args, ext: e.isEmpty ? (p.ext ?? "") : e.lowercased(), tag: "ffmpeg", keepOriginal: keep)
        }
        guard let r = ffRecipes.first(where: { $0.id == recipe }), let made = r.make(kind, audioFormat) else { return nil }
        return FFStep(args: made.args, ext: made.ext, tag: r.tag, keepOriginal: keep, sizeMB: r.id == "small" ? sizeLimit(ffSize) : nil)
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
        if (files.isEmpty ? ffRecipe : fileRecipe) == "custom", let step = step("custom", .video, .m4a, keep: true) { remember(shellJoin(step.args), ext: step.ext, in: &ffHistory) }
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
        let list = cachedProfiles.isEmpty ? browserProfiles(cookiesBrowser) : cachedProfiles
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

    var rangesValid: Bool { !useRanges || info?.isLive == true || several || ranges.allSatisfy { rangeProblem($0) == nil } }

    /// Enter works as soon as there's a link: if info is still loading, the download starts when it arrives.
    var canDownload: Bool {
        if !files.isEmpty { return missing.isEmpty && files.allSatisfy { fileStep($0) != nil } }
        if downloadsPlaylist && chosen.isEmpty { return false }
        return missing.isEmpty && rangesValid && fetchError == nil
            && (info != nil || fetching || several || downloadsPlaylist || (link == nil && !url.trimmed.isEmpty))
    }

    // MARK: launch

    private var launched = false

    func onLaunch() {
        // the window appears again when it was closed while downloads kept running: everything is already set up
        guard !launched else { checkClipboard(); return }
        launched = true
        dropOneVideoParameters()
        #if STANDALONE
        AppUpdater.start()
        #endif
        clearCookieFiles(onlyStale: true)
        loadHistory()
        checkTools()
        if let arg = CommandLine.arguments.dropFirst().first(where: looksLikeURL) { url = arg }
        checkClipboard()
        watchPasting()
        startBridge()
        applyShortcut()
        refreshResolvePlugin()
        offerWhatsNewAfterUpdate()

        // Run quarantine removal BEFORE invoking any bundled tool (yt-dlp/ffmpeg/deno) on first standalone launch.
        Task {
            if Tools.isStandalone { await releaseFromQuarantine() }
            await dropGitHubYtdlpIfCaughtUp()
            version = await currentVersion()
            if let tag = ProcessInfo.processInfo.environment["YTD_NOTYET"] {    // test hook: pretend Homebrew lags behind `tag`
                updateState = .notYet(tag)
                if ProcessInfo.processInfo.environment["YTD_GHINSTALL"] != nil {   // …and press "Update from GitHub"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { AppModel.shared?.installYtdlpFromGitHub() }
                }
            } else if autoUpdate {
                async let u1: Void = checkForUpdateOnLaunch()
                async let u2: Void = checkAppUpdate()
                _ = await (u1, u2)
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared?.checkClipboard() }
        }
        if !isTestRun { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

        runTestHooksIfEnabled()
    }

    private func runTestHooksIfEnabled() {
        guard let prefix = ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] else { return }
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
        if let v = env["YTD_AUTOPASTED"] {      // as if this had been filled in from the clipboard, and then pasted by hand (YTD_PASTEAT: where in the text)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppModel.shared?.fillIn(v) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard let m = AppModel.shared, let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 }) else { return }
                func field(_ v: NSView?) -> NSTextField? { (v as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? v?.subviews.lazy.compactMap(field).first }
                guard let f = field(w.contentView), w.makeFirstResponder(f), let editor = f.currentEditor() as? NSTextView else { return }
                let hadInfo = m.info != nil
                editor.insertText(v, replacementRange: NSRange(location: env["YTD_PASTEAT"].flatMap { Int($0) } ?? (v as NSString).length, length: 0))
                let during = editor.string
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    let t = "PASTED|during=\(during)|field=\(f.currentEditor()?.string ?? f.stringValue)|url=\(m.url)|asks=\(m.autoPasteQuestion)|info=\(hadInfo)→\(m.info != nil)\n"
                    FileHandle.standardError.write(t.data(using: .utf8)!)
                    if let a = env["YTD_ANSWER"] { m.answerAutoPaste(keep: a == "keep") }
                }
            }
        }
        if let v = env["YTD_ADVVALUES"], let d = try? JSONSerialization.jsonObject(with: Data(v.utf8)) as? [String: String] { advValues = d }
        if let v = env["YTD_FF"] { ffRecipe = v }
        if let v = env["YTD_FFSIZE"] { ffSize = v }
        if let v = env["YTD_FILERECIPE"] { chosenFileRecipe = v }
        if let v = env["YTD_FILES"] { addFiles(v.split(separator: "|").map(String.init)) }
        if env["YTD_SHORTCUTON"] != nil { shortcutOn = true }
        if let v = env["YTD_COPIED"] {        // the shortcut, with this on the clipboard (after YTD_COPIEDAT seconds)
            DispatchQueue.main.asyncAfter(deadline: .now() + (env["YTD_COPIEDAT"].flatMap { Double($0) } ?? 2)) { AppModel.shared?.openCopied(v) }
        }
        if let v = env["YTD_SHEET"] {          // opens a panel after the details arrived: "picker" or "report"
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                guard let m = AppModel.shared else { return }
                if v == "picker" { m.showPicker = true } else { m.report = ReportTarget(job: m.jobs.first { $0.state == .failed }) }
            }
        }
        if let v = env["YTD_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), v.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.windows.first { $0.isVisible && $0.frame.height > 200 }?.setContentSize(NSSize(width: v[0], height: v[1])) }
        }
        if let secs = env["YTD_CLOSE"].flatMap({ Double($0) }) {       // closes the window, then says every 2 seconds how many are open
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) {
                NSApp.windows.first { $0.isVisible && $0.frame.height > 200 }?.performClose(nil)
                Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                    MainActor.assumeIsolated { FileHandle.standardError.write("WINDOWS \(NSApp.windows.filter { $0.isVisible && $0.frame.height > 200 }.count)\n".data(using: .utf8)!) }
                }
            }
        }
        if env["YTD_FAKELIST"] != nil {        // a long list, for the search field
            jobs = (1...12).map { i in
                let j = Job(info: VideoInfo(link: "https://example.com/\(i)"), opts: currentOptions, range: nil)
                j.state = i == 2 ? .failed : .done
                j.outdated = i == 2
                j.detail = i == 2 ? L("ההורדה נכשלה", "Download failed") : L("הושלם", "Done")
                return j
            }
        }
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
                if let v = env["YTD_CHOOSE"], let pl = m.playlist {        // the numbers of the videos to take: "2,4"
                    let want = v.split(separator: ",").compactMap { Int($0) }
                    m.choose(Set(pl.entries.enumerated().filter { want.contains($0.offset + 1) }.map(\.element.url)))
                }
                if let v = env["YTD_AUDIOLANG"] { m.audioLang = v }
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

    func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastPasteboardChange else { return }
        lastPasteboardChange = pb.changeCount
        guard let s = pb.string(forType: .string)?.trimmed, !s.isEmpty, s.split(whereSeparator: \.isWhitespace).allSatisfy({ looksLikeURL(String($0)) }) else { return }
        if autoPaste, url.trimmed.isEmpty, files.isEmpty { fillIn(s) }
    }

    private func fillIn(_ s: String) {
        url = s
        autoFilled = url
    }

    private func askAboutAutoPaste() {
        if autoPaste, !autoPasteKept { autoPasteQuestion = true }
    }

    func answerAutoPaste(keep: Bool) {
        if keep { autoPasteKept = true; save("autoPasteKept", true) } else { autoPaste = false }
        autoPasteQuestion = false
    }

    /// ⌘V in the link field with the link YTD filled in. Pasting over the selected text changes nothing in the field, so only
    /// the key tells.
    private func watchPasting() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated {
                // (with a Hebrew keyboard the key may say "ה")
                guard e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                      let c = e.charactersIgnoringModifiers?.lowercased(), c == "v" || c == "ה",
                      let m = AppModel.shared, let filled = m.autoFilled, m.url == filled,
                      (e.window?.firstResponder as? NSTextView)?.string == filled,
                      let s = NSPasteboard.general.string(forType: .string) else { return }
                if linksIn(s).map(videoKey) == linksIn(filled).map(videoKey) { m.askAboutAutoPaste() }
            }
            return e
        }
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
        guard !installed.isEmpty, Self.isNewer(latest, than: installed) else { updateState = .upToDate; return }
        // Homebrew can lag a few hours behind a new release; don't retry the same version on every launch.
        let d = UserDefaults.standard
        if !Tools.isStandalone, d.string(forKey: "pendingTag") == latest,
           Date().timeIntervalSince1970 - d.double(forKey: "pendingTagTime") < 2 * 3600 {
            updateState = .notYet(latest)
            return
        }
        updateState = .updating
        if liveRecording { updateState = .afterRecording(latest); return }
        await update(force: true)
        if Self.isNewer(latest, than: version) {
            if liveRecording {
                updateState = .afterRecording(latest)
            } else if Tools.isStandalone {
                updateState = .githubFailed
            } else {
                save("pendingTag", latest)
                save("pendingTagTime", Date().timeIntervalSince1970)
                updateState = .notYet(latest)
            }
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
            updateState = Self.isNewer(latest, than: installed) ? .available(latest) : .upToDate
        }
    }

    /// Step 2: install the version found in step 1.
    func installUpdate() {
        guard case .available(let latest) = updateState else { return }
        if liveRecording { updateState = .afterRecording(latest); return }
        updateState = .updating
        Task {
            await update(force: true)
            if Self.isNewer(latest, than: version) {
                updateState = liveRecording ? .afterRecording(latest) : (Tools.isStandalone ? .githubFailed : .notYet(latest))
            } else {
                updateState = .updated
            }
        }
    }

    // MARK: yt-dlp from GitHub (while Homebrew lags behind)

    /// After a failed download: if yt-dlp has a newer release, find out whether Homebrew has it yet,
    /// so the GitHub offer can appear when it doesn't. At most once every 10 minutes.
    /// `outdated`: it failed because yt-dlp couldn't read the site.
    func checkAfterFailure(outdated: Bool = false) {
        if outdated { offerNightly() }
        githubBannerHidden = false
        switch updateState { case .checking, .updating, .notYet, .afterRecording: return; default: break }
        if let t = lastFailureCheck, Date().timeIntervalSince(t) < 600 { return }
        lastFailureCheck = Date()
        Task {
            guard let latest = await latestReleaseTag() else { return }
            let installed = await currentVersion()
            guard !installed.isEmpty, Self.isNewer(latest, than: installed) else { return }
            if autoUpdate { await checkForUpdateOnLaunch() } else { updateState = .available(latest) }
        }
    }

    /// The live recording ended: do the update that waited for it.
    private func updateAfterRecording() {
        guard case .afterRecording(let v) = updateState, !liveRecording else { return }
        updateState = .available(v)
        if githubAfterRecording { githubAfterRecording = false; installYtdlpFromGitHub() } else { installUpdate() }
    }

    /// Takes the latest yt-dlp straight from GitHub (the official macOS build, checked against the
    /// release's SHA2-256SUMS) and uses it until Homebrew has that version too.
    func installYtdlpFromGitHub() {
        switch updateState { case .checking, .updating: return; default: break }
        if liveRecording {
            if case .notYet(let v) = updateState { githubAfterRecording = true; updateState = .afterRecording(v) }
            return
        }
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

    /// YouTube changes, yt-dlp fixes it within a day or two, and a release comes later: until then the fix is only in the
    /// builds made every night. Offered, never taken without asking.
    private func offerNightly() {
        let env = ProcessInfo.processInfo.environment
        guard nightly == nil, !isTestRun || env["YTD_NIGHTLY"] != nil, Date().timeIntervalSince(lastNightlyCheck ?? .distantPast) > 600 else { return }
        lastNightlyCheck = Date()
        Task {
            var tag = env["YTD_NIGHTLY"]             // test hook: pretend this is the newest build
            if tag == nil { tag = await latestGitHubReleaseTag(repo: Self.nightlyRepo) }
            await waitForUpdate()                    // a release may be on its way in
            let have = await currentVersion()
            if let tag, !have.isEmpty, Self.isNewer(tag, than: have) {
                nightly = Nightly(tag: tag)
                if env["YTD_NIGHTLYGO"] != nil { installNightly() }        // test hook: …and press the button
            }
        }
    }
    /// The button on the offer: takes the build, then tries again what failed for this reason.
    func installNightly() {
        guard let n = nightly, n.state != .installing else { return }
        nightly?.state = .installing
        Task {
            guard await downloadGitHubYtdlp(tag: n.tag, repo: Self.nightlyRepo) else { nightly?.state = .failed; return }
            version = await currentVersion()
            nightly = nil
            updateState = .idle
            checkTools()
            for j in jobs where j.state == .failed && j.outdated { retry(j) }
        }
    }
    static let nightlyRepo = "yt-dlp/yt-dlp-nightly-builds"

    private func downloadGitHubYtdlp(tag: String? = nil, repo: String = "yt-dlp/yt-dlp") async -> Bool {
        var tag = tag
        if tag == nil { tag = await latestReleaseTag() }
        guard let tag else { return false }
        let base = "https://github.com/\(repo)/releases/download/\(tag)/"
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
        let unpack = await runProcess("/usr/bin/ditto", ["-x", "-k", tmp.path, staging])
        let verify = unpack.status == 0 ? await runProcess(staging + "/yt-dlp_macos", ["--version"]) : RunResult(status: -1, out: "", err: "")
        guard unpack.status == 0, verify.status == 0, !verify.out.trimmed.isEmpty else {
            try? fm.removeItem(atPath: staging)
            return false
        }
        while jobs.contains(where: { $0.process?.isRunning == true }) {      // never swap yt-dlp under a download
            if liveRecording { try? fm.removeItem(atPath: staging); return false }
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
        guard !sysVersion.isEmpty, !Self.isNewer(ghVersion, than: sysVersion) else { return }
        while jobs.contains(where: { $0.process?.isRunning == true }) {
            if liveRecording { return }        // next launch
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        try? FileManager.default.removeItem(atPath: Tools.githubDir)
        version = await currentVersion()
    }

    /// Standalone build: a downloaded app is quarantined, and so is every tool inside it. Once the user has opened
    /// it (Open Anyway), take the flag off the whole bundle BEFORE running any bundled tool so macOS doesn't block
    /// yt-dlp/ffmpeg/deno with a Gatekeeper dialog on first launch. An app still running from where it was downloaded
    /// is "translocated" to a read-only copy: it can't update itself there, so ask to move it to Applications.
    private func releaseFromQuarantine() async {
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
        _ = await runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", path])
    }

    // MARK: what's new

    var isTestRun: Bool { ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] != nil }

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
        save("whatsNewSeen", appVersion)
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
        save("whatsNewPreviewed", v)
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
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { isNewerVersion(a, than: b) }

    /// Reads the latest published GitHub release tag via HTTP redirect (zero GitHub API quota, no 100-tag cap,
    /// and never sees an unfinished tag before the release is published). Falls back to GitHub API if needed.
    private func latestGitHubReleaseTag(repo: String) async -> String? {
        if let url = URL(string: "https://github.com/\(repo)/releases/latest") {
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.httpMethod = "HEAD"
            if let (_, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let finalURL = http.url, finalURL.path.contains("/releases/tag/") {
                let tag = finalURL.lastPathComponent
                if !tag.isEmpty { return tag }
            }
        }
        guard let api = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return nil }
        var req = URLRequest(url: api, timeoutInterval: 8)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String else { return nil }
        return tag
    }

    private func latestAppVersion() async -> String? {
        guard var tag = await latestGitHubReleaseTag(repo: Self.appRepo) else { return nil }
        if tag.hasPrefix("v") { tag.removeFirst() }
        guard tag.range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression) != nil else { return nil }
        return tag
    }

    func checkAppUpdate() async {
        guard appUpdate != .installing, appUpdate != .checking else { return }
        appUpdate = .checking
        guard let latest = await latestAppVersion() else { appUpdate = .failed; return }
        appUpdate = Self.isNewer(latest, than: appVersion) ? .available(latest) : .upToDate
        if case .available(let v) = appUpdate { await fetchPreviewNotes(upTo: v) }
    }

    /// Homebrew copy: upgrade in place and relaunch. Standalone: Sparkle. Any other copy: open the project page.
    func installAppUpdate() {
        guard case .available = appUpdate else { return }
        #if STANDALONE
        AppUpdater.check()         // Sparkle shows the new version, downloads, checks its signature, installs, reopens
        #else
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
        #endif
    }

    private func latestReleaseTag() async -> String? {
        await latestGitHubReleaseTag(repo: "yt-dlp/yt-dlp")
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
        // a test run must not change the tools installed on this Mac (YTD_ALLOWUPDATE: when that is what is tested)
        if isTestRun, ProcessInfo.processInfo.environment["YTD_ALLOWUPDATE"] == nil { return }
        // never replace yt-dlp while a download is using it; a live recording may take hours, so then not at all
        while jobs.contains(where: { $0.process?.isRunning == true }) {
            if liveRecording { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        updating = true
        updateNote = L("בודק עדכונים…", "Checking for updates…")
        let before = await currentVersion()
        if Tools.isStandalone {
            // no Homebrew here: a newer yt-dlp comes straight from GitHub (checked against its SHA2-256SUMS);
            // ffmpeg and deno are updated with the app itself
            if let latest = await latestReleaseTag(), Self.isNewer(latest, than: before) { _ = await downloadGitHubYtdlp() }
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
        save("lastUpdate", Date().timeIntervalSince1970)
        version = await currentVersion()
        updateNote = (!before.isEmpty && before != version) ? L("עודכן עכשיו", "Just updated") : L("מעודכן", "Up to date")
        updating = false
        checkTools()
    }

    // MARK: fetch video info

    /// The usable links inside whatever is in the field.
    var links: [String] { linksIn(url) }
    var link: String? { links.first }
    /// Several links were pasted: they download one after the other, and the details of each are read by then.
    var several: Bool { links.count > 1 }

    private func scheduleFetch() {
        if let c = commandLink, link != c { dropOneVideoParameters() }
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
        skipped = []
        audioLang = nil
        guard !several, let u = link else {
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

    /// One request for a video's details. Never hangs: gives up after 75 seconds (long lists get longer).
    func fetchJSON(_ u: String, useCookies: Bool, clientStep: Int, playlist: Bool = false, track: Bool = true)
        async -> (obj: [String: Any]?, err: String, timedOut: Bool) {
        // a channel with thousands of videos takes minutes to list
        let limit: UInt64 = playlistLink(u) ? 400 : 75
        guard let yt = Tools.find("yt-dlp") else { return (nil, "yt-dlp missing", false) }
        var args = ["--ignore-config", playlist ? "--yes-playlist" : "--no-playlist", "--flat-playlist", "-J",
                    "--no-warnings", "--socket-timeout", "20"]
        var cookieFile: URL?
        defer { if let f = cookieFile { try? FileManager.default.removeItem(at: f) } }
        var usingCookies = false
        if useCookies {
            let c = await cookieArgs()
            if let e = c.error { return (nil, "ERROR: could not read the cookies database: \(e)", false) }
            args += c.args
            cookieFile = c.file
            usingCookies = !c.args.isEmpty
        }
        if clientStep == 1 {
            args += ["--extractor-args", usingCookies ? "youtube:player_client=default,tv,web_safari" : "youtube:player_client=default,web_safari,tv_simply"]
        }
        let timedOut = Flag()
        let box = ProcBox()
        let timer = Task {
            try? await Task.sleep(nanoseconds: limit * 1_000_000_000)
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
        var res = await fetchJSON(u, useCookies: useCookies, clientStep: 0)
        guard !Task.isCancelled, link == u else { return }
        // a channel's home page lists its tabs, each one a whole list: open its videos instead
        if isYouTube(u), let obj = res.obj, (obj["_type"] as? String) == "playlist", let tab = PlaylistInfo.channelTab(obj) {
            res = await fetchJSON(tab, useCookies: useCookies, clientStep: 0)
            guard !Task.isCancelled, link == u else { return }
        }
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
            if Net.shared.online, attempt < 3, !(res.timedOut && playlistLink(u)) {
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

    private func playlistLink(_ u: String) -> Bool {
        isYouTube(u) && u.range(of: #"/playlist\?|/(videos|streams|shorts)/?([?#]|$)"#, options: .regularExpression) != nil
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

    /// Assigns FIFO execution order independent of visual order in `jobs`.
    func markEnqueued(_ job: Job) {
        nextEnqueueOrder += 1
        enqueueOrders[job.id] = nextEnqueueOrder
    }
    func order(of job: Job) -> Int { enqueueOrders[job.id] ?? .max }
    /// These downloads take one's place, in the list and in the queue.
    func takePlace(of job: Job, _ batch: [Job]) {
        guard let at = jobs.firstIndex(where: { $0 === job }) else { return }
        let mine = order(of: job)
        for (id, n) in enqueueOrders where n > mine { enqueueOrders[id] = n + batch.count }
        nextEnqueueOrder += batch.count
        for (i, j) in batch.enumerated() { enqueueOrders[j.id] = mine + i }
        enqueueOrders[job.id] = nil
        jobs.replaceSubrange(at...at, with: batch)
    }

    /// Why a time range can't be used, or nil when it's fine.
    func rangeProblem(_ r: TimeRange) -> String? {
        guard let p = r.parsed else { return L("זמן לא תקין", "Invalid time") }
        if let d = info?.duration, p.0 >= d - 0.5 {
            return L("ההתחלה אחרי סוף הסרטון (\(formatTime(d)))", "Starts after the video ends (\(formatTime(d)))")
        }
        return nil
    }

    func startDownload() {
        if !files.isEmpty { processFiles(); return }
        if link == nil {
            if !url.trimmed.isEmpty { fetchError = L("זה לא נראה כמו קישור", "That doesn't look like a link") }
            return
        }
        guard canDownload else { return }
        if firstDownloadFolderNotice() { return }
        rememberCommands()
        if several || downloadsPlaylist {
            pendingDownload = false
            let links = links, chosen = chosen, n = links.count > 1 ? links.count : chosen.count
            if n > 50 {
                let alert = NSAlert()
                alert.messageText = L("להוריד \(n) סרטונים?", "Download \(n) videos?")
                alert.informativeText = L("זו רשימה גדולה. ההורדה תיקח זמן ומקום בדיסק.", "This is a large list. It will take time and disk space.")
                alert.addButton(withTitle: L("הורד הכול", "Download all"))
                alert.addButton(withTitle: L("ביטול", "Cancel"))
                if alert.runModal() != .alertFirstButtonReturn { return }
            }
            // Kept in natural 1…N order at the top of the list so the active video (#1) is visible immediately
            if links.count > 1 { addLinks(links) } else if let pl = playlist { enqueue(playlistJobs(pl, chosen, optionsForOthers)) }
            dropOneVideoParameters()
            url = ""
            useRanges = false
            ranges = [TimeRange()]
            return
        }
        guard let info else { pendingDownload = true; return }
        pendingDownload = false
        var specs: [(range: (Double, Double?)?, name: String?)] = [(range: nil, name: nil)]
        if useRanges && !info.isLive {
            specs = ranges.compactMap { r -> (range: (Double, Double?)?, name: String?)? in
                guard var p = r.parsed else { return nil }
                let name = chapterName(for: p, in: info.chapters)
                // an end past the video's length simply means "to the end"
                if let d = info.duration, let e = p.1, e >= d - 0.5 { p.1 = nil }
                return (range: p, name: name)
            }
        }
        var batch: [Job] = []
        for s in specs {
            var o = currentOptions
            o.exactCut = s.range != nil
            let job = Job(info: info, opts: o, range: s.range)
            job.rangeName = s.name
            batch.append(job)
        }
        enqueue(batch)
        dropOneVideoParameters()
        url = ""
        useRanges = false
        ranges = [TimeRange()]
    }

    /// Adds downloads at the top of the list; they run in the order they were added.
    func enqueue(_ batch: [Job]) {
        batch.forEach(markEnqueued)
        jobs.insert(contentsOf: batch, at: 0)
        saveHistory()
        pump()
    }

    func pump() {
        updateBadge()
        keepAwake(hasActive)

        readWaiting()
        // Live recordings run independently so a 2-hour live stream doesn't block regular downloads or YTDavinci
        for live in jobs where live.state == .queued && live.info.isLive {
            live.state = .running
            Task {
                await run(live)
                updateAfterRecording()
                pump()
            }
        }

        // Regular downloads run one at a time in FIFO enqueue order
        guard !jobs.contains(where: { $0.isActive && !$0.info.isLive }) else { return }
        let queuedRegular = jobs.filter { $0.state == .queued && !$0.info.isLive && !$0.unread }
        guard let next = queuedRegular.min(by: { (enqueueOrders[$0.id] ?? Int.max) < (enqueueOrders[$1.id] ?? Int.max) }) else { return }
        next.state = .running
        Task {
            await run(next)
            // be gentle with the site when going through a whole list
            if next.source == nil, next.folder != nil || next.oneOfSeveral, jobs.contains(where: { $0.state == .queued && !$0.info.isLive }) {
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
            writeBridgeStatus(job)
            updateBadge()
            keepAwake(hasActive)
        } else if let p = job.process, p.isRunning {
            stopProcess(p, job)
        }
        // otherwise the download is between attempts (waiting to retry) and its loop will notice
    }

    func cancelAll(byUser: Bool = false) {
        jobs.forEach { if $0.isActive || $0.state == .queued { cancel($0, byUser: byUser) } }
    }

    /// Called when the app quits: stop every child process (including ffmpeg children) and notify DaVinci bridge.
    func killAll() {
        saveHistory()
        cancelBridgeJobsOnQuit()
        if let fp = fetchProcess, fp.isRunning { killTree(fp) }
        for j in jobs {
            if let p = j.process, p.isRunning {
                killTree(p, signal: j.info.isLive ? "-INT" : "-TERM")
            }
        }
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
        markEnqueued(job)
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
            markEnqueued(j)
        }
        saveHistory()
        pump()
    }

    func remove(_ job: Job) {
        if job.isActive || job.state == .queued { cancel(job) }
        jobs.removeAll { $0.id == job.id }
        enqueueOrders.removeValue(forKey: job.id)
        saveHistory()
        updateBadge()
        keepAwake(hasActive)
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
        // Keep all unfinished/active jobs plus the 400 latest finished ones (a long queue must not push the history out)
        let unfinished = jobs.filter { $0.worthKeeping && $0.state != .done }
        let finished = jobs.filter { $0.state == .done }.prefix(400)
        let keptIDs = Set(unfinished.map(\.id)).union(finished.map(\.id))
        let items = jobs.filter { keptIDs.contains($0.id) }.map { $0.historyItem }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(items) { try? data.write(to: u, options: .atomic) }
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
    private func chapterName(for seg: (Double, Double?)?, in chapters: [Chapter]) -> String? {
        guard let seg, let end = seg.1 else { return nil }
        return chapters.first { abs($0.start - seg.0) < 1.0 && abs($0.end - end) < 1.0 }.map { Job.chapterLabel($0, among: chapters) }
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
        if let p = pickFolder(startingAt: outputDir) { outputDir = p }
    }

    /// "Choose folder" on a download that couldn't be saved. A DaVinci download has a folder of its own, so only that
    /// one changes; any other uses the app's folder.
    func chooseFolder(for job: Job) {
        guard let p = pickFolder(startingAt: job.outDir ?? outputDir) else { return }
        if job.outDir != nil { job.outDir = p } else { outputDir = p }
        retry(job)
    }

    private func pickFolder(startingAt dir: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: dir)
        panel.prompt = L("בחר", "Choose")
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func updateBadge() {
        let n = jobs.filter { $0.isActive || $0.state == .queued }.count
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        if n > 0 { startDockAnimation() }
    }

    // The Dock icon's arrow fills with the overall progress while downloads run.
    private var dockTimer: Timer?
    private var dockFill: Double = 0
    private var dockLastDrawnFill: Double?
    private var dockPhase: CGFloat = 0

    private func startDockAnimation() {
        guard dockTimer == nil else { return }
        dockFill = 0
        dockLastDrawnFill = nil
        dockTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared?.dockTick() }
        }
        RunLoop.main.add(dockTimer!, forMode: .common)
    }

    private func dockTick() {
        let active = jobs.filter { $0.isActive || $0.state == .queued }
        guard !active.isEmpty else {
            dockTimer?.invalidate(); dockTimer = nil
            dockLastDrawnFill = nil
            NSApp.applicationIconImage = nil          // back to the icon in the bundle
            return
        }
        // the average of what's known; nothing known yet (fetching, converting, live) → the running light
        let known = active.filter { $0.state == .running || $0.state == .processing }.compactMap(\.progress)
        if known.isEmpty {
            dockLastDrawnFill = nil
            dockPhase = (dockPhase + 1.0 / 18).truncatingRemainder(dividingBy: 1)
            NSApp.applicationIconImage = dockIcon(fill: nil, phase: dockPhase)
        } else {
            let target = known.reduce(0, +) / Double(known.count)
            let delta = target - dockFill
            if abs(delta) < 0.002 {
                dockFill = target
                if let last = dockLastDrawnFill, abs(last - dockFill) < 0.002 { return }
            } else {
                dockFill += delta * 0.22     // glide toward it instead of jumping
            }
            dockLastDrawnFill = dockFill
            NSApp.applicationIconImage = dockIcon(fill: dockFill, phase: 0)
        }
    }

    func notify(_ title: String, _ body: String) {
        guard !isTestRun else { return }        // no sounds, notifications or Dock bounces while someone works
        if soundOn { NSSound(named: soundName)?.play() }
        guard !NSApp.isActive else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        NSApp.requestUserAttention(.informationalRequest)
    }
}
