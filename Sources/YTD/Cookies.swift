// Signing in: reads only YouTube and Google auth cookies from the profile the user picked.
//
// yt-dlp's own --cookies-from-browser decrypts every cookie in the browser (bank, mail, everything) and asks
// macOS to let its Python read the browser's key. Instead, YTD reads only youtube.com / root google.com /
// accounts.google.com cookies of one profile (never mail.google.com, drive.google.com, etc.), writes them
// to a private temporary file for a single yt-dlp run, and deletes it right after.

import Foundation
import SQLite3
import CommonCrypto
import Security

let browsers: [(id: String, name: String)] = [
    ("chrome", "Chrome"), ("safari", "Safari"), ("firefox", "Firefox"),
    ("brave", "Brave"), ("edge", "Edge"), ("arc", "Arc"),
]

/// Only the browsers that are actually on this Mac.
func detectInstalledBrowsers() -> [(id: String, name: String)] {
    let apps = ["chrome": "Google Chrome", "safari": "Safari", "firefox": "Firefox",
                "brave": "Brave Browser", "edge": "Microsoft Edge", "arc": "Arc"]
    let dirs = ["/Applications", NSHomeDirectory() + "/Applications"]
    let found = browsers.filter { b in
        dirs.contains { FileManager.default.fileExists(atPath: "\($0)/\(apps[b.id] ?? b.name).app") }
    }
    return found.isEmpty ? browsers : found
}

struct BrowserProfile: Identifiable, Hashable {
    let id: String          // Chromium: the profile folder ("Default", "Profile 2"); Firefox: the profile's full path
    let name: String
}

/// Chromium-based browsers: where their data lives, and the Keychain item that holds their cookie key.
let chromiumBrowsers: [String: (dir: String, service: String, account: String)] = [
    "chrome": ("Google/Chrome", "Chrome Safe Storage", "Chrome"),
    "brave": ("BraveSoftware/Brave-Browser", "Brave Safe Storage", "Brave"),
    "edge": ("Microsoft Edge", "Microsoft Edge Safe Storage", "Microsoft Edge"),
    "arc": ("Arc/User Data", "Arc Safe Storage", "Arc"),
]

private var supportDir: String { NSHomeDirectory() + "/Library/Application Support/" }

private func chromiumRoot(_ browser: String) -> String? {
    if let r = ProcessInfo.processInfo.environment["YTD_CHROMEROOT"], browser == "chrome" { return r }   // test hook
    return chromiumBrowsers[browser].map { supportDir + $0.dir }
}

