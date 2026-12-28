// Error classification, user-facing messages, ffprobe validation, and recovery state.

import Foundation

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

/// "240 KB" / "240 ק״ב" in the app's language, not the system's (decimal units, like Finder).
func fileSize(_ bytes: Int64) -> String {
    let units = Lang.hebrew ? ["בייט", "ק״ב", "מ״ב", "ג״ב", "ט״ב"] : ["bytes", "KB", "MB", "GB", "TB"]
    var v = Double(max(0, bytes)), i = 0
    while v >= 999.5, i < units.count - 1 { v /= 1000; i += 1 }
    let digits = pow(10.0, Double(i < 2 ? 0 : i == 2 ? 1 : 2))
    let n = (v * digits).rounded() / digits
    return "\(n == n.rounded() ? String(Int(n)) : String(n)) \(units[i])"
}

/// yt-dlp's warnings are advice, not the reason it failed: "some formats have been skipped as they are DRM protected"
/// comes with many ordinary YouTube downloads. Only its errors (and ffmpeg's lines) say what went wrong.
func withoutWarnings(_ err: String) -> String {
    let lines = err.split(separator: "\n").filter { !$0.hasPrefix("WARNING:") }
    return lines.isEmpty ? err : lines.joined(separator: "\n")
}

func classify(_ rawErr: String, lastPP: String?) -> Failure {
    let f = classifyLines(withoutWarnings(rawErr), lastPP: lastPP)
    guard f == .extraction else { return f }
    // the errors say nothing specific: a warning may still name something worth waiting for or signing in for
    for w in rawErr.split(separator: "\n") where w.hasPrefix("WARNING:") {
        let g = classifyLines(String(w), lastPP: nil)
        if [.botCheck, .rateLimited, .offline].contains(g) { return g }
    }
    return f
}

private func classifyLines(_ text: String, lastPP: String?) -> Failure {
    let e = text.lowercased()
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
           "live stream recording is not available", "live event has ended", "not currently live", "this video is not available", "no longer available", "does not exist") { return .unavailable }
    if has("permission denied", "operation not permitted", "read-only file system", "errno 13", "errno 30",
           "unable to create directory", "unable to open for writing") { return .folder }
    if has("getaddrinfo", "nodename nor servname", "name or service not known", "network is unreachable",
           "temporary failure in name resolution", "no route to host", "failed to resolve", "appears to be offline") {
        return .offline
    }
    // the site answered, with "no such page" or "not allowed": that isn't a dropped connection
    if has("unable to download webpage") {
        if has("http error 404", "http error 410") { return .unavailable }
        if has("http error 403") { return .extraction }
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
    let err = withoutWarnings(err)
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
        ("live stream recording is not available", L("השידור הסתיים, וההקלטה שלו לא זמינה באתר", "The stream is over, and the site has no recording of it")),
        ("live event has ended", L("השידור הסתיים", "The live stream has ended")),
        ("not currently live", L("הערוץ לא משדר כרגע", "The channel isn't live right now")),
        ("live event will begin", L("השידור החי עוד לא התחיל", "The live stream hasn't started yet")),
        ("premieres in", L("הסרטון עוד לא שודר (בכורה מתוזמנת)", "This video hasn't premiered yet")),
        ("video unavailable", L("הסרטון לא זמין (נמחק, חסום או פרטי)", "Video unavailable (removed, blocked or private)")),
        ("video is unavailable", L("הסרטון לא זמין (נמחק, חסום או פרטי)", "Video unavailable (removed, blocked or private)")),
        ("has been removed", L("הסרטון הוסר", "The video was removed")),
        ("unable to download webpage: http error 404", L("הדף לא נמצא (שגיאה 404). בדוק שהקישור נכון ושלא נמחק.", "Page not found (error 404). Check that the link is right and wasn't removed.")),
        ("unable to download webpage: http error 410", L("הדף הוסר מהאתר (שגיאה 410).", "The page was removed from the site (error 410).")),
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
    var extractStep = 0         // 0 normal · 1 alternate YouTube clients · 2 IPv4 only · 3 IPv4 + fallback clients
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
