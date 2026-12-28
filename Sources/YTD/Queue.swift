// Ways into the queue besides the one video in the link field: several links, a playlist's videos, the link copied when the
// global shortcut is pressed, and files that are already on this Mac. And the reading of links that wait in the queue.

import SwiftUI
import AppKit

extension AppModel {
    // MARK: a playlist's videos

    /// The playlist's videos that are wanted, each with its number in the list.
    var chosen: [(index: Int, video: VideoInfo)] {
        (playlist?.entries ?? []).enumerated().filter { !skipped.contains($0.element.url) }.map { ($0.offset + 1, $0.element) }
    }

    /// Takes these videos (by link) of the playlist; choosing some of them also chooses the playlist.
    func choose(_ want: Set<String>) {
        skipped = Set((playlist?.entries ?? []).map(\.url)).subtracting(want)
        if info != nil { wholePlaylist = !want.isEmpty }
    }

    /// A download for each of a playlist's videos, in a folder of its own, numbered as in the list.
    func playlistJobs(_ pl: PlaylistInfo, _ chosen: [(index: Int, video: VideoInfo)], _ options: DownloadOptions) -> [Job] {
        chosen.map { c in
            let job = Job(info: c.video, opts: options, range: nil)
            job.folder = pl.folderName
            job.index = c.index
            job.indexWidth = max(2, String(pl.entries.count).count)
            return job
        }
    }

    // MARK: links that wait

    /// Downloads for links whose details haven't been read: that happens while they wait in the queue.
    func addLinks(_ links: [String]) {
        let o = optionsForOthers
        enqueue(links.map { l in
            let job = Job(info: VideoInfo(link: l), opts: o, range: nil)
            job.unread = true
            job.oneOfSeveral = links.count > 1
            return job
        })
    }

    func readWaiting() {
        guard !reading else { return }
        reading = true
        Task {
            while let j = jobs.filter({ $0.unread && $0.state == .queued }).min(by: { order(of: $0) < order(of: $1) }) { await read(j) }
            reading = false
        }
    }

    private func read(_ job: Job) async {
        let wanted = { job.state == .queued && self.jobs.contains { $0 === job } }
        job.detail = L("קורא את פרטי הסרטון…", "Reading the video's details…")
        let r = await readLink(job.info.url) {
            job.detail = L("אין חיבור לאינטרנט. ההורדה תמשיך לבד כשהחיבור יחזור.",
                           "No internet connection. The download continues by itself once it's back.")
            return wanted()
        }
        guard wanted() else { return }
        switch r {
        case .failed(let info, let problem, let f):
            if let info { job.objectWillChange.send(); job.info = info }
            job.needsCookies = (f == .auth || f == .botCheck) && cookiesBrowser.isEmpty
            fail(job, problem, outdated: [.botCheck, .extraction, .rateLimited].contains(f))     // (still unread: trying again reads it again)
            return
        case .playlist(let pl):
            let n = pl.entries.count
            if n > 50 {
                fail(job, L("זה פלייליסט של \(n) סרטונים. כדי להוריד אותו, הדבק את הקישור שלו לבד.", "This is a playlist of \(n) videos. To download it, paste its link on its own."))
                return
            }
            // one of the links turned out to be a playlist: its videos take its place in the queue
            let batch = playlistJobs(pl, pl.entries.enumerated().map { ($0.offset + 1, $0.element) }, job.opts)
            takePlace(of: job, batch)
        case .video(let info):
            job.unread = false
            job.learn(info)
            job.detail = L("ממתין בתור", "Waiting in queue")
        }
        saveHistory()
        pump()
    }

    enum LinkDetails { case video(VideoInfo), playlist(PlaylistInfo), failed(VideoInfo?, String, Failure) }

    /// A link's details, for a download that doesn't go through the link field.
    /// `waiting`: called while there is no internet (says whether to go on waiting); without it, being offline is a failure.
    func readLink(_ u: String, waiting: (() -> Bool)? = nil) async -> LinkDetails {
        await waitForUpdate()
        var useCookies = true, updated = false, attempt = 0
        var res: (obj: [String: Any]?, err: String, timedOut: Bool)
        while true {
            attempt += 1
            res = await fetchJSON(u, useCookies: useCookies, clientStep: 0, track: false)
            if isYouTube(u), let obj = res.obj, (obj["_type"] as? String) == "playlist", let tab = PlaylistInfo.channelTab(obj) {
                res = await fetchJSON(tab, useCookies: useCookies, clientStep: 0, track: false)
            }
            if res.obj != nil { break }
            let f: Failure = res.timedOut ? .network : classify(res.err, lastPP: nil)
            if f == .cookies, useCookies { useCookies = false; continue }             // a public video doesn't need the account
            if f == .offline || f == .network {
                if let waiting, !Net.shared.online {
                    while !Net.shared.online {
                        if !waiting() { return .failed(nil, "", f) }
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                    continue
                }
                if attempt < 3, !res.timedOut { try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000); continue }
            }
            if [.botCheck, .extraction, .rateLimited].contains(f), !updated { updated = true; await throttledUpdate(); continue }
            return .failed(nil, res.timedOut ? L("האתר לא ענה. בדוק את החיבור ונסה שוב.", "The site didn't answer. Check the connection and try again.") : friendlyError(res.err, f), f)
        }
        let obj = res.obj!
        if (obj["_type"] as? String) == "playlist" {
            return PlaylistInfo(json: obj).map { .playlist($0) } ?? .failed(nil, L("הפלייליסט ריק או לא זמין.", "The playlist is empty or unavailable."), .unavailable)
        }
        var v = VideoInfo(json: obj, url: u)
        if isYouTube(u), v.looksDegraded, let o2 = (await fetchJSON(u, useCookies: useCookies, clientStep: 1, track: false)).obj {
            var v2 = VideoInfo(json: o2, url: u)
            if (v2.maxHeight ?? 0) > (v.maxHeight ?? 0) { v2.clientStep = 1; v = v2 }
        }
        if v.liveStatus == "is_upcoming" {
            return .failed(v, L("השידור הזה עוד לא התחיל. נסה שוב כשהוא יעלה לאוויר.", "This stream hasn't started yet. Try again once it's live."), .unavailable)
        }
        return .video(v)
    }