/// A Chromium profile's cookie database. Newer versions keep it in the profile's "Network" folder, older ones in the
/// profile itself; when both are there, the one written last is the one in use.
func chromiumCookieDB(_ root: String, _ profile: String) -> String? {
    guard !profile.isEmpty else { return nil }
    let fm = FileManager.default
    func written(_ p: String) -> Date {
        [p, p + "-wal"].compactMap { (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }.max() ?? .distantPast
    }
    return ["Network/Cookies", "Cookies"].map { "\(root)/\(profile)/\($0)" }.filter { fm.fileExists(atPath: $0) }
        .max { written($0) < written($1) }
}

func browserProfiles(_ browser: String) -> [BrowserProfile] {
    let fm = FileManager.default
    if let root = chromiumRoot(browser) {
        var list: [BrowserProfile] = []
        if let data = fm.contents(atPath: root + "/Local State"),
           let js = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cache = (js["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] {
            list = cache.compactMap { dir, v in
                guard chromiumCookieDB(root, dir) != nil else { return nil }
                let account = (v["user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return BrowserProfile(id: dir, name: [v["name"] as? String ?? dir, account].compactMap { $0 }.joined(separator: " · "))
            }
        } else if chromiumCookieDB(root, "Default") != nil {
            list = [BrowserProfile(id: "Default", name: "Default")]
        }
        return list.sorted { ($0.id == "Default" ? 0 : 1, $0.name) < ($1.id == "Default" ? 0 : 1, $1.name) }
    }
    if browser == "firefox" {
        let root = supportDir + "Firefox/"
        guard let ini = try? String(contentsOfFile: root + "profiles.ini", encoding: .utf8) else { return [] }
        var list: [BrowserProfile] = []
        var inUse: String?
        var name: String?, path: String?, relative = true
        func flush() {
            if let p = path {
                let full = relative ? root + p : p
                if fm.fileExists(atPath: full + "/cookies.sqlite") { list.append(BrowserProfile(id: full, name: name ?? p)) }
            }
            name = nil; path = nil; relative = true
        }
        for raw in ini.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { flush(); continue }
            let kv = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "Name": name = kv[1]
            case "Path": path = kv[1]
            case "IsRelative": relative = kv[1] == "1"
            case "Default" where kv[1].contains("/"): inUse = root + kv[1]      // [Install…] Default= the profile Firefox opens
            default: break
            }
        }
        flush()
        return list.sorted { ($0.id == inUse ? 0 : 1, $0.name) < ($1.id == inUse ? 0 : 1, $1.name) }
    }
    return []
}

struct BrowserCookie {
    var host, name, value, path: String
    var expires: Int64          // unix seconds, 0 = until the browser closes
    var secure, httpOnly: Bool
}

enum CookieReadError: Error {
    case noProfile, noDatabase, keychain(OSStatus), decrypt, database(String)

    var message: String {
        switch self {
        case .noProfile: return L("לא נמצא פרופיל בדפדפן", "No browser profile found")
        case .noDatabase: return L("לא נמצאו עוגיות בפרופיל", "No cookies found in the profile")
        case .keychain(let s) where s == errSecUserCanceled || s == errSecAuthFailed:
            return L("לא אושרה גישה למפתח של הדפדפן ב-Keychain", "Access to the browser's key in Keychain wasn't allowed")
        case .keychain: return L("המפתח של הדפדפן לא נמצא ב-Keychain", "The browser's key wasn't found in Keychain")
        case .decrypt: return L("לא הצלחתי לפענח את העוגיות", "Couldn't decrypt the cookies")
        case .database(let e): return L("לא הצלחתי לקרוא את מסד העוגיות: \(e)", "Couldn't read the cookie database: \(e)")
        }
    }
}

/// Only YouTube domains, root google.com (shared login cookies), and accounts.google.com.
/// Excludes unrelated Google apps like mail.google.com, drive.google.com, photos.google.com, pay.google.com.
func isYouTubeHost(_ h: String) -> Bool {
    let lower = h.lowercased()
    let host = lower.hasPrefix(".") ? String(lower.dropFirst()) : lower
    if host == "youtube.com" || host.hasSuffix(".youtube.com") { return true }
    return host == "google.com" || host == "accounts.google.com"
}

/// Copies a browser's database (it's locked while the browser runs) into a private folder.
private func privateCopy(of db: String, extras: [String]) throws -> (file: String, dir: URL) {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("YTD-db-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let name = (db as NSString).lastPathComponent
    for suffix in [""] + extras where fm.fileExists(atPath: db + suffix) {
        try fm.copyItem(atPath: db + suffix, toPath: dir.appendingPathComponent(name + suffix).path)
    }
    return (dir.appendingPathComponent(name).path, dir)
}

/// Runs one query on a private copy of a browser DB. Opens read-write so WAL-mode DBs (Chrome/Firefox)
/// can replay their -wal/-shm files cleanly even when -shm wasn't present on disk.
private func sqliteRows(_ path: String, _ sql: String, _ row: (OpaquePointer) -> Void) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
        defer { sqlite3_close(db) }
        throw CookieReadError.database(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_close(db) }
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
        throw CookieReadError.database(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(st) }
    while sqlite3_step(st) == SQLITE_ROW { row(st) }
}

private func text(_ st: OpaquePointer, _ i: Int32) -> String {
    sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
}

private func blob(_ st: OpaquePointer, _ i: Int32) -> Data {
    guard let p = sqlite3_column_blob(st, i) else { return Data() }
    return Data(bytes: p, count: Int(sqlite3_column_bytes(st, i)))
}

/// The Chromium cookie key, read from Keychain once per app session (macOS asks the user the first time).
private let keyLock = NSLock()
private var chromiumKeys: [String: Data] = [:]

private func chromiumKey(_ browser: String) throws -> Data {
    keyLock.lock(); defer { keyLock.unlock() }
    if let k = chromiumKeys[browser] { return k }
    var password: Data
    if let test = ProcessInfo.processInfo.environment["YTD_CHROMEPASS"], browser == "chrome" {
        password = Data(test.utf8)
    } else {
        guard let kc = chromiumBrowsers[browser] else { throw CookieReadError.noProfile }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: kc.service,
                                kSecAttrAccount as String: kc.account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let d = out as? Data else { throw CookieReadError.keychain(status) }
        password = d
    }
    var key = Data(count: kCCKeySizeAES128)
    let salt = Data("saltysalt".utf8)
    let rc = key.withUnsafeMutableBytes { k in
        password.withUnsafeBytes { p in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                     s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                     k.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
            }
        }
    }
    guard rc == kCCSuccess else { throw CookieReadError.decrypt }
    chromiumKeys[browser] = key
    return key
}

private func chromiumDecrypt(_ enc: Data, key: Data, dbVersion: Int) -> String? {
    guard enc.count > 3, enc.prefix(3) == Data("v10".utf8) else { return String(data: enc, encoding: .utf8) }
    let body = enc.dropFirst(3)
    let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
    var out = Data(count: body.count + kCCBlockSizeAES128)
    var moved = 0
    let outCount = out.count
    let rc = out.withUnsafeMutableBytes { o in
        body.withUnsafeBytes { b in
            key.withUnsafeBytes { k in
                iv.withUnsafeBytes { v in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, v.baseAddress, b.baseAddress, body.count,
                            o.baseAddress, outCount, &moved)
                }
            }
        }
    }
    guard rc == kCCSuccess else { return nil }
    var plain = out.prefix(moved)
    if dbVersion >= 24 { plain = plain.dropFirst(32) }      // newer Chrome puts a hash of the domain first
    return String(data: plain, encoding: .utf8)
}

