// Settings window: language, appearance, sound, saving, sign-in cookies, DaVinci Resolve panel, updates.

import SwiftUI

private final class Reporting: ObservableObject { @Published var on = false }

/// A button that shows the shortcut; after a click, the next keys pressed become the new one.
private struct ShortcutField: View {
    @EnvironmentObject var m: AppModel
    @StateObject private var listener = Listener()

    @MainActor
    final class Listener: ObservableObject {
        @Published var on = false
        private var monitor: Any?
        func start(_ found: @escaping (Shortcut) -> Void) {
            on = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { e in
                MainActor.assumeIsolated {
                    if e.type == .leftMouseDown || e.keyCode == 53 { self.stop(); return }      // a click elsewhere, or Escape
                    if let s = Shortcut(e) { found(s); self.stop() }
                }
                return e.type == .leftMouseDown ? e : nil
            }
        }
        func stop() {
            on = false
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        }
    }

    var body: some View {
        Button {
            if listener.on { listener.stop() } else { listener.start { m.shortcut = $0 } }
        } label: {
            Label(listener.on ? L("לחץ על הצירוף החדש…", "Press the new keys…") : m.shortcut.label, systemImage: "keyboard")
        }
        .help(L("לחץ כדי לשנות", "Click to change"))
        .onDisappear { listener.stop() }
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @StateObject private var reporting = Reporting()

    var body: some View {
        Form {
            Section(L("שפה", "Language")) {
                Picker(L("שפת הממשק", "Interface language"), selection: $m.language) {
                    Text(L("לפי המערכת", "System")).tag("system")
                    Text("עברית").tag("he")
                    Text("English").tag("en")
                }
            }
            Section(L("מראה", "Appearance")) {
                Picker(L("ערכת צבעים", "Color theme"), selection: $m.appearance) {
                    Text(L("לפי המערכת", "System")).tag("system")
                    Text(L("בהיר", "Light")).tag("light")
                    Text(L("כהה", "Dark")).tag("dark")
                }
                .pickerStyle(.segmented)
            }
            Section(L("צליל", "Sound")) {
                Toggle(L("צליל בסוף הורדה", "Play a sound when a download ends"), isOn: $m.soundOn)
                Picker(L("צליל", "Sound"), selection: $m.soundName) {
                    ForEach(AppModel.systemSounds, id: \.self) { Text($0).tag($0) }
                }
                .disabled(!m.soundOn)
            }
            Section(L("שמירה", "Saving")) {
                LabeledContent(L("תיקיית הורדות", "Downloads folder")) {
                    HStack {
                        Text((m.outputDir as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                        Button(L("שנה…", "Change…")) { m.chooseOutputFolder() }
                    }
                }
                Toggle(L("הטמע פרטים ותמונת עטיפה בתוך הקובץ", "Embed details and cover art in the file"), isOn: $m.embedMeta)
            }
            Section(L("הדבקה", "Pasting")) {
                Toggle(L("הדבק לבד קישור שהועתק, כשחוזרים ל-YTD", "Paste a copied link by itself when you come back to YTD"), isOn: $m.autoPaste)
            }
            Section {
                Toggle(L("פתיחת YTD מכל תוכנה, עם הקישור שהועתק", "Open YTD from any program, with the copied link"), isOn: $m.shortcutOn)
                if m.shortcutOn {
                    LabeledContent {
                        ShortcutField()
                    } label: {
                        if m.shortcutTaken {
                            Label(L("תוכנה אחרת כבר משתמשת בקיצור הזה", "Another program already uses this shortcut"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        } else { Text(L("הקיצור", "Shortcut")) }
                    }
                }
            } header: {
                Text(L("קיצור מקלדת", "Keyboard shortcut"))
            } footer: {
                Text(L("מעתיקים קישור בדפדפן ולוחצים על הקיצור: YTD עולה לחזית עם הקישור ואפשרויות ההורדה, ו-Enter מוריד. כשזה פועל, סגירת החלון משאירה את YTD פתוח ב-Dock.",
                       "Copy a link in the browser and press the shortcut: YTD comes to the front with the link and the download options, and Enter downloads. While this is on, closing the window leaves YTD open in the Dock."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker(L("חשבון יוטיוב מדפדפן", "YouTube account from browser"), selection: $m.cookiesBrowser) {
                    Text(L("ללא", "None")).tag("")
                    ForEach(browsers.filter { b in m.cachedInstalledBrowsers.contains { $0.id == b.id } || b.id == m.cookiesBrowser }, id: \.id) {
                        Text($0.name).tag($0.id)
                    }
                }
                if m.cachedProfiles.count > 1 {
                    Picker(L("פרופיל", "Profile"), selection: m.cookiesProfileBinding) {
                        ForEach(m.cachedProfiles) { Text($0.name).tag($0.id) }
                    }
                }
                if let problem = m.cookieProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } header: {
                Text(L("סרטונים שדורשים התחברות", "Videos that require sign-in"))
            } footer: {
                Text(L("נחוץ רק לסרטונים עם הגבלת גיל, לחברי ערוץ או כשיוטיוב שואל \"האם אתה רובוט\". YTD קורא מהפרופיל רק את העוגיות של יוטיוב והתחברות גוגל (לא Gmail או Drive), לקובץ זמני שנמחק בסוף כל הורדה. מומלץ פרופיל נפרד שמחובר לחשבון גוגל משני: כך החשבון הראשי לא בסיכון. בפעם הראשונה macOS יבקש לאשר ל-YTD גישה למפתח של הדפדפן. Safari דורש Full Disk Access, ובו yt-dlp קורא בעצמו את כל העוגיות.",
                       "Only needed for age-restricted or members-only videos, or when YouTube asks whether you are a robot. YTD reads only YouTube and Google sign-in cookies (never Gmail or Drive) from the profile, into a temporary file deleted after every download. A separate profile signed in to a secondary Google account is best: your main account stays out of it. The first time, macOS asks you to let YTD use the browser's key. Safari needs Full Disk Access, and with it yt-dlp reads all of Safari's cookies itself."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack(spacing: 10) {
                    if m.pluginInstalled {
                        Label(L("YTDavinci מותקן", "YTDavinci is installed"), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        Spacer()
                        Button(L("הסר", "Remove")) { m.uninstallResolvePlugin() }
                    } else {
                        Text(resolveStatusText)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("התקן את YTDavinci", "Install YTDavinci")) { m.installResolvePlugin() }
                            .disabled(!ResolvePlugin.studioInstalled)
                    }
                }
                if let note = m.pluginNote {
                    Label(note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } header: {
                Text("DaVinci Resolve")
            } footer: {
                Text(L("ל-DaVinci Resolve Studio. בהתקנה macOS מבקש סיסמת מנהל פעם אחת. אחרי ההתקנה פותחים מחדש את DaVinci, והפאנל נמצא ב-Workspace › Workflow Integrations › YTDavinci.",
                       "For DaVinci Resolve Studio. macOS asks for an admin password once. Then restart DaVinci; the panel is in Workspace › Workflow Integrations › YTDavinci."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("עדכונים", "Updates")) {
                Toggle(L("בדוק עדכונים בכל פתיחה של האפליקציה", "Check for updates every time the app opens"), isOn: $m.autoUpdate)
                HStack(spacing: 10) {
                    Text("YTD").fontWeight(.semibold).frame(width: 52, alignment: .leading)
                    appStatus
                    Spacer()
                    Button(L("מה חדש", "What's new")) { m.settingsWhatsNew = true }
                        .popover(isPresented: $m.settingsWhatsNew) {
                            ScrollView {        // every version, newest first
                                WhatsNewList(versions: WhatsNew.bundled, alwaysHeadings: true)
                                    .padding(18)
                            }
                            .frame(width: 400, height: 360)
                            .environment(\.layoutDirection, m.isRTL ? .rightToLeft : .leftToRight)
                        }
                    switch m.appUpdate {
                    case .checking, .installing:
                        ProgressView().controlSize(.small)
                    case .available:
                        Button(m.canSelfUpdate ? L("עדכן ופתח מחדש", "Update & reopen") : L("לדף הפרויקט", "Project page")) {
                            m.installAppUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                    default:
                        EmptyView()
                    }
                }
                HStack(spacing: 10) {
                    Text("yt-dlp").fontWeight(.semibold).frame(width: 52, alignment: .leading)
                    updateStatus
                    Spacer()
                    switch m.updateState {
                    case .checking, .updating:
                        ProgressView().controlSize(.small)
                    case .available(let v):
                        Button(L("עדכן ל-\(v)", "Update to \(v)")) { m.installUpdate() }
                            .buttonStyle(.borderedProminent)
                    case .notYet where !Tools.isStandalone && m.failedRecently:
                        Button(L("עדכן מ-GitHub", "Update from GitHub")) { m.installYtdlpFromGitHub() }
                            .buttonStyle(.borderedProminent)
                    case .githubFailed:
                        Button(L("נסה שוב", "Try again")) { m.installYtdlpFromGitHub() }
                    default:
                        EmptyView()
                    }
                }
                HStack {
                    Spacer()
                    Button(L("בדוק עדכונים", "Check for updates")) { m.checkForUpdates() }
                        .disabled(m.updateState == .checking || m.updateState == .updating
                                  || m.appUpdate == .checking || m.appUpdate == .installing)
                }
            }
            Section(L("עזרה", "Help")) {
                LabeledContent(L("משהו לא עובד?", "Something isn't working?")) {
                    Button(L("דיווח על תקלה…", "Report a problem…")) { reporting.on = true }
                }
            }
        }
        .sheet(isPresented: $reporting.on) { ReportView(text: m.reportText(nil)).environmentObject(m) }
        .formStyle(.grouped)
        // Grouped Form scrolls natively when bounded — avoids overflowing 13" screens without clipping
        .frame(width: 520)
        .frame(minHeight: 480, idealHeight: 640, maxHeight: 740)
        .onAppear { m.refreshBrowserLists() }
    }

    private var resolveStatusText: String {
        if ResolvePlugin.studioInstalled {
            return L("הורדה מתוך DaVinci, ישר לפרויקט", "Download from inside DaVinci, straight into the project")
        }
        if ResolvePlugin.resolveInstalled {
            return L("מותקנת הגרסה החינמית — נדרש DaVinci Resolve Studio", "Free edition detected — DaVinci Resolve Studio is required")
        }
        return L("DaVinci Resolve לא נמצא במחשב", "DaVinci Resolve wasn't found on this Mac")
    }
}

extension SettingsView {
    @ViewBuilder var appStatus: some View {
        switch m.appUpdate {
        case .idle:
            Text(L("גרסה \(m.appVersion)", "Version \(m.appVersion)"))
        case .checking:
            Text(L("בודק אם יש גרסה חדשה…", "Checking for a newer version…")).foregroundStyle(.secondary)
        case .upToDate:
            Label(L("הגרסה העדכנית ביותר (\(m.appVersion))", "Latest version (\(m.appVersion))"),
                  systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .available(let v):
            Label(m.canSelfUpdate
                    ? L("יש גרסה חדשה: \(v). מותקנת: \(m.appVersion)", "New version: \(v). Installed: \(m.appVersion)")
                    : L("יש גרסה חדשה: \(v). העותק הזה לא מתעדכן אוטומטית, אז מעדכנים מדף הפרויקט.",
                        "New version: \(v). This copy doesn't self-update, so update it from the project page."),
                  systemImage: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .installing:
            Text(m.hasActive ? L("יתעדכן כשההורדות יסתיימו", "Will update when downloads finish")
                             : L("מעדכן… האפליקציה תיפתח מחדש", "Updating… the app will reopen"))
                .foregroundStyle(.secondary)
        case .failed:
            Label(L("הבדיקה נכשלה. יש חיבור לאינטרנט?", "Couldn't check. Are you online?"),
                  systemImage: "wifi.slash").foregroundStyle(.orange)
        case .installFailed(let why):
            Label(L("העדכון נכשל: \(why)", "Update failed: \(why)"),
                  systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder var updateStatus: some View {
        switch m.updateState {
        case .idle:
            Text(L("מותקנת גרסה \(m.version)", "Installed version \(m.version)"))
        case .checking:
            Text(L("בודק אם יש גרסה חדשה…", "Checking for a newer version…")).foregroundStyle(.secondary)
        case .upToDate:
            Label(L("אתה על הגרסה העדכנית ביותר (\(m.version))", "You're on the latest version (\(m.version))"),
                  systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .available(let v):
            Label(L("יש גרסה חדשה: \(v). מותקנת: \(m.version)", "New version available: \(v). Installed: \(m.version)"),
                  systemImage: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .updating:
            Text(L("מעדכן…", "Updating…")).foregroundStyle(.secondary)
        case .updated:
            Label(L("עודכן. עכשיו על הגרסה העדכנית ביותר (\(m.version))", "Updated. Now on the latest version (\(m.version))"),
                  systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .notYet(let v):
            Label(m.failedRecently
                    ? L("גרסה \(v) יצאה אבל עוד לא הגיעה ל-Homebrew. אפשר לקחת אותה ישר מ-GitHub.",
                        "Version \(v) is out but hasn't reached Homebrew yet. You can take it straight from GitHub.")
                    : L("גרסה \(v) יצאה אבל עוד לא הגיעה ל-Homebrew. נסה שוב בעוד כמה שעות.",
                        "Version \(v) is out but hasn't reached Homebrew yet. Try again in a few hours."),
                  systemImage: "clock").foregroundStyle(.orange)
        case .afterRecording(let v):
            Label(L("גרסה \(v) תותקן כשההקלטה החיה תסתיים", "Version \(v) will be installed when the live recording ends"),
                  systemImage: "clock").foregroundStyle(.secondary)
        case .githubFailed:
            Label(L("העדכון של yt-dlp מ-GitHub נכשל. יש חיבור לאינטרנט?", "Updating yt-dlp from GitHub failed. Are you online?"),
                  systemImage: "wifi.slash").foregroundStyle(.orange)
        case .failed:
            Label(L("הבדיקה נכשלה. יש חיבור לאינטרנט?", "Couldn't check. Are you online?"),
                  systemImage: "wifi.slash").foregroundStyle(.orange)
        }
    }
}
