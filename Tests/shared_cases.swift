// Runs shared/cases.json: the logic both apps must agree on (YTD-Windows runs the same file, see test/shared.test.mjs there).
// A case is { "fn", "in", "out" }. Where the systems really differ, "mac" and "win" replace "out" and "why" says why.
// Adding a function: one line in `sharedAnswer` here and one in the other app's file.

import Foundation

/// The app's answer, as JSON values.
@MainActor
func sharedAnswer(_ fn: String, _ x: Any) -> Any? {
    let null = NSNull()
    func or(_ v: Any?) -> Any { v ?? null }
    let s = x as? String ?? "", n = (x as? NSNumber)?.doubleValue ?? 0, l = x as? [Any] ?? [], d = x as? [String: Any] ?? [:]
    func str(_ k: String) -> String { d[k] as? String ?? "" }
    func num(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
    func flag(_ k: String) -> Bool { d[k] as? Bool ?? false }
    func strings(_ k: String) -> [String] { d[k] as? [String] ?? [] }
    /// { kind, maxHeight, codec, audioFormat, subs, thumb, infoFile, maxH264, videoMax, exactCut, embed, autoSubs, subTracks, extra }
    func options(_ d: [String: Any]) -> DownloadOptions {
        var o = DownloadOptions(kind: MediaKind(rawValue: d["kind"] as? String ?? "video")!, maxHeight: d["maxHeight"] as? Int ?? 0,
                                codec: VideoCodec(rawValue: d["codec"] as? String ?? "h264")!, audioFormat: AudioFormat(rawValue: d["audioFormat"] as? String ?? "mp3")!,
                                subs: d["subs"] as? Bool ?? false, thumb: d["thumb"] as? Bool ?? false, infoFile: d["infoFile"] as? Bool ?? false,
                                maxH264: d["maxH264"] as? Int ?? 100_000, videoMax: d["videoMax"] as? Int)
        o.exactCut = d["exactCut"] as? Bool ?? false
        o.embed = d["embed"] as? Bool ?? true
        o.autoSubs = d["autoSubs"] as? Bool
        o.subLangs = d["subTracks"] as? [String]
        o.textFormat = (d["textFormat"] as? String).flatMap(TextFormat.init(rawValue:))
        o.audioLang = d["audioLang"] as? String
        if let t = d["extra"] as? String { o.extra = parseYtdlpArgs(t).args }
        return o
    }
    func withExtra(_ t: String) -> DownloadOptions { options(["extra": t]) }
    func video(_ d: Any?) -> VideoInfo { VideoInfo(json: d as? [String: Any] ?? [:], url: "https://example.com/v") }
    /// The encoder is each computer's own; everything around it is shared.
    func encoderAside(_ a: [String]) -> [String] { a.map { $0.replacingOccurrences(of: "-c:v h264_videotoolbox -q:v 60", with: "{encoder}") } }

    Lang.hebrew = (d["lang"] as? String) != "en"
    switch fn {
    case "parseTypedTime": return or(parseTypedTime(s))
    case "parseTime": return or(parseTime(s))
    case "fieldTime": return fieldTime(n)
    case "formatTime": return formatTime(n)
    case "isNewer": return isNewerVersion(l[0] as! String, than: l[1] as! String)
    case "normalizeLink": return or(normalizeLink(s))
    case "isYouTubeHost": return isYouTubeHost(s)
    case "linksIn": return linksIn(s)
    case "matchesSearch": return matchesSearch(l[0] as! String, l[1] as! String)
    case "languageName": return languageName(str("code"))
    case "transcript": return or(transcript(s))
    case "audioLanguages": return audioLanguages(l as? [[String: Any]] ?? [])
    case "subtitleChoices": return subtitleChoices(manual: strings("manual"), automatic: strings("automatic"), language: d["language"] as? String).map { ["code": $0.code, "auto": $0.auto] as [String: Any] }
    case "networkArgs": return networkArgs(parseYtdlpArgs(s).args)
    case "forOneVideo": let r = forOneVideo(parseYtdlpArgs(s).args); return ["lasting": r.lasting, "once": r.once]
    case "withoutFixedName": return withoutFixedName(parseYtdlpArgs(s).args)
    case "withNameSuffix": return withNameSuffix(parseYtdlpArgs(l[0] as! String).args, l[1] as! String)
    case "firstSection": return or(firstSection(parseYtdlpArgs(s).args))
    case "sizePlan": return or(sizePlan((l[0] as! NSNumber).doubleValue, (l[1] as! NSNumber).doubleValue).map { ["video": $0.video, "audio": $0.audio, "height": $0.height] })
    case "sizeLimit": return sizeLimit(s)
    case "smallArgs": return smallArgs(sizePlan((l[0] as! NSNumber).doubleValue, (l[1] as! NSNumber).doubleValue)!)
    case "redact": return redact(str("text"), home: d["home"] as? String)
    case "fitReport": return fitReport(str("text"), max: Int(num("max") ?? 0))
    case "fileSize": return fileSize(Int64(num("bytes") ?? 0))
    case "qualityLabel": return qualityLabel(Int(n))
    case "heightLabel": return heightLabel(Int(n))
    case "classify": return "\(classify(l[0] as! String, lastPP: l.count > 1 ? l[1] as? String : nil))"
    case "friendlyError": return friendlyError(str("err"))
    case "shellSplit": return shellSplit(s)
    case "parseYtdlpArgs": let r = parseYtdlpArgs(s); return ["args": r.args, "removed": r.removed, "link": or(r.link)]
    case "splitCommand": let r = splitCommand(s); return ["params": r.params, "link": or(r.link)]
    case "parseFFmpegArgs": let r = parseFFmpegArgs(s); return ["args": r.args, "ext": or(r.ext)]
    case "overridesFormat": return withExtra(s).overridesFormat
    case "overriddenExtension": return or(withExtra(s).overriddenExtension)
    case "changesLength": return withExtra(s).changesLength
    case "optionArgs": return encoderAside(options(d).args(softwareEncode: flag("softwareEncode"), isLive: flag("live")))
    case "optionsSummary": return options(d).summary()
    case "pickSubtitleTracks": return pickSubtitleTracks(manual: strings("manual"), automatic: strings("automatic"))
    case "clipSubtitles": return or(clipSubtitles(str("srt"), from: num("from") ?? 0, to: num("to")))
    case "videoInfo":
        let v = video(x)
        return ["title": v.title, "uploader": v.uploader, "duration": or(v.duration), "maxHeight": or(v.maxHeight), "heights": v.heights, "maxH264": v.maxH264,
                "codecs": Dictionary(uniqueKeysWithValues: v.codecMax.map { ($0.key.rawValue, $0.value) }), "fps": or(v.fps), "chapters": v.chapters.map(\.title),
                "live": v.isLive, "hasAudio": or(v.hasAudio), "formats": v.formatRows.map(\.id), "degraded": v.looksDegraded] as [String: Any]
    case "expectedRes": return or(video(d["video"]).expectedRes(cap: Int(num("cap") ?? 0), h264Native: flag("h264Native"), converting: flag("converting")))
    case "recordsInMpegts": return video(d["video"]).recordsInMpegts(options(d["options"] as? [String: Any] ?? [:]))
    case "playlist": return or(PlaylistInfo(json: d).map { p -> [String: Any] in ["title": p.title, "folder": p.folderName, "entries": p.entries.map(\.title)] })
    case "channelTab": return or(PlaylistInfo.channelTab(d))
    case "clipName":
        let j = Job(info: video(nil), opts: options([:]), range: (num("from") ?? 0, num("to")))
        j.rangeName = d["chapter"] as? String
        return or(j.rangeFileLabel)
    case "catalog": return or(ytdlpCatalog.first { $0.id == str("id") }.map { withHebrewAlias($0.build(str("value"))) })
    case "recipe":
        guard let r = ffRecipes.first(where: { $0.id == str("id") }) else { return null }
        return or(r.make(MediaKind(rawValue: str("kind"))!, AudioFormat(rawValue: str("audioFormat")) ?? .mp3).map { m -> [String: Any] in ["args": m.args, "ext": m.ext, "tag": r.tag] })
    case "newNotes":
        let all = WhatsNew.decode(try! JSONSerialization.data(withJSONObject: ["versions": strings("versions").map { ["version": $0, "items": []] as [String: Any] }]))
        return WhatsNew.between(all, after: d["after"] as? String, upTo: str("upTo")).map(\.version)
    default: return nil
    }
}

@MainActor
func runSharedCases(_ file: String) {
    guard let data = FileManager.default.contents(atPath: file),
          let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], !list.isEmpty else { return expect(false, "can't read \(file)") }
    func text(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) } ?? "\(v)"
    }
    // for making new cases: print this app's answers instead of comparing (see sync.mjs)
    if let out = ProcessInfo.processInfo.environment["YTD_CASES_OUT"] {
        let answers = list.map { sharedAnswer($0["fn"] as? String ?? "", $0["in"] ?? NSNull()) ?? "?" }
        try? JSONSerialization.data(withJSONObject: answers).write(to: URL(fileURLWithPath: out))
        exit(0)
    }
    for c in list {
        let fn = c["fn"] as? String ?? "", x = c["in"] ?? NSNull()
        guard let want = c["mac"] ?? c["out"] else { expect(false, "shared case without an answer: \(fn) \(text(x))"); continue }
        guard let got = sharedAnswer(fn, x) else { expect(false, "shared case for an unknown function: \(fn)"); continue }
        expect((got as AnyObject).isEqual(want), "shared case \(fn) \(text(x).prefix(200)): got \(text(got)), expected \(text(want))")
    }
    Lang.hebrew = true
}