/// The YouTube and Google auth cookies of one browser profile. Nothing else is read or decrypted.
func youTubeCookies(browser: String, profile: String) throws -> [BrowserCookie] {
    let fm = FileManager.default
    if let root = chromiumRoot(browser) {
        guard let db = chromiumCookieDB(root, profile) else { throw CookieReadError.noDatabase }
        let copy = try privateCopy(of: db, extras: ["-journal", "-wal", "-shm"])
        defer { try? fm.removeItem(at: copy.dir) }
        var version = 0
        try? sqliteRows(copy.file, "SELECT value FROM meta WHERE key = 'version'") { version = Int(text($0, 0)) ?? 0 }
        // only rows for these two sites ever leave the database (the LIKE is a pre-filter, checked strictly below)
        let sql = "SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly FROM cookies "
            + "WHERE host_key LIKE '%youtube.com' OR host_key LIKE '%google.com'"
        var rows: [(String, String, String, Data, String, Int64, Bool, Bool)] = []
        try sqliteRows(copy.file, sql) { st in
            rows.append((text(st, 0), text(st, 1), text(st, 2), blob(st, 3), text(st, 4),
                         sqlite3_column_int64(st, 5), sqlite3_column_int(st, 6) != 0, sqlite3_column_int(st, 7) != 0))
        }
        let wanted = rows.filter { isYouTubeHost($0.0) }
        guard !wanted.isEmpty else { return [] }
        let key = try chromiumKey(browser)
        var failed = 0
        let cookies: [BrowserCookie] = wanted.compactMap { r in
            let value: String
            if !r.2.isEmpty { value = r.2 }
            else if let v = chromiumDecrypt(r.3, key: key, dbVersion: version) { value = v }
            else { failed += 1; return nil }
            // Chrome counts microseconds from 1601
            let expires = r.5 > 0 ? max(0, r.5 / 1_000_000 - 11_644_473_600) : 0
            return BrowserCookie(host: r.0, name: r.1, value: value, path: r.4, expires: expires, secure: r.6, httpOnly: r.7)
        }
        if cookies.isEmpty && failed > 0 { throw CookieReadError.decrypt }
        return cookies
    }
    if browser == "firefox" {
        let db = profile + "/cookies.sqlite"
        guard fm.fileExists(atPath: db) else { throw CookieReadError.noDatabase }
        let copy = try privateCopy(of: db, extras: ["-wal", "-shm"])
        defer { try? fm.removeItem(at: copy.dir) }
        let sql = "SELECT host, name, value, path, expiry, isSecure, isHttpOnly FROM moz_cookies "
            + "WHERE (host LIKE '%youtube.com' OR host LIKE '%google.com') AND originAttributes NOT LIKE '%userContextId=%'"
        var cookies: [BrowserCookie] = []
        try sqliteRows(copy.file, sql) { st in
            var exp = sqlite3_column_int64(st, 4)
            if exp > 100_000_000_000 { exp /= 1000 }        // newer Firefox stores milliseconds
            cookies.append(BrowserCookie(host: text(st, 0), name: text(st, 1), value: text(st, 2), path: text(st, 3),
                                         expires: exp, secure: sqlite3_column_int(st, 5) != 0, httpOnly: sqlite3_column_int(st, 6) != 0))
        }
        return cookies.filter { isYouTubeHost($0.host) }
    }
    throw CookieReadError.noProfile
}

