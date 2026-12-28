// Core data models: DownloadOptions, VideoInfo, PlaylistInfo, TimeRange, HistoryItem, Job.

import Foundation

// MARK: - Download options

/// `subs`: only the text, as a subtitle file or a clean transcript.
enum MediaKind: String, Codable { case video, audio, subs }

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

enum TextFormat: String, CaseIterable, Codable {
    case srt, txt
    var title: String { self == .txt ? L("תמלול (TXT)", "Transcript (TXT)") : L("כתוביות (SRT)", "Subtitles (SRT)") }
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
    var subLangs: [String]?     // the exact subtitle tracks this video has for Hebrew and English (nil: not known yet)
    var textFormat: TextFormat? // only the text: as subtitles (nil/.srt) or as a transcript
    var audioLang: String?      // nil: the language the video was made in
    var extra: [String]?        // advanced: more yt-dlp parameters
    var ffmpeg: FFStep?         // advanced: ffmpeg processing after the download

    /// The advanced parameters pick the streams themselves, so the app's quality checks don't apply.
    var overridesFormat: Bool {
        let ex = extra ?? []
        return ex.enumerated().contains { i, a in
            // "-f137+140" and "-tmp3" are short flags with their value attached
            let long = a.hasPrefix("--")
            let n = long ? String(a.split(separator: "=").first ?? "") : String(a.prefix(2))
            if ["-t", "--preset-alias"].contains(n) {       // yt-dlp's presets: these three choose the streams too
                let value = a.count > n.count ? String(a.dropFirst(n.count + (long ? 1 : 0))) : (i + 1 < ex.count ? ex[i + 1] : "")
                return ["mp3", "aac", "mp4"].contains(value)
            }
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

    /// The value of the last of these parameters in Advanced ("--flag value", "--flag=value", "-tvalue").
    private func extraValue(_ flags: String...) -> String? {
        let ex = extra ?? []
        var found: String?
        for (i, a) in ex.enumerated() {
            for f in flags {
                if a == f, i + 1 < ex.count { found = ex[i + 1] }
                else if f.hasPrefix("--"), a.hasPrefix(f + "=") { found = String(a.dropFirst(f.count + 1)) }
                else if !f.hasPrefix("--"), a.hasPrefix(f), a.count > 2 { found = String(a.dropFirst(2)) }
            }
        }
        return found
    }

    /// The file type chosen in Advanced: a container (`--remux-video`, `--recode-video`, `--merge-output-format`),
    /// an audio format, or one of yt-dlp's presets (`-t mp3`), if any.
    var overriddenExtension: String? {
        for flag in ["--remux-video", "--recode-video", "--merge-output-format"] {
            if let v = extraValue(flag) { return v.split(separator: "/").first.map(String.init)?.lowercased() }
        }
        let preset = extraValue("-t", "--preset-alias").flatMap { ["mp3", "aac", "mp4", "mkv"].contains($0) ? $0 : nil }
        let extracts = kind == .audio || (extra ?? []).contains { $0 == "-x" || $0 == "--extract-audio" }
        guard let v = (extracts ? extraValue("--audio-format") : nil) ?? preset, v != "best" else { return nil }
        // what yt-dlp names the files of these formats
        return ["aac": "m4a", "alac": "m4a", "vorbis": "ogg"][v] ?? v.lowercased()
    }

    var hasExtras: Bool { subs || thumb || infoFile }

    /// The height we'll actually get.
    var targetHeight: Int? {
        let cap = maxHeight == 0 ? Int.max : maxHeight
        if let vm = videoMax { return min(cap, vm) }
        return maxHeight == 0 ? nil : maxHeight
    }

    var needsConversion: Bool {
        // (streams picked in Advanced are kept as they are)
        kind == .video && codec == .h264 && !overridesFormat && (targetHeight ?? Int.max) > maxH264
    }

    /// The file type a conversion ends in: MP4, or the MKV/MOV asked for in Advanced.
    var conversionContainer: String {
        guard let e = overriddenExtension, ["mkv", "mov"].contains(e) else { return "mp4" }
        return e
    }
    /// What picture and sound are joined into before the conversion. It must be another type: yt-dlp converts by file
    /// type, and leaves a file that already has the right one as it is, in its original codec.
    var joinedContainer: String { conversionContainer == "mkv" ? "mp4" : "mkv" }

    /// The advanced parameters without the ones for the file type, which a conversion already takes into account.
    var extraWithoutContainer: [String] {
        let flags = ["--merge-output-format", "--remux-video", "--recode-video"]
        let ex = extra ?? []
        var out: [String] = [], skip = false
        for (i, a) in ex.enumerated() {
            if skip { skip = false; continue }
            if flags.contains(a) || (["-t", "--preset-alias"].contains(a) && i + 1 < ex.count && ex[i + 1] == "mkv") { skip = true; continue }
            if !flags.contains(where: { a.hasPrefix($0 + "=") }), !["-tmkv", "--preset-alias=mkv"].contains(a) { out.append(a) }
        }
        return out
    }

    /// `isLive`: a recording is never converted, so nothing is said about it.
    func summary(isLive: Bool = false) -> String {
        var parts: [String] = []
        if kind == .subs {
            return ([(textFormat ?? .srt).title] + (subLangs?.count == 1 ? [languageName(subLangs![0])] : [])).joined(separator: " · ")
        }
        if kind == .audio {
            parts.append(audioFormat.rawValue.uppercased())
        } else {
            parts.append(targetHeight.map { qualityLabel($0) } ?? L("הטובה ביותר", "Best"))
            if exactCut && codec != .h264 { parts.append(L("H.264 (חיתוך מדויק)", "H.264 (exact cut)")) }
            else if !needsConversion { parts.append(codec.title) }
            else if !isLive { parts.append(L("H.264 (המרה)", "H.264 (converted)")) }
        }
        if let l = audioLang { parts.append(languageName(l)) }
        if subs { parts.append(L("כתוביות", "Subtitles")) }
        if thumb { parts.append(L("תמונה", "Thumbnail")) }
        if infoFile { parts.append(L("תיאור", "Description")) }
        if let e = extra, !e.isEmpty { parts.append("yt-dlp+") }
        if let f = ffmpeg { parts.append("ffmpeg: \(f.tag)") }
        return parts.joined(separator: " · ")
    }

    /// `mpegts`: how a live stream is written while it is recorded. See `VideoInfo.recordsInMpegts`.
    func args(softwareEncode: Bool = false, isLive: Bool = false, mpegts: Bool = true) -> [String] {
        #if arch(arm64)
        let vt = "-q:v 60"
        #else
        let vt = "-b:v 40M"
        #endif
        var a: [String]
        if kind == .subs {
            // only the text. An error counts here (no --ignore-errors): there is nothing else to save
            let langs = subLangs.flatMap { $0.isEmpty ? nil : $0.joined(separator: ",") } ?? "he,iw,en,en-(?!orig).*"
            return ["--skip-download", "--write-subs", "--write-auto-subs", "--sub-langs", langs + ",-live_chat", "--convert-subs", "srt", "--sleep-subtitles", "1"]
        }
        // "lang" in the sorting: the language the video was made in comes before the file type, or a dubbed AAC would win
        // over the original Opus. A language that was picked is asked for by name.
        let lang = audioLang.map { "[language=\($0)]" }
        let video = lang.map { "bv+ba\($0)/b\($0)/bv*+ba/b" } ?? "bv*+ba/b", audio = lang.map { "ba\($0)/b\($0)/ba/b" } ?? "ba/b"
        if kind == .audio {
            switch audioFormat {
            case .mp3: a = ["-f", audio, "-x", "--audio-format", "mp3", "--audio-quality", "0"]
            // --audio-quality 0: ignored when remuxing existing M4A, prevents low-bitrate AAC when transcoding from Opus
            case .m4a: a = ["-f", audio, "-S", "lang,acodec:m4a", "-x", "--audio-format", "m4a", "--audio-quality", "0"]
            }
        } else {
            // "hdr:SDR" first: an HDR stream converted or opened without tone mapping looks washed out
            let res = maxHeight == 0 ? "res" : "res:\(maxHeight)"
            // Live streams use MKV + MPEG-TS so stopping/crashing never loses the recording due to a missing MP4 moov atom
            let container = isLive ? "mkv" : "mp4"
            if isLive && needsConversion {
                // a recording is never converted: that would start when it is stopped and could take as long as the stream
                a = ["-f", video, "-S", "hdr:SDR,\(res),vcodec:h264,lang,acodec:m4a", "--merge-output-format", container]
            } else if codec == .h264 && !needsConversion {
                a = ["-f", video, "-S", "hdr:SDR,vcodec:h264,\(res),lang,acodec:m4a", "--merge-output-format", container]
            } else if codec == .h264 && exactCut {
                // Exact clips already re-encode video+audio to H.264+AAC via ffmpeg_o in buildArgs:
                // skip --recode-video to avoid encoding the clip twice.
                let convRes = (maxHeight == 0 || maxHeight > 2160) ? "res:2160" : res
                a = ["-f", video, "-S", "hdr:SDR,\(convRes),lang", "--merge-output-format", "mp4"]
            } else if codec == .h264 {
                // H.264 encoding tops out at 4K
                let convRes = (maxHeight == 0 || maxHeight > 2160) ? "res:2160" : res
                let enc = softwareEncode ? "-c:v libx264 -crf 17 -preset medium" : "-c:v h264_videotoolbox \(vt)"
                a = ["-f", video, "-S", "hdr:SDR,\(convRes),lang", "--merge-output-format", joinedContainer, "--recode-video", conversionContainer,
                     // a site's single ready-made file isn't joined, so it is moved to that type first
                     "--use-postprocessor", "FFmpegVideoRemuxer:preferedformat=\(joinedContainer)",
                     "--postprocessor-args", "VideoConvertor:\(enc) -pix_fmt yuv420p -c:a aac -b:a 320k"]
            } else {
                // Resolution first, then the chosen codec (falls back to the next best if the video lacks it)
                a = ["-f", video, "-S", "hdr:SDR,\(res),vcodec:\(codec.sortName),lang,acodec:m4a", "--merge-output-format", container]
            }
            // both survive being cut off in the middle; MPEG-TS can't hold VP9 or AV1 (the picture would be lost)
            if isLive { a += mpegts ? ["--hls-use-mpegts"] : ["--no-hls-use-mpegts", "--downloader-args", "ffmpeg_o:-movflags +frag_keyframe+empty_moov"] }
        }
        if subs {
            // --ignore-errors: a subtitle that fails (YouTube often refuses translated ones) must not cancel the video
            a += ["--write-subs"] + (autoSubs == false ? [] : ["--write-auto-subs"])
            // YouTube still calls Hebrew by its old code, "iw"; creators' tracks may carry a region ("en-GB")
            let langs = subLangs.flatMap { $0.isEmpty ? nil : $0.joined(separator: ",") }
                ?? (autoSubs == false ? "he.*,iw.*,en.*" : "he,iw,en,en-(?!orig).*")
            a += ["--sub-langs", langs + ",-live_chat", "--convert-subs", "srt", "--ignore-errors", "--sleep-subtitles", "1"]
        }
        if thumb { a += ["--write-thumbnail", "--convert-thumbnails", "jpg"] }
        if embed { a += ["--embed-metadata", "--embed-thumbnail", "--convert-thumbnails", "jpg"] }
        return a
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
    var manualSubs: [String]?   // language codes of the creator's subtitles (nil: details not loaded)
    var automaticSubs: [String] = []
    var audioLangs: [String] = []       // the languages it can be heard in, the original first (empty: only one)
    var subChoices: [SubtitleChoice]?   // for a download of the text alone (nil: details not loaded)
    var idIsFileName = false    // a direct link to a file: its "id" is only the file's name, not the site's own number

    /// The tracks to ask for: one for Hebrew and one for English, the creator's own before YouTube's automatic one.
    func subtitleTracks(auto: Bool) -> [String]? {
        manualSubs.map { pickSubtitleTracks(manual: $0, automatic: auto ? automaticSubs : []) }
    }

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
        idIsFileName = (json["extractor_key"] as? String) == "Generic"
        manualSubs = (json["subtitles"] as? [String: Any]).map { $0.keys.sorted() } ?? []
        automaticSubs = (json["automatic_captions"] as? [String: Any]).map { $0.keys.sorted() } ?? []
        audioLangs = audioLanguages(formats)
        subChoices = subtitleChoices(manual: manualSubs ?? [], automatic: automaticSubs, language: json["language"] as? String)
    }

    /// A link whose details haven't been read yet, or (`file`) a file that is already on this Mac.
    init(link: String, file: LocalFile? = nil) {
        url = link
        title = file.map { ($0.name as NSString).deletingPathExtension } ?? link.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        uploader = ""
        duration = file?.duration
        thumbnail = nil
        maxHeight = nil
        heights = []
        maxH264 = 100_000
        codecMax = [:]
        fps = nil
        id = nil
        chapters = []
        isPlaylist = false
        liveStatus = nil
        hasAudio = nil
        videoFormatCount = 0
    }

    /// A video listed inside a playlist: we know its name and link, not yet its formats.
    init?(playlistEntry e: [String: Any]) {
        guard let u = (e["url"] as? String) ?? (e["webpage_url"] as? String), looksLikeURL(u),
              let t = e["title"] as? String, !t.hasPrefix("[Private video]"), !t.hasPrefix("[Deleted video]"),
              (e["ie_key"] as? String) != "YoutubeTab",     // a list inside a list (channel tabs), not a video
              !(isYouTube(u) && ((e["_type"] as? String) == "playlist" || u.contains("/playlist?")))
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
        liveStatus = h.pending?.isLive == true ? "is_live" : nil     // stopping a recording must keep it, also after a relaunch
        hasAudio = nil
        videoFormatCount = 0
    }

    /// True when formats weren't loaded yet (playlist entries, restored downloads).
    var formatsUnknown: Bool { heights.isEmpty && codecMax.isEmpty }

    /// Whether a live recording with these choices comes in H.264, which MPEG-TS can hold.
    func recordsInMpegts(_ o: DownloadOptions) -> Bool {
        guard !codecMax.isEmpty, o.kind == .video else { return true }
        if o.overridesFormat { return Set(codecMax.keys) == [.h264] }
        return o.codec == .h264 ? !o.needsConversion : codecMax[o.codec] == nil && codecMax[.h264] == maxHeight
    }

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

func pickSubtitleTracks(manual: [String], automatic: [String]) -> [String] {
    [["he", "iw"], ["en"]].compactMap { codes in
        func track(_ list: [String]) -> String? {
            list.first(where: codes.contains) ?? list.first { l in codes.contains { l.hasPrefix($0 + "-") } }
        }
        return track(manual) ?? track(automatic)
    }
}

private func langBase(_ l: String?) -> String {
    let b = (l ?? "").lowercased().split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
    return b == "iw" ? "he" : b
}

/// The languages the video can be heard in, the original first. Empty when there is nothing to choose.
func audioLanguages(_ formats: [[String: Any]]) -> [String] {
    var rank: [String: Double] = [:]
    for f in formats {
        guard let l = f["language"] as? String, l.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil, (f["acodec"] as? String) != "none" else { continue }
        rank[l] = max(rank[l] ?? -.infinity, (f["language_preference"] as? NSNumber)?.doubleValue ?? -1)
    }
    let list = rank.keys.sorted { (rank[$0]!, $1) > (rank[$1]!, $0) }
    // (an original in "en-US" is also in some formats as plain "en": the same sound)
    let others = list.dropFirst().filter { $0 != list[0].split(separator: "-")[0] }
    return others.isEmpty ? [] : [list[0]] + others
}

struct SubtitleChoice: Hashable { let code: String; let auto: Bool }

/// The subtitles to choose from when only the text is wanted, the best first: in the video's own language, then the
/// creator's others (Hebrew and English first), then YouTube's automatic Hebrew and English.
func subtitleChoices(manual: [String], automatic: [String], language: String?) -> [SubtitleChoice] {
    let own = manual.filter { $0 != "live_chat" }, orig = automatic.first { $0.hasSuffix("-orig") }, spoken = langBase(language ?? orig)
    var list: [SubtitleChoice] = []
    func add(_ code: String?, _ auto: Bool) {
        guard let code, !list.contains(where: { $0.code == code || (auto && langBase($0.code) == langBase(code)) }) else { return }
        list.append(SubtitleChoice(code: code, auto: auto))
    }
    if !spoken.isEmpty {
        add(own.first { $0 == language } ?? own.first { langBase($0) == spoken }, false)
        if list.isEmpty { add(orig ?? automatic.first { langBase($0) == spoken }, true) }
    }
    for l in pickSubtitleTracks(manual: own, automatic: []) + own { add(l, false) }
    for l in pickSubtitleTracks(manual: [], automatic: automatic) { add(l, true) }
    return list
}

/// From the advanced parameters, only those about the connection: the rest is about a picture and a sound that a download
/// of the text alone doesn't have.
func networkArgs(_ extra: [String]) -> [String] {
    let alone = ["-4", "-6", "--force-ipv4", "--force-ipv6", "--no-check-certificates", "--legacy-server-connect"]
    let valued = ["-r", "--limit-rate", "--proxy", "--geo-verification-proxy", "--xff", "--extractor-args", "--socket-timeout", "--retries", "--referer", "--add-headers", "--add-header",
                  "--user-agent", "--impersonate", "--source-address", "--sleep-requests", "-u", "--username", "-p", "--password", "--video-password"]
    return extra.enumerated().filter { i, a in
        alone.contains(a) || valued.contains(a) || (i > 0 && valued.contains(extra[i - 1])) || valued.contains { $0.hasPrefix("--") && a.hasPrefix($0 + "=") }
    }.map(\.element)
}

/// An SRT file's cues. They are found by their timing line, since YouTube's automatic subtitles have blank-looking lines
/// inside a cue.
private func srtCues(_ srt: String) -> [(a: Double, b: Double, text: [String])] {
    func seconds(_ t: Substring) -> Double? {
        let p = t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let s = Double(p[2].split(separator: " ").first ?? "") else { return nil }
        return h * 3600 + m * 60 + s
    }
    var cues: [(a: Double, b: Double, text: [String])] = []
    var open = false
    for line in srt.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: "\n") {
        if let arrow = line.range(of: "-->"), let a = seconds(line[..<arrow.lowerBound]), let b = seconds(line[arrow.upperBound...]) {
            // the number above a timing line belongs to this cue, not to the one before
            if open, let last = cues.last?.text.last, Int(last.trimmed) != nil { cues[cues.count - 1].text.removeLast() }
            cues.append((a, b, []))
            open = true
        } else if open {
            cues[cues.count - 1].text.append(line)
        }
    }
    return cues
}

/// One line as people read it: no formatting tags, "[music]" or notes of a song.
private func spokenLine(_ line: String) -> String {
    var l = line.replacingOccurrences(of: #"<[^>]*>|\{\\[^}]*\}"#, with: "", options: .regularExpression)
    // "&amp;" last: "&amp;lt;" is the text "&lt;"
    for (e, c) in [("lt", "<"), ("gt", ">"), ("quot", "\""), ("#39", "'"), ("nbsp", " "), ("lrm", ""), ("rlm", ""), ("amp", "&")] { l = l.replacingOccurrences(of: "&\(e);", with: c) }
    for (p, c) in [(#"\[[^\]]*\]|[♪♫]"#, " "), (#"^\s*\([^)]*\)\s*$"#, ""), (#"\s+"#, " ")] { l = l.replacingOccurrences(of: p, with: c, options: .regularExpression) }
    return l.trimmed
}

/// Subtitles as running text: no times, no line that YouTube's rolling captions show twice, a paragraph where the speaker
/// pauses or a long one ends a sentence, a new line where the speaker changes. nil = nobody speaks.
func transcript(_ srt: String) -> String? {
    var paragraphs: [String] = [], cur = ""
    var prev: (b: Double, lines: [String])?
    func close() {
        let p = cur.components(separatedBy: "\n").map(\.trimmed).filter { !$0.isEmpty }.joined(separator: "\n")
        if !p.isEmpty { paragraphs.append(p) }
        cur = ""
    }
    for c in srtCues(srt) {
        let lines = c.text.map(spokenLine).filter { !$0.isEmpty }
        if lines.isEmpty { continue }
        let fresh = prev.map { p in c.a <= p.b + 0.1 ? lines.filter { !p.lines.contains($0) } : lines } ?? lines
        if let p = prev, c.a - p.b >= 3 { close() }
        for l in fresh {
            let n = cur.utf16.count
            if n >= 900 || (n >= 400 && cur.range(of: #"[.!?…׃]["'”״)]*$"#, options: .regularExpression) != nil) { close() }
            cur += (l.range(of: #"^[-–—]\s"#, options: .regularExpression) != nil ? "\n" : " ") + l.replacingOccurrences(of: #"\s*>{2,}\s*"#, with: "\n", options: .regularExpression)
        }
        prev = (max(prev?.b ?? 0, c.b), lines)
    }
    close()
    return paragraphs.isEmpty ? nil : paragraphs.joined(separator: "\n\n") + "\n"
}

/// Subtitles for a clip: only the lines between `from` and `to` (seconds in the whole video), counted from the clip's
/// start. nil = no line falls inside it.
func clipSubtitles(_ srt: String, from: Double, to: Double?) -> String? {
    func stamp(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
    let end = to ?? .infinity
    var out: [String] = []
    for c in srtCues(srt) where c.b > from && c.a < end {
        let text = c.text.filter { !$0.trimmed.isEmpty }
        if !text.isEmpty { out.append("\(out.count + 1)\n\(stamp(c.a - from)) --> \(stamp(min(c.b, end) - from))\n" + text.joined(separator: "\n") + "\n") }
    }
    return out.isEmpty ? nil : out.joined(separator: "\n")
}

/// A file on this Mac to work on, instead of a link.
struct LocalFile: Identifiable, Equatable {
    let path: String
    let hasVideo: Bool
    let duration: Double?
    let size: Int64
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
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
    var indexWidth: Int?
    var duration: Double?
    var outDir: String?
    var bridgeID: String?
    var isLive: Bool?
    var unread: Bool?           // only the link is known
    var recording: String?      // a live recording's file, to find it again if the app didn't end properly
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
    var text: Bool?                 // only the subtitles or a transcript
    var source: String?             // a file on this Mac that was worked on, instead of a download
    var pending: PendingSpec?       // nil = finished
}

struct PlaylistInfo {
    let title: String
    let entries: [VideoInfo]

    init?(json: [String: Any]) {
        guard (json["_type"] as? String) == "playlist" else { return nil }
        title = json["title"] as? String ?? L("פלייליסט", "Playlist")
        var seen = Set<String>()         // a video that is in the list twice is downloaded once
        entries = (json["entries"] as? [[String: Any]] ?? []).compactMap { VideoInfo(playlistEntry: $0) }.filter { seen.insert($0.url).inserted }
        if entries.isEmpty { return nil }
    }

    /// A channel's address lists its tabs (Videos, Live, Shorts), each a list of its own: the one to open instead.
    static func channelTab(_ json: [String: Any]) -> String? {
        let tabs = (json["entries"] as? [[String: Any]] ?? []).filter { ($0["_type"] as? String) == "playlist" }
            .compactMap { ($0["webpage_url"] as? String) ?? ($0["url"] as? String) }
        return tabs.first { $0.contains("/videos") } ?? tabs.first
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
    var indexWidth: Int = 2      // zero-padding width (e.g. 3 for playlists with 100+ items)
    var restored = false         // came back unfinished from the previous launch
    var startStep = 0            // the YouTube route that worked for the preview
    var outDir: String?          // a folder of its own instead of the app's (DaVinci panel downloads)
    var bridgeID: String?        // set when the DaVinci panel asked for this download
    var unread = false           // only the link is known: its details are read while it waits
    var oneOfSeveral = false     // pasted together with other links
    var source: String?          // a file on this Mac to work on, instead of a download

    @Published var state: State = .queued
    @Published var progress: Double?
    @Published var detail = L("ממתין בתור", "Waiting in queue")
    @Published var output: String?
    @Published var needsCookies = false
    @Published var needsFolder = false
    var outdated = false                    // yt-dlp couldn't read the site: a newer one may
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
    var workDir: String?         // only the text is wanted: a folder of its own until the text is ready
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
    var runStarted = Date()     // when the current run began
    var attemptStarted = Date() // …and its current attempt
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

    /// The video's details arrived after the download was asked for: the options that depend on them.
    func learn(_ full: VideoInfo) {
        objectWillChange.send()
        info = full
        startStep = full.clientStep
        fix.extractStep = full.clientStep
        opts.maxH264 = full.maxH264
        opts.videoMax = full.maxHeight
        opts.subLangs = opts.kind == .subs ? (full.subChoices ?? []).prefix(1).map(\.code) : full.subtitleTracks(auto: opts.autoSubs != false)
    }

    /// A download restored from the saved list: finished, or unfinished and ready to continue.
    init(history h: HistoryItem) {
        info = VideoInfo(history: h)
        date = h.date
        source = h.source
        if let p = h.pending {
            opts = p.opts
            range = p.hasRange ? (p.rangeStart, p.rangeEnd) : nil
            rangeName = p.rangeName
            folder = p.folder
            index = p.index
            indexWidth = p.indexWidth ?? 2
            outDir = p.outDir
            bridgeID = p.bridgeID
            unread = p.unread ?? false
            if h.source != nil { savedSubtitle = h.subtitle }
            restored = true
            state = .cancelled
            detail = L("לא הושלם בפעם הקודמת", "Not finished last time")
            if let r = p.recording, FileManager.default.fileExists(atPath: r) {      // saved after the app was gone
                restored = false
                state = .done
                progress = 1
                output = r
                detail = L("ההקלטה נשמרה", "Recording saved")
            }
        } else {
            opts = DownloadOptions(kind: h.text == true ? .subs : h.audio ? .audio : .video, maxHeight: 0, codec: .h264, audioFormat: .mp3,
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
                                  rangeName: rangeName, folder: folder, index: index, indexWidth: indexWidth,
                                  duration: info.duration, outDir: outDir, bridgeID: bridgeID, isLive: info.isLive ? true : nil, unread: unread ? true : nil,
                                  recording: info.isLive ? basePath : nil)
        }
        return HistoryItem(videoID: info.id, url: info.url, title: info.title, uploader: info.uploader,
                           thumbnail: info.thumbnail?.absoluteString, subtitle: subtitle, detail: detail,
                           output: output, date: date, audio: opts.kind == .audio,
                           text: opts.kind == .subs ? true : nil, source: source, pending: pending)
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
        if let name = rangeName {
            let clean = Job.fileLabel(name)
            if !clean.isEmpty { return clean }
        }
        return "\(Job.clockLabel(r.0))-\(r.1.map(Job.clockLabel) ?? "end")"
    }

    /// Short and safe for a file name. Counted in bytes: Hebrew letters take two, and the whole name is capped at 255.
    nonisolated static func fileLabel(_ name: String, maxBytes: Int = 50) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>[]").union(.controlCharacters).union(.newlines)
        var clean = name.components(separatedBy: bad).joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while clean.utf8.count > maxBytes { clean.removeLast() }
        return clean.trimmed
    }

    /// "1.20", or "1.20,4" when the time isn't a whole second (two clips a moment apart are two files).
    nonisolated static func clockLabel(_ t: Double) -> String {
        let whole = t.rounded(.down), ms = Int(((t - whole) * 1000).rounded())
        guard ms > 0, ms < 1000 else { return formatTime(t).replacingOccurrences(of: ":", with: ".") }
        var f = String(format: "%03d", ms)
        while f.hasSuffix("0") { f.removeLast() }
        return formatTime(whole).replacingOccurrences(of: ":", with: ".") + "," + f
    }

    /// A chapter's name for its file. When another chapter would get the same name (the same title, or a long one cut
    /// at the same letters) its start time is added, so each chapter keeps its own file.
    nonisolated static func chapterLabel(_ c: Chapter, among all: [Chapter]) -> String {
        let mine = fileLabel(c.title)
        guard all.filter({ fileLabel($0.title) == mine }).count > 1 else { return c.title }
        return fileLabel(c.title, maxBytes: 38) + " (\(clockLabel(c.start)))"
    }

    var subtitle: String {
        savedSubtitle ?? [opts.summary(isLive: info.isLive), rangeName, rangeText].compactMap { $0 }.joined(separator: " · ")
    }
}
