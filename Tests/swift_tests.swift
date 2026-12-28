// Automated unit tests for YTD core logic (compiled with CLT swiftc via ./test.sh).

import Foundation
import SQLite3

var passed = 0
var failed = 0

func expect(_ cond: Bool, _ msg: String, file: String = #file, line: Int = #line) {
    if cond {
        passed += 1
    } else {
        failed += 1
        FileHandle.standardError.write("✗ FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)] \(msg)\n".data(using: .utf8)!)
    }
}

func expectEq<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    expect(a == b, "\(msg.isEmpty ? "" : msg + ": ")got \(a), expected \(b)", file: file, line: line)
}

@MainActor
func runAllTests() async {
    // 1. Time parsing & formatting
    expectEq(parseTypedTime("12"), 12, "12 -> 0:12")
    expectEq(parseTypedTime("145"), 105, "145 -> 1:45")
    expectEq(parseTypedTime("90"), 90, "90 -> 1:30")
    expectEq(parseTypedTime("1230"), 750, "1230 -> 12:30")
    expectEq(parseTypedTime("13000"), 5400, "13000 -> 1:30:00")
    expectEq(parseTypedTime("1:30"), 90, "1:30")
    expectEq(parseTypedTime("1.5"), 1.5, "1.5")
    expectEq(parseTypedTime("1m30s"), 90, "1m30s")
    expectEq(parseTypedTime("abc"), nil, "invalid time")
    expectEq(parseTime("90"), 90, "URL ?t=90")
    expectEq(fieldTime(12), "00:12")
    expectEq(fieldTime(105), "01:45")
    expectEq(fieldTime(5400), "1:30:00")
    expectEq(fieldTime(1.5), "00:01.5")

    // 2. Link normalization
    expectEq(normalizeLink("https://youtu.be/abc?t=5"), "https://youtu.be/abc?t=5")
    expectEq(normalizeLink("look at this https://www.youtube.com/watch?v=abc, nice"), "https://www.youtube.com/watch?v=abc")
    expectEq(normalizeLink("youtube.com/watch?v=abc"), "https://youtube.com/watch?v=abc")
    expectEq(normalizeLink("https://www.youtube.com/@Blender"), "https://www.youtube.com/@Blender/videos")
    expectEq(normalizeLink("https://www.youtube.com/@Blender/"), "https://www.youtube.com/@Blender/videos")
    expectEq(normalizeLink("https://www.youtube.com/@Blender/streams"), "https://www.youtube.com/@Blender/streams")
    expectEq(normalizeLink("hello world"), nil)
    expectEq(normalizeLink(""), nil)

    // 3. Version comparison (SemVer & CalVer)
    expect(isNewerVersion("1.0.10", than: "1.0.9"), "1.0.10 > 1.0.9")
    expect(!isNewerVersion("1.0.9", than: "1.0.10"), "1.0.9 !> 1.0.10")
    expect(!isNewerVersion("1.2.1", than: "1.2.1"), "equal versions")
    expect(isNewerVersion("2026.12.12", than: "2026.02.04"), "CalVer newer")
    expect(isNewerVersion("2026.12.12", than: "2026.2.4"), "CalVer unpadded")
    expect(isNewerVersion("1.2.1.1", than: "1.2.1"), "4-part version")

    // 4. Shell split / join & Advanced parsers
    let p1 = parseYtdlpArgs("yt-dlp -f 'bv*+ba' --embed-chapters https://youtu.be/abc")
    expectEq(p1.args, ["-f", "bv*+ba", "--embed-chapters"])
    expectEq(p1.link, "https://youtu.be/abc")
    expectEq(p1.removed, [])

    let p2 = parseYtdlpArgs("--proxy http://1.2.3.4:8080 -r 5M https://youtu.be/x")
    expectEq(p2.args, ["--proxy", "http://1.2.3.4:8080", "-r", "5M"])
    expectEq(p2.link, "https://youtu.be/x")

    let p3 = parseYtdlpArgs("yt-dlp -q --no-download --print title --sponsorblock-remove sponsor “https://youtu.be/q”")
    expectEq(p3.removed, ["-q", "--no-download", "--print"])
    expectEq(p3.args, ["--sponsorblock-remove", "sponsor"])
    expectEq(p3.link, "https://youtu.be/q")

    let ff1 = parseFFmpegArgs("ffmpeg -y -i in.mp4 -vf hflip -c:a copy out.mov")
    expectEq(ff1.args, ["-vf", "hflip", "-c:a", "copy"])
    expectEq(ff1.ext, "mov")

    // 5. Error classification
    expectEq(classify("ERROR: [youtube] x: Sign in to confirm you're not a bot.", lastPP: nil), .botCheck)
    expectEq(classify("ERROR: [youtube] x: Sign in to confirm your age.", lastPP: nil), .auth)
    expectEq(classify("ERROR: [youtube] x: Private video.", lastPP: nil), .auth)
    expectEq(classify("ERROR: [youtube] x: Video unavailable.", lastPP: nil), .unavailable)
    expectEq(classify("ERROR: unable to download video data: HTTP Error 403: Forbidden", lastPP: nil), .extraction)
    expectEq(classify("ERROR: HTTP Error 429: Too Many Requests", lastPP: nil), .rateLimited)
    expectEq(classify("ERROR: nodename nor servname provided", lastPP: nil), .offline)
    expectEq(classify("ERROR: The read operation timed out", lastPP: nil), .network)
    expectEq(classify("ERROR: [Errno 28] No space left on device", lastPP: nil), .diskFull)
    expectEq(classify("ERROR: [Errno 63] File name too long", lastPP: nil), .nameTooLong)
    expectEq(classify("ERROR: [Errno 13] Permission denied", lastPP: nil), .folder)
    expectEq(classify("ERROR: could not find chrome cookies database", lastPP: nil), .cookies)
    expectEq(classify("ERROR: Postprocessing: Conversion failed!", lastPP: "EmbedThumbnail"), .embed)
    expectEq(classify("ERROR: Postprocessing: Conversion failed!", lastPP: "VideoConvertor"), .convert)
    expectEq(classify("ERROR: Nothing was written into output file", lastPP: nil), .postprocess)
    expectEq(classify("ERROR: Invalid argument", lastPP: nil), .postprocess)
    expectEq(classify("ERROR: ffmpeg exited with code 1", lastPP: nil), .network)

    // 6. Cookie host filtering (strictly excludes Gmail/Drive/etc.)
    expect(isYouTubeHost("youtube.com"), "youtube.com allowed")
    expect(isYouTubeHost(".youtube.com"), ".youtube.com allowed")
    expect(isYouTubeHost("www.youtube.com"), "www.youtube.com allowed")
    expect(isYouTubeHost("music.youtube.com"), "music.youtube.com allowed")
    expect(isYouTubeHost("google.com"), "google.com allowed")
    expect(isYouTubeHost(".google.com"), ".google.com allowed")
    expect(isYouTubeHost("accounts.google.com"), "accounts.google.com allowed")
    expect(isYouTubeHost(".ACCOUNTS.GOOGLE.COM"), "case-insensitive accounts.google.com allowed")
    expect(!isYouTubeHost("mail.google.com"), "Gmail MUST be excluded")
    expect(!isYouTubeHost("drive.google.com"), "Drive MUST be excluded")
    expect(!isYouTubeHost("photos.google.com"), "Photos MUST be excluded")
    expect(!isYouTubeHost("pay.google.com"), "Pay MUST be excluded")
    expect(!isYouTubeHost("evilgoogle.com"), "spoofed google domain excluded")
    expect(!isYouTubeHost("notyoutube.com"), "spoofed youtube domain excluded")

    // 7. Chromium WAL-mode SQLite cookie reading (live Chrome simulation)
    do {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("ytd-wal-test-\(UUID().uuidString)", isDirectory: true)
        let profDir = tmpRoot.appendingPathComponent("Default", isDirectory: true)
        try fm.createDirectory(at: profDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }
        let dbPath = profDir.appendingPathComponent("Cookies").path
        var db: OpaquePointer?
        expect(sqlite3_open(dbPath, &db) == SQLITE_OK, "create test sqlite db")
        let setupSQL = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES ('version', '23');
            CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT, expires_utc INTEGER, is_secure INTEGER, is_httponly INTEGER);
            INSERT INTO cookies VALUES ('.youtube.com', 'SID', 'yt-token-1', X'', '/', 13400000000000000, 1, 1);
            INSERT INTO cookies VALUES ('mail.google.com', 'GMAIL_AT', 'secret-mail', X'', '/', 13400000000000000, 1, 1);
            INSERT INTO cookies VALUES ('accounts.google.com', 'LSID', 'acc-token', X'', '/', 13400000000000000, 1, 1);
            """
        expect(sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK, "populate WAL db")
        // Keep DB open (simulating live running Chrome with active -wal/-shm files!)
        setenv("YTD_CHROMEROOT", tmpRoot.path, 1)
        setenv("YTD_CHROMEPASS", "testpass", 1)
        let cs = try youTubeCookies(browser: "chrome", profile: "Default")
        sqlite3_close(db)
        unsetenv("YTD_CHROMEROOT")
        unsetenv("YTD_CHROMEPASS")
        expectEq(cs.count, 2, "reads youtube + accounts.google from WAL DB, skips mail.google.com")
        expect(cs.contains(where: { $0.name == "SID" && $0.value == "yt-token-1" }), "SID read from WAL")
        expect(!cs.contains(where: { $0.host.contains("mail.google") }), "mail.google.com excluded")
    } catch {
        expect(false, "WAL cookie test threw: \(error)")
    }

    // 8. DownloadOptions: no double re-encode for 4K H.264 exactCut, M4A quality, live MKV, overriddenExtension
    var clip4k = DownloadOptions(kind: .video, maxHeight: 2160, codec: .h264, audioFormat: .mp3,
                                 subs: false, thumb: false, infoFile: false, maxH264: 1080, videoMax: 2160)
    clip4k.exactCut = true
    let clipArgs = clip4k.args()
    expect(!clipArgs.contains("--recode-video"), "exactCut 4K H.264 must NOT add redundant --recode-video")
    expect(clipArgs.contains("mp4"), "exactCut 4K H.264 merges to mp4")

    var full4k = clip4k
    full4k.exactCut = false
    expect(full4k.args().contains("--recode-video"), "non-clip 4K H.264 still uses --recode-video")

    let m4a = DownloadOptions(kind: .audio, maxHeight: 0, codec: .h264, audioFormat: .m4a,
                              subs: false, thumb: false, infoFile: false, maxH264: 1080, videoMax: nil)
    expect(m4a.args().contains("--audio-quality"), "M4A fallback specifies --audio-quality 0")

    let liveArgs = full4k.args(isLive: true)
    expect(liveArgs.contains("--hls-use-mpegts"), "live streams enable --hls-use-mpegts")
    expect(liveArgs.contains("mkv"), "live streams use crash-safe mkv container")

    var customExt = full4k
    customExt.extra = ["--merge-output-format", "mkv"]
    expectEq(customExt.overriddenExtension, "mkv")
    customExt.extra = ["--remux-video=mov"]
    expectEq(customExt.overriddenExtension, "mov")

    // 9. PendingSpec Codable backward compatibility & round-trip
    let spec = PendingSpec(opts: m4a, hasRange: false, rangeStart: 0, rangeEnd: nil, rangeName: nil,
                           folder: "PL", index: 5, indexWidth: 3, duration: 120, outDir: "/tmp/proj", bridgeID: "abc-123")
    if let data = try? JSONEncoder().encode(spec),
       let back = try? JSONDecoder().decode(PendingSpec.self, from: data) {
        expectEq(back.outDir, "/tmp/proj")
        expectEq(back.bridgeID, "abc-123")
        expectEq(back.indexWidth, 3)
    } else {
        expect(false, "PendingSpec round-trip encode/decode failed")
    }
    // Legacy PendingSpec JSON without outDir/bridgeID/indexWidth must still decode
    let legacyJSON = #"{"opts":{"kind":"audio","maxHeight":0,"codec":"h264","audioFormat":"m4a","subs":false,"thumb":false,"infoFile":false,"maxH264":1080,"exactCut":false,"embed":true},"hasRange":false,"rangeStart":0}"#
    let legacy = try? JSONDecoder().decode(PendingSpec.self, from: Data(legacyJSON.utf8))
    expect(legacy != nil && legacy?.outDir == nil && legacy?.bridgeID == nil, "legacy PendingSpec decodes cleanly")

    // 10. runProcess streaming + captureOut: false + killTree child cleanup
    let streamed = LockedBox<[String]>([])
    let r = await runProcess("/bin/sh", ["-c", "for i in 1 2 3 4 5; do echo OUT$i; echo ERR$i >&2; done"],
                             captureOut: false,
                             onLine: { line, isErr in streamed.withLock { $0.append((isErr ? "E:" : "O:") + line) } })
    expectEq(r.status, 0, "runProcess exit 0")
    expectEq(r.out, "", "captureOut: false skips buffering stdout")
    expect(r.err.contains("ERR5"), "stderr captured")
    expectEq(streamed.get().count, 10, "all 10 stdout+stderr lines delivered without drops")

    // killTree must kill child sleep process AND parent
    let childPidBox = LockedBox<Int32>(0)
    let killer = await runProcess("/bin/sh", ["-c", "sleep 30 & echo $!; sleep 30"], started: { p in
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) { killTree(p) }
    }, onLine: { line, isErr in
        if !isErr, let pid = Int32(line.trimmed) { childPidBox.set(pid) }
    })
    expect(killer.status != 0, "killed parent exited non-zero")
    let cpid = childPidBox.get()
    expect(cpid > 0, "captured child pid")
    if cpid > 0 {
        try? await Task.sleep(nanoseconds: 150_000_000)
        expect(kill(cpid, 0) != 0 && errno == ESRCH, "child process \(cpid) was terminated by killTree")
    }

    // Non-existent executable must return status -1 cleanly (no libdispatch crash on suspended sources)
    let missingRes = await runProcess("/nonexistent/binary/ytd-test", [])
    expectEq(missingRes.status, -1, "missing executable returns -1 cleanly")

    // 11. mtime exec command in ytdlpCatalog handles NA safely
    if let mtimeOpt = ytdlpCatalog.first(where: { $0.id == "mtime" }) {
        let cmd = mtimeOpt.build("1").last ?? ""
        let naCmd = cmd.replacingOccurrences(of: "%(upload_date)q", with: "'NA'")
            .replacingOccurrences(of: "%(filepath)q", with: "'/nonexistent'")
        let res = await runProcess("/bin/sh", ["-c", naCmd])
        expectEq(res.status, 0, "mtime exec command exits 0 cleanly when upload_date is NA")
    } else {
        expect(false, "mtime option missing from ytdlpCatalog")
    }

    // 12. Regressions from the 2026-12-23 audit
    // channel links as people share them
    expectEq(normalizeLink("https://youtube.com/@TED?si=abc123"), "https://www.youtube.com/@TED/videos")
    expectEq(normalizeLink("https://www.youtube.com/@TED/featured"), "https://www.youtube.com/@TED/videos")
    expectEq(normalizeLink("https://www.youtube.com/channel/UC123/?sub_confirmation=1"), "https://www.youtube.com/channel/UC123/videos")
    expectEq(normalizeLink("https://www.youtube.com/@TED/shorts?si=x"), "https://www.youtube.com/@TED/shorts?si=x")
    expectEq(normalizeLink("https://www.youtube.com/TED"), "https://www.youtube.com/TED/videos")
    for same in ["https://www.youtube.com/watch?v=abc&list=PL1", "https://www.youtube.com/playlist?list=PL1", "https://www.youtube.com/shorts/xyz",
                 "https://www.youtube.com/live/xyz?si=1", "https://www.youtube.com/@TED/playlists", "https://www.youtube.com/", "https://youtu.be/abc?si=1",
                 "https://music.youtube.com/watch?v=abc", "https://example.com/TED"] { expectEq(normalizeLink(same), same) }
    let tabs: [String: Any] = ["_type": "playlist", "title": "TED", "entries": [
        ["_type": "playlist", "title": "TED - Videos", "webpage_url": "https://www.youtube.com/@TED/videos"],
        ["_type": "playlist", "title": "TED - Shorts", "webpage_url": "https://www.youtube.com/@TED/shorts"]]]
    expect(PlaylistInfo(json: tabs) == nil, "a channel's tabs are not videos")
    expectEq(PlaylistInfo.channelTab(tabs), "https://www.youtube.com/@TED/videos")

    // times that aren't times
    expectEq(parseTypedTime("99999999999999999999"), nil, "a 20-digit number is not a time")
    expectEq(parseTime("99999999999999999999"), nil)
    expectEq(parseTypedTime("1000000"), 360_000, "100 hours is still a time")

    // the reason for a failure is in the errors, not the warnings
    let drm = "WARNING: [youtube] x: Some tv client https formats have been skipped as they are DRM protected.\n"
    expectEq(classify(drm + "ERROR: unable to download video data: HTTP Error 403: Forbidden", lastPP: nil), .extraction)
    expectEq(classify(drm + "ERROR: The read operation timed out", lastPP: nil), .network)
    expect(!friendlyError(drm + "ERROR: unable to download video data: HTTP Error 403: Forbidden").contains("DRM"), "no DRM message for a 403")
    expectEq(classify("ERROR: [youtube] x: This video is DRM protected", lastPP: nil), .unavailable)
    expectEq(classify("WARNING: [youtube] Sign in to confirm you're not a bot\nERROR: [youtube] x: Requested format is not available", lastPP: nil), .botCheck)
    expectEq(classify("ERROR: [generic] Unable to download webpage: HTTP Error 404: Not Found", lastPP: nil), .unavailable)
    expectEq(classify("ERROR: [generic] Unable to download webpage: HTTP Error 403: Forbidden", lastPP: nil), .extraction)
    expectEq(classify("ERROR: [generic] Unable to download webpage: The read operation timed out", lastPP: nil), .network)

    // Hebrew subtitles: YouTube's code is "iw"
    expectEq(pickSubtitleTracks(manual: ["en", "iw"], automatic: ["en", "en-orig", "iw"]), ["iw", "en"])
    expectEq(pickSubtitleTracks(manual: ["en-GB"], automatic: ["en", "iw"]), ["iw", "en-GB"], "the creator's own before the automatic one")
    expectEq(pickSubtitleTracks(manual: ["fr"], automatic: []), [])
    expectEq(withHebrewAlias(["--embed-subs", "--sub-langs", "he,en", "-r", "5M"]), ["--embed-subs", "--sub-langs", "he,iw,en", "-r", "5M"])
    expectEq(withHebrewAlias(["--sub-langs=he"]), ["--sub-langs=he,iw"])
    var subs = m4a
    subs.subs = true
    subs.subLangs = ["iw", "en-GB"]
    expect(subs.args().contains("iw,en-GB,-live_chat"), "asks for the tracks the video has")
    subs.subLangs = nil
    expect(subs.args().contains { $0.contains("iw") }, "asks for Hebrew's old code when the tracks aren't known")

    // subtitles of a clip: its own lines, from its start
    let srt = "1\n00:00:02,000 --> 00:00:04,000\nbefore\n\n2\n00:01:00,500 --> 00:01:02,000\nשלום\n\n3\n00:01:04,000 --> 00:01:08,000\nlast\n"
    expectEq(clipSubtitles(srt, from: 60, to: 65), "1\n00:00:00,500 --> 00:00:02,000\nשלום\n\n2\n00:00:04,000 --> 00:00:05,000\nlast\n")
    expectEq(clipSubtitles(srt, from: 100, to: 110), nil, "nobody speaks in the clip")

    // file names of clips
    expectEq(Job.clockLabel(65), "1.05")
    expectEq(Job.clockLabel(5.4), "0.05,4")
    expect(Job.clockLabel(4.6) != Job.clockLabel(5.4), "clips a moment apart are two files")
    let long1 = Chapter(title: "שיעור בהלכות שבת חלק ראשון - פתיחה", start: 0, end: 60)
    let long2 = Chapter(title: "שיעור בהלכות שבת חלק ראשון - סיכום", start: 60, end: 120)
    let l1 = Job.fileLabel(Job.chapterLabel(long1, among: [long1, long2])), l2 = Job.fileLabel(Job.chapterLabel(long2, among: [long1, long2]))
    expect(l1 != l2 && l1.utf8.count <= 50 && l2.hasSuffix("(1.00)"), "chapters with the same (cut) name get different files: \(l1) | \(l2)")
    expectEq(Job.chapterLabel(long1, among: [long1]), long1.title, "a name of its own stays as it is")

    // Advanced parameters that choose the streams
    func overrides(_ t: String) -> Bool { var o = m4a; o.extra = parseYtdlpArgs(t).args; return o.overridesFormat }
    expect(overrides("-t mp3") && overrides("-tmp3") && overrides("--preset-alias=aac") && overrides("-f137+140") && overrides("--format=22"), "stream choices recognised")
    expect(!overrides("-t sleep") && !overrides("-r 5M") && !overrides("--sub-langs en"), "others aren't")

    func ext(_ t: String, _ k: MediaKind = .video) -> String? { var o = m4a; o.kind = k; o.extra = parseYtdlpArgs(t).args; return o.overriddenExtension }
    expectEq(ext("-t mp3"), "mp3"); expectEq(ext("-tmkv"), "mkv"); expectEq(ext("--preset-alias=aac"), "m4a"); expectEq(ext("-t sleep"), nil)
    expectEq(ext("-x --audio-format opus"), "opus"); expectEq(ext("--audio-format vorbis", .audio), "ogg")
    expectEq(ext("--audio-format opus"), nil, "no audio extraction, no change"); expectEq(ext("--remux-video mov/mkv"), "mov"); expectEq(ext("-r 5M"), nil)
    expectEq(fieldTime(59.9999), "01:00"); expectEq(fieldTime(3599.9996), "1:00:00"); expectEq(fieldTime(59.25), "00:59.25")

    // a conversion never joins into the type it converts to: yt-dlp would leave the file as it is, in its old codec
    func converting(_ t: String, live: Bool = false) -> (joined: String?, converted: String?, rest: [String]) {
        var o = full4k; o.extra = t.isEmpty ? nil : parseYtdlpArgs(t).args
        let a = o.args(isLive: live)
        func v(_ f: String) -> String? { a.firstIndex(of: f).map { a[$0 + 1] } }
        return (v("--merge-output-format"), v("--recode-video"), o.extraWithoutContainer)
    }
    for (t, joined, converted) in [("", "mkv", "mp4"), ("--merge-output-format mkv", "mp4", "mkv"), ("--recode-video=mkv", "mp4", "mkv"), ("--remux-video mov", "mkv", "mov"),
                                   ("-t mkv", "mp4", "mkv"), ("--merge-output-format webm", "mkv", "mp4")] {
        let c = converting(t), live = converting(t, live: true)
        expect(c.joined == joined && c.converted == converted && c.rest.isEmpty, "\(t): \(c)")
        expect(live.joined == "mkv" && live.converted == nil, "a recording is never converted (\(t)): \(live)")
    }
    expectEq(converting("-r 5M --merge-output-format mkv --embed-chapters").rest, ["-r", "5M", "--embed-chapters"])
    var picked = full4k; picked.extra = ["-f", "313+251"]
    expect(full4k.needsConversion && !picked.needsConversion, "streams picked by hand are not converted")

    // MPEG-TS holds H.264 only
    let mixed = VideoInfo(json: ["live_status": "is_live", "formats": [["vcodec": "avc1.64", "height": 1080, "width": 1920], ["vcodec": "vp09.00", "height": 2160, "width": 3840]]], url: "https://youtu.be/x")
    var liveOpts = DownloadOptions(kind: .video, maxHeight: 1080, codec: .h264, audioFormat: .mp3, subs: false, thumb: false, infoFile: false, maxH264: 1080, videoMax: 2160)
    expect(mixed.recordsInMpegts(liveOpts), "H.264 at 1080p")
    liveOpts.maxHeight = 2160; expect(!mixed.recordsInMpegts(liveOpts), "4K comes in VP9")
    liveOpts.maxHeight = 1080; liveOpts.codec = .vp9; expect(!mixed.recordsInMpegts(liveOpts), "VP9 asked for")
    liveOpts.codec = .h264; liveOpts.extra = ["-f", "625"]; expect(!mixed.recordsInMpegts(liveOpts), "picked by hand")
    expect(VideoInfo(json: ["live_status": "is_live"], url: "https://x.y/z").recordsInMpegts(liveOpts), "unknown codecs: as before")

    // codecs that aren't stated stay in the format table; storyboards don't
    expect(FormatRow(["format_id": "a", "vcodec": "none"]).map { $0.kind == .audio && $0.acodec == "?" } == true, "audio with an unknown codec")
    expect(FormatRow(["format_id": "v", "height": 1080, "width": 1920]).map { $0.kind == .both && $0.res == "1920×1080" } == true, "nothing stated")
    expect(FormatRow(["format_id": "x", "resolution": "audio only"])?.kind == .audio, "audio only")
    expect(FormatRow(["format_id": "v2", "vcodec": "avc1.64", "acodec": "none"])?.kind == .video, "video")
    expect(FormatRow(["format_id": "sb0", "vcodec": "none", "acodec": "none"]) == nil, "storyboard")

    expectEq(classify("ERROR: [youtube] x: This live stream recording is not available.", lastPP: nil), .unavailable)

    // a recording that was saved after YTD crashed is in the list as finished
    do {
        let job = Job(info: VideoInfo(json: ["title": "t", "id": "x", "live_status": "is_live"], url: "https://youtu.be/x"), opts: m4a, range: nil)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ytd-rec-\(UUID().uuidString).mp4")
        job.basePath = file.path
        expect(Job(history: job.historyItem).state == .cancelled, "no file: not finished")
        try Data("x".utf8).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let back = Job(history: job.historyItem)
        expect(back.state == .done && back.output == file.path, "file saved: finished")
    } catch { expect(false, "\(error)") }

    // a live recording is still one after a relaunch
    let liveInfo = VideoInfo(json: ["title": "t", "id": "x", "live_status": "is_live"], url: "https://youtu.be/x")
    if let data = try? JSONEncoder().encode(Job(info: liveInfo, opts: m4a, range: nil).historyItem),
       let item = try? JSONDecoder().decode(HistoryItem.self, from: data) {
        expect(Job(history: item).info.isLive, "restored as live")
    } else { expect(false, "live history round trip") }

    // Chrome's cookies: the "Network" folder, or the older place
    do {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ytd-net-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("Default/Network"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        expect(chromiumCookieDB(root.path, "Default") == nil, "no cookies yet")
        let old = root.appendingPathComponent("Default/Cookies").path, new = root.appendingPathComponent("Default/Network/Cookies").path
        fm.createFile(atPath: old, contents: Data())
        expectEq(chromiumCookieDB(root.path, "Default"), old)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-86400)], ofItemAtPath: old)
        fm.createFile(atPath: new, contents: Data())
        expectEq(chromiumCookieDB(root.path, "Default"), new, "the one written last is in use")
        try #"{"profile":{"info_cache":{"Default":{"name":"Test"}}}}"#.write(toFile: root.path + "/Local State", atomically: true, encoding: .utf8)
        try fm.removeItem(atPath: old)
        setenv("YTD_CHROMEROOT", root.path, 1)
        expectEq(browserProfiles("chrome").map(\.id), ["Default"])
        unsetenv("YTD_CHROMEROOT")
    } catch { expect(false, "Network/Cookies test threw: \(error)") }

    // one very long line (a big playlist's details) and lines split anywhere
    let started = Date()
    let big = await runProcess("/bin/sh", ["-c", "head -c 20000000 /dev/zero | tr '\\0' a"])
    expect(big.out.count == 20_000_001 && Date().timeIntervalSince(started) < 4, "a 20 MB line is read quickly (\(Date().timeIntervalSince(started))s)")
    var got: [String] = []
    let reader = LineReader { got.append($0) }
    for piece in ["ab", "c\nde", "", "f\r\ng", "h\n\ni"] { reader.feed(Data(piece.utf8)) }
    reader.flush()
    expectEq(got, ["abc", "def", "gh", "i"])

    // which copy of YTD is the newer one
    expect(isNewerStamp("1.2.2 100", than: "1.2.0 900") && isNewerStamp("1.2.1 200", than: "1.2.1 100"), "later version, then later build")
    expect(!isNewerStamp("1.2.0 900", than: "1.2.2 100") && !isNewerStamp("1.2.1 100", than: "1.2.1 100"), "older or the same isn't newer")

    print("Swift tests: \(passed) passed, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
}

@main
struct TestRunner {
    @MainActor static func main() async {
        runSharedCases(CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "shared/cases.json")
        await runAllTests()
    }
}
