// Download engine: argument building, progress parsing, validation, recovery loop, and optional ffmpeg post-step.

import Foundation
import AppKit

extension AppModel {
    // MARK: download engine

    private func cookiesActive(_ job: Job) -> Bool { !cookiesBrowser.isEmpty && !job.fix.noCookies }

    func buildArgs(_ job: Job, attempt: Int, cookies: [String] = []) -> [String] {
        var dir = (job.workDir ?? job.outDir ?? outputDir).replacingOccurrences(of: "%", with: "%%")
        if job.workDir == nil, let f = job.folder { dir += "/" + f.replacingOccurrences(of: "%", with: "%%") }
        let num = job.index.map { String(format: "%0\(max(2, job.indexWidth))d - ", $0) } ?? ""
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
        a += ["-P", job.workDir ?? (job.outDir ?? outputDir) + (job.folder.map { "/" + $0 } ?? "")]
        a += cookies
        let hasCookies = !cookies.isEmpty
        // Separate recovery client routes depending on whether cookies are passed (web_embedded/android_vr ignore cookies)
        switch job.fix.extractStep {
        case 1:
            a += ["--extractor-args", hasCookies ? "youtube:player_client=default,tv,web_safari" : "youtube:player_client=default,web_safari,tv_simply"]
        case 2:
            a += ["--force-ipv4"]
        case 3:
            a += ["--force-ipv4", "--extractor-args", hasCookies ? "youtube:player_client=default,tv,web_safari,mweb" : "youtube:player_client=tv_simply,android_vr,mweb"]
        default:
            break
        }
        if job.fix.forceOverwrite { a.append("--force-overwrites") }
        var o = job.opts
        if job.fix.noEmbed { o.embed = false }
        a += o.args(softwareEncode: job.fix.softwareEncode, isLive: job.info.isLive, mpegts: job.info.recordsInMpegts(job.opts))
        if let r = job.range, !job.info.isLive, job.opts.kind != .subs {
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
        var tagArgs: [String] = []
        if job.opts.overridesFormat {
            tag = " [%(height&{}p |)s%(format_id)s]"         // the streams the user picked, e.g. "[1080p 137+140]"
        } else if job.opts.kind == .subs {
            tag = ""
        } else if job.opts.kind == .audio {
            tag = " [\(job.opts.audioFormat.rawValue.uppercased())]"
        } else {
            // the codec that is really in the file (a site may not have the one that was asked for); a clip or a
            // conversion always comes out as H.264. What the site doesn't say is left out.
            let encoded = job.opts.exactCut || (job.opts.needsConversion && !job.info.isLive)
            tagArgs = ["--parse-metadata", "video:%(vcodec)s:%(ytd_vc)s"]
            for (pattern, name) in [("^(avc|h264).*$", "H264"), ("^(hev|hvc|h265).*$", "HEVC"), ("^vp0?9.*$", "VP9"), ("^av0?1.*$", "AV1"), ("^(NA|none)$", "")] {
                tagArgs += ["--replace-in-metadata", "video:ytd_vc", pattern, name]
            }
            tagArgs += ["--parse-metadata", #"video:%(height&{}p|)s%(fps&{\:.0f}|)s "# + (encoded ? "H264" : "%(ytd_vc|)s") + #":^\s*(?P<ytd_tag>\S.*?)\s*$"#]
            tag = "%(ytd_tag& [{}]|)s"
        }
        a += tagArgs
        let name = "\(title)\(suffix)\(tag)\(job.nameSuffix)"
        if job.opts.hasExtras {
            // Extras → everything in its own folder
            let folder = "\(dir)/\(num)\(title)\(suffix)\(job.nameSuffix)"
            if job.opts.infoFile {
                let meta = "URL: %(webpage_url)s\nChannel: %(uploader)s\nDate: %(upload_date>%Y-%m-%d)s\nViews: %(view_count)s\nComments: %(comment_count)s\nDescription:\n----------------------------------------\n%(description)s"
                // written once the file is in place: every attempt appends, so an earlier stage would repeat it
                a += ["--print-to-file", "after_move:" + meta, "\(folder)/_info.txt"]
            }
            a += ["-o", "\(folder)/\(name).%(ext)s"]
        } else {
            a += ["-o", "\(dir)/\(num)\(name).%(ext)s"]
        }
        let converts = job.opts.needsConversion && !job.opts.exactCut && !job.info.isLive
        let extra = converts ? job.opts.extraWithoutContainer : (job.opts.extra ?? [])
        if extra.contains("--split-chapters"), !extra.contains(where: { $0.hasPrefix("chapter:") }) {
            a += ["-o", "chapter:\(dir)/\(num)\(title) - %(section_number)02d %(section_title).80B.%(ext)s"]
        }
        a += faultArgs(attempt)
        a += withNameSuffix(withHebrewAlias(extra), job.nameSuffix)      // last, so they win over the app's own choices
        // a clip would carry the whole video's chapters, and players would show the whole video's length
        if job.range != nil, !job.info.isLive { a.append("--no-embed-chapters") }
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
            // a live recording reports no progress; what runs before it starts mustn't replace "Recording"
            if job.info.isLive, ["MetadataParser", "SubtitlesConvertor", "FFmpegSubtitlesConvertor", "ThumbnailsConvertor", "FFmpegThumbnailsConvertor"].contains(name) { return }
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
            if job.opts.kind != .subs, !job.fix.forceOverwrite, job.qualityAbort == nil, job.existingFile == nil,
               let target = finalPath(job), FileManager.default.fileExists(atPath: target), !isOwnFile(job, target) {
                job.existingFile = target
                job.process?.interrupt()
            } else {
                if job.opts.infoFile, job.opts.hasExtras {       // written anew when this download succeeds
                    try? FileManager.default.removeItem(atPath: ((job.basePath! as NSString).deletingLastPathComponent) + "/_info.txt")
                }
                if job.info.isLive { superviseRecording(job); saveHistory() }
                if job.info.isLive, job.qualityAbort == nil { job.state = .running; job.detail = L("מקליט שידור חי…", "Recording live stream…") }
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
        catch { job.needsFolder = true; return folderMessage(dir) }
        let test = dir + "/.ytd-write-test-\(UUID().uuidString)"
        guard fm.createFile(atPath: test, contents: Data("x".utf8)) else { job.needsFolder = true; return folderMessage(dir) }
        try? fm.removeItem(atPath: test)
        // "for important usage" also counts what macOS can clear, but it is 0 on drives it doesn't manage (exFAT, network…)
        if let v = try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let plain = v.volumeAvailableCapacity,
           case let free = max(Int64(plain), v.volumeAvailableCapacityForImportantUsage ?? 0), free < 300_000_000 {
            let s = fileSize(free)
            return L("נשארו רק \(s) פנויים בדיסק. פנה מקום ונסה שוב.", "Only \(s) free on the disk. Free up space and try again.")
        }
        return nil
    }

    private func folderMessage(_ dir: String? = nil) -> String {
        let p = ((dir ?? outputDir) as NSString).abbreviatingWithTildeInPath
        return L("אי אפשר לשמור בתיקייה \(p). בחר תיקייה אחרת, או אשר לאפליקציה גישה בהגדרות המערכת ← פרטיות ואבטחה ← קבצים ותיקיות.",
                 "Can't save to \(p). Choose another folder, or allow the app in System Settings → Privacy & Security → Files and Folders.")
    }

    /// Fills in a video's real formats (playlist entries and restored downloads start without them).
    private func loadFormats(_ job: Job) async {
        let res = await fetchJSON(job.info.url, useCookies: cookiesActive(job), clientStep: job.fix.extractStep == 1 ? 1 : 0, track: false)
        guard let obj = res.obj, (obj["_type"] as? String) != "playlist" else { return }
        job.learn(VideoInfo(json: obj, url: job.info.url))
    }

    private func expectedDuration(_ job: Job) -> Double? {
        let d = job.info.duration
        guard let r = job.range else { return d }
        let end = min(r.1 ?? .infinity, d ?? .infinity)
        guard end.isFinite else { return nil }
        return max(0, end - r.0)
    }

    /// The name the finished file will have (respects Advanced container overrides and MKV for live streams).
    private func finalPath(_ job: Job) -> String? {
        guard let base = job.basePath else { return nil }
        let ext: String
        if job.opts.needsConversion && !job.opts.exactCut && !job.info.isLive {
            ext = job.opts.conversionContainer
        } else if let custom = job.opts.overriddenExtension {
            ext = custom
        } else if job.opts.kind == .audio {
            ext = job.opts.audioFormat.rawValue
        } else if job.info.isLive {
            return base          // whatever the stream comes in: MP4 as one stream, MKV when picture and sound are joined
        } else {
            ext = "mp4"
        }
        return (base as NSString).deletingPathExtension + "." + ext
    }

    /// Where the finished file should be when yt-dlp stopped before reporting it.
    private func guessOutput(_ job: Job) -> String? {
        if let p = finalPath(job), FileManager.default.fileExists(atPath: p) { return p }
        if let base = job.basePath, FileManager.default.fileExists(atPath: base) { return base }
        return nil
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
        if existed, !isSameVideo(job, path: out, probe: p) { return .otherVideo }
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
        let tolerance = min(max(0.8, (want ?? 0) * 0.15), max(2.5, (want ?? 0) * 0.02))
        if !job.info.isLive, !job.opts.changesLength, let want, let got = p.duration, got < want - tolerance {
            return .truncated(got: got, want: want)
        }
        return .ok
    }

    /// A very short download can be finished before its name is read here: then the file is this attempt's own.
    private func isOwnFile(_ job: Job, _ path: String) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              let written = [a[.creationDate], a[.modificationDate]].compactMap({ $0 as? Date }).max() else { return false }
        // exFAT keeps times in steps of two seconds, so a file finished by the download just before could look like ours
        return written >= job.attemptStarted.addingTimeInterval(-2) && !jobs.contains { $0 !== job && $0.output == path }
    }

    /// If YTD crashes or is force-quit, yt-dlp would go on recording for ever. A small shell process waits next to it:
    /// when YTD is gone it stops the recording and turns what was recorded into a file that plays.
    private func superviseRecording(_ job: Job) {
        guard let file = job.basePath, let pid = job.process?.processIdentifier, let ff = Tools.find("ffmpeg") else { return }
        let script = """
        app=$1; dl=$2; file=$3; ff=$4
        while kill -0 "$app" 2>/dev/null; do kill -0 "$dl" 2>/dev/null || exit 0; sleep 2; done
        kill -0 "$dl" 2>/dev/null || exit 0
        all="$dl $(pgrep -P "$dl" | tr '\\n' ' ')"
        kill -INT $all 2>/dev/null
        i=0; while [ $i -lt 60 ] && kill -0 $all 2>/dev/null; do sleep 1; i=$((i+1)); done
        kill -9 $all 2>/dev/null
        src="$file.part"; [ -f "$src" ] || src="$file"; [ -f "$src" ] || exit 0
        if [ "$src" = "$file" ]; then "$ff" -nostdin -hide_banner -i "$src" 2>&1 | grep -q "Input #0, mpegts" || exit 0; fi
        tmp="${file%.*}.saving.${file##*.}"
        if "$ff" -nostdin -v error -y -i "$src" -map 0:v? -map 0:a? -c copy "$tmp"; then
            mv -f "$tmp" "$file"; [ "$src" = "$file" ] || rm -f "$src"
        else rm -f "$tmp"; fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "ytd-recording", "\(ProcessInfo.processInfo.processIdentifier)", "\(pid)", file, ff]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// Whether the file that already has this job's name holds this job's video. The link inside the file says so; without
    /// one (details aren't embedded), the list of downloads, and then the length.
    private func isSameVideo(_ job: Job, path: String, probe p: MediaProbe) -> Bool {
        if let src = p.source {
            guard let id = job.info.id, !id.isEmpty else { return true }
            return src.contains(job.info.url)
                || (!job.info.idIsFileName && [src, src.removingPercentEncoding ?? src].contains { $0.contains(id) })
        }
        if let earlier = jobs.first(where: { $0 !== job && $0.state == .done && $0.output == path }) {
            return earlier.info.url == job.info.url || (!job.info.idIsFileName && earlier.info.id != nil && earlier.info.id == job.info.id)
        }
        if !job.opts.changesLength, let want = expectedDuration(job), let got = p.duration { return abs(got - want) < 2.5 }
        return true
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
        let fm = FileManager.default
        let u = URL(fileURLWithPath: base)
        let stem = u.deletingPathExtension().lastPathComponent
        for f in workFiles(job) {
            let rest = String(f.lastPathComponent.dropFirst(stem.count))
            let extra = job.opts.extra ?? []
            let keepsStreams = extra.contains("-k") || extra.contains("--keep-video")
            // the separate picture and sound: ".f137.mp4", ".f251-10.webm", ".f140-drc.m4a", ".fhls-1080p.mp4"
            let partial = rest.hasSuffix(".part") || rest.hasSuffix(".ytdl") || rest.contains(".part-Frag")
                || (!keepsStreams && rest.range(of: #"^\.f([0-9]+(-[A-Za-z0-9]+)?|(hls|dash|http)-[A-Za-z0-9_-]+)\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil)
                || rest.range(of: #"^\.temp\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil
            // a cover image fetched only to be embedded (the user didn't ask to keep it)
            let strayCover = !job.opts.thumb && [".webp", ".jpg", ".png"].contains(rest)
                && !extra.contains("--write-thumbnail") && !extra.contains("--write-all-thumbnails")
            if partial || strayCover { try? fm.removeItem(at: f) }
        }
        // If cancelled mid-download and an empty per-video extras folder was created, remove it cleanly
        if job.opts.hasExtras, job.state != .done {
            let parent = u.deletingLastPathComponent()
            let root = URL(fileURLWithPath: (job.outDir ?? outputDir) + (job.folder.map { "/" + $0 } ?? "")).standardizedFileURL
            if parent.standardizedFileURL != root,
               let left = try? fm.contentsOfDirectory(atPath: parent.path), left.isEmpty {
                try? fm.removeItem(at: parent)
            }
        }
    }

    /// Removes everything an attempt that was stopped for its low quality left behind. A short clip may even be finished
    /// before it stops. Files from before this run (an earlier download in that quality) stay.
    private func removeStoppedAttempt(_ job: Job) {
        cleanPartials(job)
        for f in workFiles(job) {
            let written = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.creationDate] as? Date ?? .distantPast
            if written >= job.runStarted { try? FileManager.default.removeItem(at: f) }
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
    func throttledUpdate() async {
        guard ProcessInfo.processInfo.environment["YTD_NOUPDATE"] == nil,
              !liveRecording,        // it can't be updated under a recording, and nothing else should wait hours for one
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

    /// `outdated`: yt-dlp couldn't read the site, which a newer yt-dlp often can.
    func fail(_ job: Job, _ message: String, outdated: Bool = false) {
        job.state = .failed
        job.progress = nil
        job.detail = message
        job.outdated = outdated
        job.note("FAILED: \(message)")
        if job.source == nil {
            lastFailure = Date()
            checkAfterFailure(outdated: outdated)
        }
        writeBridgeStatus(job)
        saveHistory()
        debugReport(job)
        notify(L("ההורדה נכשלה", "Download failed"), job.info.title)
    }

    private func markCancelled(_ job: Job) {
        job.state = .cancelled
        job.progress = nil
        job.detail = L("בוטל", "Cancelled")
        writeBridgeStatus(job)
        saveHistory()
        debugReport(job)
    }

    private func debugReport(_ job: Job) {
        guard ProcessInfo.processInfo.environment["YTD_SNAPSHOT"] != nil else { return }
        let text = "RESULT|\(job.state)|\(job.detail)|\(job.output ?? "-")|warning=\(job.warning)\n" + job.log.map { "  LOG " + $0 }.joined(separator: "\n") + "\n"
        FileHandle.standardError.write(text.data(using: .utf8)!)
    }

    /// Everything needed to understand a failure, for pasting into a message.
    func details(_ job: Job?) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let about = "YTD \(appVersion)\(Tools.isStandalone ? " (standalone)" : "") · yt-dlp \(version) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        guard let job else { return about + "\n" }
        return ([about, "URL: \(job.info.url)", "Options: \(job.subtitle)", "Status: \(job.detail)", ""] + job.log).joined(separator: "\n")
    }
    func copyDetails(_ job: Job) { copy(details(job)) }

    /// (Text YTD itself puts on the clipboard is not offered back as a link.)
    func copy(_ text: String) {
        guard !isTestRun else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastPasteboardChange = NSPasteboard.general.changeCount
    }

    func run(_ job: Job) async {
        if job.source != nil { await runFile(job); return }
        await download(job)
        if let d = job.workDir { try? FileManager.default.removeItem(atPath: d); job.workDir = nil }
    }

    private func download(_ job: Job) async {
        job.state = .running
        job.runStarted = Date()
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
        let text = job.opts.kind == .subs
        if text {
            let d = NSTemporaryDirectory() + "ytd-text-" + UUID().uuidString
            try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
            job.workDir = d
        }
        if (text && job.opts.subLangs == nil) || (job.info.formatsUnknown && job.opts.kind == .video && job.opts.codec == .h264
           && (job.opts.maxHeight == 0 || job.opts.maxHeight > 1080)) {
            job.detail = L("בודק אילו איכויות זמינות…", "Checking available qualities…")
            await loadFormats(job)
        }
        if text, job.opts.subLangs?.isEmpty == true { fail(job, L("אין כתוביות לסרטון הזה", "This video has no subtitles")); return }

        if let from = firstSection(job.opts.extra ?? []), let length = job.info.duration, from >= length {
            fail(job, L("הקטע שבפרמטרים של \"מתקדם\" מתחיל ב-\(formatTime(from)), אבל הסרטון נגמר ב-\(formatTime(length))", "The part in the Advanced parameters starts at \(formatTime(from)), but the video ends at \(formatTime(length))"))
            return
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
            job.attemptStarted = Date()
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
                if job.cancelRequested {        // cancelled while the account was being read (macOS may be asking)
                    if let f = cookies.file { try? FileManager.default.removeItem(at: f) }
                    continue
                }
            }
            let watchdog = startWatchdog(job)
            let r = await runProcess(stallTest ? "/bin/sleep" : yt,
                                     stallTest ? ["600"] : buildArgs(job, attempt: attempt, cookies: cookies.args),
                                     captureOut: false,
                                     started: { p in DispatchQueue.main.async {
                                         job.process = p
                                         if job.cancelRequested { p.interrupt() }
                                     } },
                                     onLine: { line, isErr in
                                         DispatchQueue.main.async { AppModel.shared?.handle(line, job, isErr: isErr) }
                                     })
            watchdog.cancel()
            job.process = nil
            if let f = cookies.file { try? FileManager.default.removeItem(at: f) }
            let err = r.err.split(separator: "\n")
                .filter { !$0.hasPrefix("POST|") && !$0.contains("Unknown codec") }.joined(separator: "\n")
            // ("Interrupted by user" after YTD itself stopped yt-dlp isn't what went wrong)
            if job.existingFile != nil || job.qualityAbort != nil || job.stalled { job.errorLine = "" } else if !err.isEmpty { lastError = err }
            job.note("exit code \(r.status)")
            // a mistake in the advanced parameters won't fix itself by retrying: say which one
            // (the program calls itself "yt-dlp", or "yt-dlp_macos" in the standalone app and the GitHub copy)
            if r.status != 0, !(job.opts.extra ?? []).isEmpty,
               let bad = err.split(separator: "\n").first(where: {
                   $0.range(of: #"^yt-dlp\S*: error:"#, options: .regularExpression) != nil || $0.contains("Unsafe conversion")
                       || $0.contains("Invalid format specification")
                       || (job.opts.overridesFormat && $0.contains("Requested format is not available")) }) {
                fail(job, L("yt-dlp לא קיבל את הפרמטרים המתקדמים: \(bad)", "yt-dlp rejected the advanced parameters: \(bad)"))
                return
            }

            if job.cancelRequested {
                // stopping a live recording keeps what was recorded so far
                if job.info.isLive {
                    switch await validate(job, existed: false) {
                    case .ok: await finish(job, note: L("ההקלטה נשמרה", "Recording saved")); return
                    case .noVideo: await finish(job, note: L("ההקלטה נשמרה, אבל בלי תמונה", "Recording saved, but without a picture"), warning: true); return
                    case .noAudio: await finish(job, note: L("ההקלטה נשמרה, אבל בלי קול", "Recording saved, but without sound"), warning: true); return
                    default: break
                    }
                }
                if job.cancelledByUser { cleanPartials(job) }
                markCancelled(job)
                return
            }

            // We stopped it ourselves because a file with this name already exists: look at what it is
            if job.qualityAbort == nil, let existing = job.existingFile {
                job.existingFile = nil
                if job.info.isLive {        // an earlier recording of the same stream: this one is new, keep both
                    job.dupCount += 1
                    job.nameSuffix = " (\(job.dupCount + 1))"
                    continue
                }
                job.output = existing
                switch await validate(job, existed: true) {
                case .ok:
                    // If the user asked for an ffmpeg post-processing step, run it directly on the existing file
                    if job.opts.ffmpeg != nil {
                        await finish(job, note: L("מעובד מהקובץ הקיים", "Processed from existing file"), runFFmpegEvenIfExisted: true)
                    } else {
                        job.alreadyExisted = true
                        await finish(job, note: L("הקובץ כבר היה קיים", "File already existed"))
                    }
                    return
                case .otherVideo:
                    // same name, different video → keep both
                    job.dupCount += 1
                    job.nameSuffix = " (\(job.dupCount + 1))"
                    job.note("a different video already uses this file name → saving as\(job.nameSuffix)")
                    job.output = nil
                    if job.dupCount < 200 { attempt -= 1 }       // nothing went wrong: it doesn't count as a try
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
                removeStoppedAttempt(job)
                if await applyQualityRemedy(job, gap) { continue }
                // nothing gave more → take the best there was, and say so
                job.fix.acceptLow = true
                job.qualityUncertain = !gap.certain
                if let best = job.fix.bestStep { job.fix.extractStep = best }
                continue
            }

            let failure: Failure? = job.stalled ? .network : (r.status == 0 ? nil : classify(err, lastPP: job.lastPP))
            let existed = false      // an existing file was already dealt with above, before anything was downloaded

            if text, failure == nil {
                if let problem = takeText(job) { fail(job, problem) }
                else { await finish(job, note: job.alreadyExisted ? L("הקובץ כבר היה קיים", "File already existed") : nil) }
                return
            }
            // Judge by the file, not only by the exit code: yt-dlp can report an error after the video itself is
            // safely on disk (a subtitle or cover failed), and can report success for a broken file.
            if !text, failure == nil || (job.output != nil && failure != .convert) {
                switch await validate(job, existed: existed) {
                case .ok:
                    if failure == nil {
                        job.alreadyExisted = existed
                        let (note, warn) = successNote(job, existed: existed)
                        // nobody stopped it: the stream ended, or the connection to it did
                        await finish(job, note: job.info.isLive ? L("השידור הסתיים או התנתק. ההקלטה נשמרה", "The stream ended or disconnected. Recording saved") : note, warning: warn)
                    } else {
                        await finish(job, note: L("הסרטון ירד, אבל חלק מהתוספות נכשלו", "The video was saved, but some extras failed"), warning: true)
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
                        await finish(job, note: note, warning: warn)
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
                    await finish(job, note: L("ירד בלי אודיו", "Saved without sound"), warning: true)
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
                fail(job, folderMessage(job.outDir))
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
                    let type = job.opts.joinedContainer
                    let original = (base as NSString).deletingPathExtension + "." + type
                    if FileManager.default.fileExists(atPath: original) {
                        job.output = original
                        await finish(job, note: L("ההמרה ל-H.264 נכשלה. הקובץ נשמר בקודק המקורי (\(type.uppercased())).", "Converting to H.264 failed. Saved in the original codec (\(type.uppercased()))."), warning: true)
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
                    fail(job, L("יוטיוב חוסם כרגע הורדות בלי התחברות. התחבר דרך הדפדפן ונסה שוב.", "YouTube is blocking downloads without a sign-in right now. Sign in through your browser and retry."), outdated: true)
                    return
                }
                fail(job, friendlyError(lastError, f), outdated: true)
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

    /// Awaits the optional Advanced ffmpeg step so `run()` doesn't return early and stall the queue/badge/keepAwake.
    private func finish(_ job: Job, note: String?, warning: Bool = false, runFFmpegEvenIfExisted: Bool = false) async {
        var finalNote = note
        var finalWarn = warning
        tidySubtitles(job)
        if let step = job.opts.ffmpeg, !job.ffDone, (!job.alreadyExisted || runFFmpegEvenIfExisted), let input = job.output {
            job.ffDone = true
            job.state = .processing
            switch await runFFmpeg(job, step, input) {
            case .made(let out):
                if !step.keepOriginal { try? FileManager.default.trashItem(at: URL(fileURLWithPath: input), resultingItemURL: nil) }
                job.output = out
            case .cancelled:
                finalNote = L("העיבוד בוטל. נשמר הקובץ המקורי.", "Processing cancelled. The original file was kept.")
                finalWarn = true
            case .failed(let why):
                finalNote = L("העיבוד ב-ffmpeg נכשל, נשמר הקובץ המקורי: \(why)", "ffmpeg processing failed, the original file was kept: \(why)")
                finalWarn = true
            }
        }
        job.state = .done
        job.progress = 1
        job.warning = finalWarn
        var size = ""
        if let out = job.output,
           let bytes = (try? FileManager.default.attributesOfItem(atPath: out))?[.size] as? NSNumber {
            size = fileSize(bytes.int64Value)
        }
        job.detail = [finalNote ?? L("הושלם", "Done"), size].filter { !$0.isEmpty }.joined(separator: " · ")
        job.date = Date()
        cleanPartials(job)      // nothing half-made stays next to the finished file
        job.note("DONE: \(job.detail)")
        writeBridgeStatus(job)
        saveHistory()
        debugReport(job)
        notify(job.source != nil ? L("העיבוד הושלם", "Processing complete") : L("ההורדה הושלמה", "Download complete"), job.info.title)
    }

    /// The subtitle files next to a finished video: Hebrew under its usual code ("he", which players know), and for a
    /// clip only its own lines, timed from its start. The DaVinci panel cuts its subtitles itself.
    private func tidySubtitles(_ job: Job) {
        guard job.opts.subs, let base = job.basePath else { return }
        let fm = FileManager.default
        let stem = URL(fileURLWithPath: base).deletingPathExtension().lastPathComponent
        for f in workFiles(job) where f.pathExtension == "srt" {
            // a file from an earlier download was already treated
            let written = (try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date ?? .distantPast
            guard written >= job.runStarted.addingTimeInterval(-2) else { continue }
            var file = f
            let lang = String(f.deletingPathExtension().lastPathComponent.dropFirst(stem.count))      // ".iw", ".iw-IL"
            if lang == ".iw" || lang.hasPrefix(".iw-") {
                let he = f.deletingLastPathComponent().appendingPathComponent(stem + ".he" + lang.dropFirst(3) + ".srt")
                try? fm.removeItem(at: he)
                if (try? fm.moveItem(at: f, to: he)) != nil { file = he }
            }
            guard job.bridgeID == nil, let r = job.range, !job.info.isLive, let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            if let cut = clipSubtitles(text, from: r.0, to: r.1) { try? cut.write(to: file, atomically: true, encoding: .utf8) }
            else { try? fm.removeItem(at: file) }       // nobody speaks in this part
        }
    }

    /// Asks a running download to stop, and forces it only when it has really stopped doing anything: a long live
    /// recording needs time to be finished into a file that plays.
    func stopProcess(_ p: Process, _ job: Job) {
        p.interrupt()
        let quiet = job.info.isLive ? 45.0 : 5.0
        Task {
            var size = partialSize(job), still = 0.0
            while p.isRunning {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let now = partialSize(job)
                if job.info.isLive, now != size { size = now; still = 0 } else { still += 1 }
                if still >= quiet { killTree(p); return }
            }
        }
    }

    /// Work on a file that is already on this Mac. The new file goes next to it, or to the downloads folder when that place
    /// can't be written to (a camera's card, a network drive).
    private func runFile(_ job: Job) async {
        guard let source = job.source, let step = job.opts.ffmpeg else { return }
        job.state = .processing
        job.progress = nil
        job.errorLine = ""
        job.warning = false
        job.fileMissing = false
        job.detail = L("מעבד עם ffmpeg…", "Processing with ffmpeg…")
        let fm = FileManager.default
        guard fm.fileExists(atPath: source) else { fail(job, L("הקובץ לא נמצא. הוא הועבר או נמחק.", "File not found. It was moved or deleted.")); return }
        var dir = (source as NSString).deletingLastPathComponent
        let test = dir + "/.ytd-write-test-\(UUID().uuidString)"
        if fm.createFile(atPath: test, contents: Data("x".utf8)) { try? fm.removeItem(atPath: test) }
        else { dir = outputDir; try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        switch await runFFmpeg(job, step, source, into: dir) {
        case .cancelled: markCancelled(job)
        case .failed(let why): fail(job, L("העיבוד נכשל: \(why)", "Processing failed: \(why)"))
        case .made(let out):
            job.output = out
            job.ffDone = true
            await finish(job, note: nil)
        }
    }

    /// The text of a video that was asked for without the video: the files yt-dlp left in the work folder become subtitles
    /// or a transcript in the downloads folder. Nothing that is already there is replaced. → an error's text, or nil.
    private func takeText(_ job: Job) -> String? {
        guard let work = job.workDir else { return nil }
        let fm = FileManager.default, dir = (job.outDir ?? outputDir) + (job.folder.map { "/" + $0 } ?? "")
        let ext = (job.opts.textFormat ?? .srt).rawValue
        var made: [String] = []
        for n in ((try? fm.contentsOfDirectory(atPath: work)) ?? []).filter({ $0.hasSuffix(".srt") }).sorted() {
            guard var text = try? String(contentsOfFile: work + "/" + n, encoding: .utf8) else { continue }
            if let r = job.range { text = clipSubtitles(text, from: r.0, to: r.1) ?? "" }
            if ext == "txt" { text = transcript(text) ?? "" }
            if text.trimmed.isEmpty { continue }
            // ("en-orig" is English; "iw" is Hebrew's old code)
            var name = (n as NSString).deletingPathExtension, lang = ""
            if let r = name.range(of: #"\.[A-Za-z]{2,3}(-[A-Za-z0-9_-]+)?$"#, options: .regularExpression) {
                lang = name[r].replacingOccurrences(of: "-orig", with: "").replacingOccurrences(of: #"^\.iw\b"#, with: ".he", options: .regularExpression)
                name.removeSubrange(r)
            }
            var i = 1
            while true {
                let to = "\(dir)/\(name)\(i > 1 ? " (\(i))" : "")\(lang).\(ext)"
                let there = fm.fileExists(atPath: to)
                if there, (try? String(contentsOfFile: to, encoding: .utf8)) != text { i += 1; continue }      // another text by that name
                job.alreadyExisted = there
                do { try text.write(toFile: to, atomically: true, encoding: .utf8) } catch { job.needsFolder = true; return folderMessage(dir) }
                made.append(to)
                break
            }
        }
        job.output = made.first
        return made.isEmpty ? L("אין כתוביות לסרטון הזה", "This video has no subtitles") : nil
    }

    private enum FFResult { case made(String), cancelled, failed(String) }

    /// Runs the ffmpeg step. The file it works on isn't touched.
    private func runFFmpeg(_ job: Job, _ step: FFStep, _ input: String, into dir: String? = nil) async -> FFResult {
        guard let ff = Tools.find("ffmpeg") else { return .failed(L("ffmpeg לא נמצא", "ffmpeg not found")) }
        let base = (dir ?? (input as NSString).deletingLastPathComponent) + "/" + ((input as NSString).lastPathComponent as NSString).deletingPathExtension
        let ext = step.ext.isEmpty ? (input as NSString).pathExtension : step.ext
        var out = "\(base) [\(step.tag)].\(ext)"
        var n = 2
        while FileManager.default.fileExists(atPath: out) { out = "\(base) [\(step.tag)] (\(n)).\(ext)"; n += 1 }
        let duration = (await probeMedia(input))?.duration ?? expectedDuration(job)
        if job.cancelRequested { job.cancelRequested = false; return .cancelled }
        var plan = step.sizeMB.flatMap { mb in duration.flatMap { sizePlan(mb, $0) } }
        if let mb = step.sizeMB, plan == nil { return .failed(L("הסרטון ארוך מדי בשביל קובץ של \(sizeText(mb)) מ״ב", "the video is too long for a \(sizeText(mb)) MB file")) }
        var tries = 0
        while true {
            tries += 1
            let args = plan.map { smallArgs($0) } ?? step.args
            job.detail = L("מעבד עם ffmpeg…", "Processing with ffmpeg…")
            job.progress = nil
            job.note("ffmpeg: " + shellJoin(args) + " → " + out)
            let lastErrBox = LockedBox("")
            let r = await runProcess(ff, ["-hide_banner", "-nostdin", "-y", "-i", input] + args + ["-progress", "pipe:1", "-nostats", out],
                                     captureOut: false,
                                     started: { p in DispatchQueue.main.async {
                                         job.process = p
                                         if job.cancelRequested { p.interrupt() }
                                     } },
                                     onLine: { line, isErr in
                                         if isErr { if !line.trimmed.isEmpty { lastErrBox.set(line) }; return }
                                         guard line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)), let d = duration, d > 0 else { return }
                                         let pct = min(1, us / 1_000_000 / d)
                                         DispatchQueue.main.async {
                                             job.progress = pct
                                             job.detail = L("מעבד עם ffmpeg · \(Int(pct * 100))%", "Processing with ffmpeg · \(Int(pct * 100))%")
                                         }
                                     })
            job.process = nil
            let lastErr = lastErrBox.get()
            let size = ((try? FileManager.default.attributesOfItem(atPath: out))?[.size] as? NSNumber)?.int64Value ?? 0
            if job.cancelRequested || r.status != 0 || size < 512 {
                try? FileManager.default.removeItem(atPath: out)
                job.note("ffmpeg failed (\(r.status)): \(lastErr)")
                if job.cancelRequested { job.cancelRequested = false; return .cancelled }
                return .failed(lastErr)
            }
            // encoders only aim at a rate: when the file came out over the limit, aim lower and do it again
            if let mb = step.sizeMB, let p = plan, Double(size) > mb * 1e6, tries < 6 {
                job.note("\(size) bytes is over the limit of \(sizeText(mb)) MB")
                plan = (Int(Double(p.video) * mb * 1e6 / Double(size) * 0.95), p.audio, p.height)
                try? FileManager.default.removeItem(atPath: out)
                continue
            }
            return .made(out)
        }
    }
}
