// A problem report: what YTD writes in it, without what is nobody's business. The user sees and edits it before it is sent.

import Foundation

/// Takes out of a log what identifies a person or opens an account: the home folder, email addresses, passwords in a link,
/// signed addresses of media files.
func redact(_ text: String, home: String? = nil) -> String {
    var t = home.map { text.replacingOccurrences(of: $0, with: "~") } ?? text
    for (p, r) in [(#"/(?:Users|home)/[^/\s"']+"#, "~"), (#"[A-Za-z]:\\Users\\[^\\\s"']+"#, "~"),
                   (#"(https?://[^/\s"'<>]*googlevideo\.com)/[^\s"'<>]*"#, "$1/…"),
                   (#"://[^/\s:@]+:[^/\s@]+@"#, "://…@"), (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#, "…@…"),
                   (#"(?i)([?&](?:sig|signature|lsig|token|access_token|key|auth|pot|password|pwd|policy|hdnts)=)[^&\s"'<>]+"#, "$1…")] {
        t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
    }
    return t
}

/// Text as it stands in a link's query.
func encoded(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")) ?? ""
}

/// The report cut to what a link can carry (`max`, counted as it stands in the link): the first lines stay, and as many of
/// the last ones as fit; "…" marks where lines are missing.
func fitReport(_ text: String, max: Int) -> String {
    if encoded(text).count <= max { return text }
    let lines = text.components(separatedBy: "\n"), head = Array(lines.prefix(8))
    var tail: [String] = [], room = max - encoded(head.joined(separator: "\n") + "\n…\n").count
    for l in lines.dropFirst(8).reversed() {
        room -= encoded(l + "\n").count
        if room < 0 { break }
        tail.insert(l, at: 0)
    }
    let out = (head + ["…"] + tail).joined(separator: "\n")
    if encoded(out).count <= max { return out }
    // the first lines alone are too long: only their beginning
    var cut = String.UnicodeScalarView()
    room = max - encoded("…").count
    for c in out.unicodeScalars {
        room -= encoded(String(c)).count
        if room < 0 { break }
        cut.append(c)
    }
    return String(cut) + "…"
}