    // MARK: the global shortcut

    func applyShortcut() {
        guard !isTestRun else { return }          // never takes a key from whoever is working on this Mac
        shortcutTaken = !GlobalShortcut.set(shortcutOn ? shortcut : nil) { AppModel.shared?.openCopied() }
    }

    /// Brings YTD to the front with the copied link in the field, so that everything about the download can be seen and chosen
    /// first. (Without a link it only comes to the front.)
    func openCopied(_ test: String? = nil) {
        let pb = NSPasteboard.general, text = (test ?? pb.string(forType: .string) ?? "").trimmed, found = linksIn(text)
        // a copied article may be full of links: then only the first one was meant
        let only = text.split(whereSeparator: { $0.isWhitespace || ",;|".contains($0) }).allSatisfy { !linksIn(String($0)).isEmpty }
        let links = only ? found : Array(found.prefix(1))
        lastPasteboardChange = pb.changeCount                // not offered again in the link field
        if !links.isEmpty, links != self.links { showPicker = false; url = links.joined(separator: " ") }
        showWindow()
    }

    private func showWindow() {
        openMain?()                      // also when it was closed
        guard !isTestRun else { FileHandle.standardError.write("SHOW|\(url)\n".data(using: .utf8)!); return }
        NSApp.unhide(nil)
        if let w = NSApp.windows.first(where: { $0.isMiniaturized && $0.frame.height > 200 }) { w.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        // macOS may refuse an app that puts itself in front; opening it, as the Dock does, always works
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard !NSApp.isActive else { return }
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: files that are already on this Mac

    func addFiles(_ paths: [String]) {
        Task {
            var list: [LocalFile] = []
            for p in paths.prefix(200) {
                guard let i = await probeMedia(p) else { continue }
                // (a picture also counts as a "video" of one frame)
                guard i.hasAudio || (i.hasVideo && (i.duration ?? 0) > 0.1) else { continue }
                let size = ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.int64Value ?? 0
                list.append(LocalFile(path: p, hasVideo: i.hasVideo, duration: i.duration, size: size))
            }
            url = ""
            fetchError = list.isEmpty ? L("זה לא קובץ וידאו או אודיו", "That isn't a video or audio file") : nil
            files = list
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { addFiles(panel.urls.map(\.path)) }
    }

    /// What can be done with all of these files.
    var fileRecipes: [String] {
        ffRecipes.filter { r in files.allSatisfy { r.make($0.hasVideo ? .video : .audio, .m4a) != nil } }.map(\.id) + ["custom"]
    }
    var fileRecipe: String { fileRecipes.contains(chosenFileRecipe) ? chosenFileRecipe : fileRecipes[0] }
    func fileStep(_ f: LocalFile) -> FFStep? {
        step(fileRecipe, f.hasVideo ? .video : .audio, f.path.lowercased().hasSuffix(".mp3") ? .mp3 : .m4a, keep: true)
    }

    func processFiles() {
        guard canDownload else { return }
        rememberCommands()
        let what = ffRecipes.first { $0.id == fileRecipe }?.title ?? "ffmpeg"
        let batch = files.compactMap { f -> Job? in
            guard let step = fileStep(f) else { return nil }
            var o = DownloadOptions(kind: f.hasVideo ? .video : .audio, maxHeight: 0, codec: .h264, audioFormat: .mp3,
                                    subs: false, thumb: false, infoFile: false, maxH264: 100_000, videoMax: nil)
            o.ffmpeg = step
            let job = Job(info: VideoInfo(link: f.path, file: f), opts: o, range: nil)
            job.source = f.path
            job.savedSubtitle = ([L("קובץ מהמחשב", "From this computer"), what] + (step.sizeMB.map { [L("עד \(sizeText($0)) מ״ב", "up to \(sizeText($0)) MB")] } ?? [])).joined(separator: " · ")
            return job
        }
        files = []
        enqueue(batch)
    }

    // MARK: a problem report

    /// Ready to be read and edited before it is sent. About one download, or about the last one that failed.
    func reportText(_ job: Job?) -> String { redact(details(job ?? jobs.first { $0.state == .failed }), home: NSHomeDirectory()) }

    /// Opens a new issue on GitHub with the report in it; the user reads it there and presses the button. The whole report
    /// is copied too, since a link can carry only a part of a long one.
    func sendReport(_ text: String) {
        copy(text)
        let head = "https://github.com/\(Self.appRepo)/issues/new?title=\(encoded("YTD \(appVersion)"))&body="
        guard let u = URL(string: head + encoded(fitReport(text, max: 7000 - head.count))) else { return }
        if isTestRun { FileHandle.standardError.write("URL|\(u.absoluteString)\n".data(using: .utf8)!) } else { NSWorkspace.shared.open(u) }
    }
}

/// The report about one download, or (nil) about the last one that failed.
struct ReportTarget: Identifiable {
    let id = UUID()
    var job: Job?
}
