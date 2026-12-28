// DaVinci Resolve file bridge and Workflow Integration plugin installer.

import Foundation
import AppKit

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
                           "pid": ProcessInfo.processInfo.processIdentifier,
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
            o.subLangs = info.subtitleTracks(auto: r.subs == "auto")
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
            markEnqueued(job)
            jobs.insert(job, at: 0)
            writeBridgeStatus(job)
            saveHistory()
            pump()
        }
    }

    /// The video's details for a panel request (the main window's preview is not involved).
    private func bridgeFetch(_ u: String) async -> (VideoInfo?, String) {
        switch await readLink(u) {
        case .playlist:
            return (nil, L("פלייליסטים עוד לא נתמכים בפאנל. אפשר להוריד אותם בחלון של YTD.",
                           "Playlists aren't supported in the panel yet. You can download them in the YTD window."))
        case .video(let v) where !v.isLive: return (v, "")
        case .failed(nil, let problem, _): return (nil, problem)
        default:
            return (nil, L("שידורים חיים עוד לא נתמכים בפאנל. אפשר להקליט אותם בחלון של YTD.",
                           "Live streams aren't supported in the panel yet. You can record them in the YTD window."))
        }
    }

    /// Notifies the DaVinci panel immediately when YTD quits mid-download so rows don't stay stuck "running".
    func cancelBridgeJobsOnQuit() {
        for j in jobs where j.bridgeID != nil && (j.isActive || j.state == .queued) {
            guard let id = j.bridgeID else { continue }
            writeBridge(id, ["id": id, "state": "failed", "url": j.info.url, "title": j.info.title,
                             "kind": j.opts.kind == .audio ? "audio" : "video",
                             "detail": L("ההורדה הופסקה כש-YTD נסגר", "The download stopped when YTD was closed")])
        }
    }

    func writeBridgeStatus(_ j: Job) {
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
                                "pid": ProcessInfo.processInfo.processIdentifier,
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
    /// True only when DaVinci Resolve Studio's Workflow Integration library is present (Resolve Free lacks it).
    static var studioInstalled: Bool { nodeLibrary != nil }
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

    /// Validates prerequisites before ever asking for admin privileges.
    private static func validatePrereqs() -> (src: String, lib: String)? {
        let fm = FileManager.default
        guard let src = Bundle.main.resourcePath.map({ $0 + "/DaVinciPlugin" }), fm.fileExists(atPath: src),
              let lib = nodeLibrary else { return nil }
        return (src, lib)
    }

    /// Writes the panel's files into its folder (staging first so a failed copy never leaves a broken folder).
    static func refreshFiles() -> String? {
        let fm = FileManager.default
        guard let src = Bundle.main.resourcePath.map({ $0 + "/DaVinciPlugin" }), fm.fileExists(atPath: src) else {
            return L("קובצי הפאנל חסרים בתוך YTD", "The panel's files are missing from YTD")
        }
        guard let lib = nodeLibrary else {
            return L("נדרש DaVinci Resolve Studio (בגרסה החינמית אין תמיכה בפאנלים)",
                     "DaVinci Resolve Studio is required (the free version doesn't support panels)")
        }
        guard !isLink, fm.isWritableFile(atPath: dir) else { return L("אין הרשאה לתיקיית הפאנל", "No permission for the panel's folder") }
        let stage = fm.temporaryDirectory.appendingPathComponent("YTD-plugin-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stage) }
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            let srcNames = try fm.contentsOfDirectory(atPath: src)
            for name in srcNames { try fm.copyItem(atPath: src + "/" + name, toPath: stage.appendingPathComponent(name).path) }
            try fm.copyItem(atPath: lib, toPath: stage.appendingPathComponent("WorkflowIntegration.node").path)
            try stamp.write(toFile: stage.appendingPathComponent(".ytd-stamp").path, atomically: true, encoding: .utf8)
            // the copy the panel belongs to: with two copies on the Mac, macOS might open the other one
            try Bundle.main.bundlePath.write(toFile: stage.appendingPathComponent(appPathFile).path, atomically: true, encoding: .utf8)

            // Replace existing files cleanly only after the entire staging copy succeeded
            let stagedNames = try fm.contentsOfDirectory(atPath: stage.path)
            let existingNames = try fm.contentsOfDirectory(atPath: dir)
            for name in existingNames where !stagedNames.contains(name) {
                try? fm.removeItem(atPath: dir + "/" + name)
            }
            for name in stagedNames {
                let dst = dir + "/" + name
                if fm.fileExists(atPath: dst) { try fm.removeItem(atPath: dst) }
                try fm.moveItem(atPath: stage.appendingPathComponent(name).path, toPath: dst)
            }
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
    static let appPathFile = "ytd-app-path"
    private static func written(_ name: String) -> String? { try? String(contentsOfFile: dir + "/" + name, encoding: .utf8) }
    static var upToDate: Bool {
        installed && written(".ytd-stamp") == stamp && written(appPathFile) == Bundle.main.bundlePath
    }
    /// The panel's files came from a newer YTD that is still on this Mac: an older copy leaves them alone.
    static var belongsToNewerCopy: Bool {
        guard let theirs = written(".ytd-stamp"), let path = written(appPathFile), path != Bundle.main.bundlePath,
              FileManager.default.fileExists(atPath: path) else { return false }
        return isNewerStamp(theirs, than: stamp)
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
        // Verify Studio & bundled files BEFORE asking for the user's admin password
        guard let src = Bundle.main.resourcePath.map({ $0 + "/DaVinciPlugin" }), FileManager.default.fileExists(atPath: src) else {
            return L("קובצי הפאנל חסרים בתוך YTD", "The panel's files are missing from YTD")
        }
        guard nodeLibrary != nil else {
            return L("נדרש DaVinci Resolve Studio (בגרסה החינמית אין תמיכה בפאנלים)",
                     "DaVinci Resolve Studio is required (the free version doesn't support panels)")
        }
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
              !ResolvePlugin.upToDate, !ResolvePlugin.belongsToNewerCopy else { return }
        _ = ResolvePlugin.refreshFiles()
    }
}