/// Where the one-run cookie files live: a folder only this user can open.
/// Files are prefixed with the process PID so a second instance never wipes an active run's cookies.
let cookieTempDir = FileManager.default.temporaryDirectory.appendingPathComponent("YTD-cookies", isDirectory: true)
private let ownCookiePrefix = "pid\(ProcessInfo.processInfo.processIdentifier)-"

/// Writes the cookies in the format yt-dlp reads, readable only by this user.
func writeCookieFile(_ cookies: [BrowserCookie]) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: cookieTempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = cookieTempDir.appendingPathComponent(ownCookiePrefix + UUID().uuidString + ".txt")
    var s = "# Netscape HTTP Cookie File\n"
    for c in cookies where !c.name.contains(where: { $0 == "\t" || $0.isNewline }) && !c.value.contains(where: { $0 == "\t" || $0.isNewline }) {
        let host = c.host
        s += [(c.httpOnly ? "#HttpOnly_" : "") + host, host.hasPrefix(".") ? "TRUE" : "FALSE", c.path.isEmpty ? "/" : c.path,
              c.secure ? "TRUE" : "FALSE", String(c.expires), c.name, c.value].joined(separator: "\t") + "\n"
    }
    guard fm.createFile(atPath: url.path, contents: Data(s.utf8), attributes: [.posixPermissions: 0o600]) else {
        throw CookieReadError.database("can't write the temporary file")
    }
    return url
}

/// Removes cookie files belonging to this process or stale leftovers from crashed runs (> 1h old).
func clearCookieFiles(onlyStale: Bool = false) {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(at: cookieTempDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
    let now = Date()
    for url in items {
        let name = url.lastPathComponent
        let isOwn = name.hasPrefix(ownCookiePrefix)
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let stale = now.timeIntervalSince(mtime) > 3600
        if (!onlyStale && isOwn) || stale {
            try? fm.removeItem(at: url)
        }
    }
}
