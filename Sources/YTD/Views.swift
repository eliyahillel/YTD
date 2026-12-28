// Main window views, controls, animations, downloads list, banners, and footer.

import SwiftUI
import AppKit

// MARK: - Views

private let envAdvInline = ProcessInfo.processInfo.environment["YTD_ADVINLINE"] != nil
private let envSettingsInline = ProcessInfo.processInfo.environment["YTD_SETTINGSINLINE"] != nil
private let envSplitFrozen = ProcessInfo.processInfo.environment["YTD_SPLIT"].flatMap { Double($0) }.map { CGFloat($0) }

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            if envAdvInline {
                AdvancedView()      // test runs: the panel in the main window, where snapshots can see it
            } else if envSettingsInline {
                SettingsView()      // test runs: the settings window's content, where snapshots can see it
            } else {
                if !m.missing.isEmpty { MissingToolsBanner() }
                if m.missing.isEmpty && m.showGitHubOffer { GitHubYtdlpBanner() }
                if let n = m.nightly, !m.showGitHubOffer, !m.liveRecording { NightlyBanner(n: n) }
                if m.whatsNewMode != nil { WhatsNewBanner() }
                InputSection()
                    .padding(.horizontal, 28)
                    .padding(.top, 24)
                    .padding(.bottom, 22)
                Divider()
                DownloadsList()
                    // gives way when a banner needs the room: the top of the window and the footer always stay in view
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                    .clipped()
                FooterBar()
            }
        }
        .frame(minWidth: 660, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: URL.self) { items, _ in
            let files = items.filter(\.isFileURL).map(\.path)
            guard !items.isEmpty else { return false }
            if files.isEmpty { m.url = items.map(\.absoluteString).joined(separator: " ") } else { m.addFiles(files) }
            return true
        }
        .dropDestination(for: String.self) { items, _ in
            let links = linksIn(items.joined(separator: "\n"))
            guard !links.isEmpty else { return false }
            m.url = links.joined(separator: " ")
            return true
        }
        .onAppear { m.openMain = { openWindow(id: "main") }; m.onLaunch() }
        .sheet(isPresented: $m.showAdvanced) { AdvancedView().environmentObject(m) }
        .sheet(isPresented: $m.showPicker) { if let pl = m.playlist { PlaylistPicker(pl: pl, skipped: m.skipped).environmentObject(m) } }
        .sheet(item: $m.report) { ReportView(text: m.reportText($0.job)).environmentObject(m) }
    }
}

struct MissingToolsBanner: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
            Text(m.installing ? m.installLine : L("חסרים רכיבים: \(m.missing.joined(separator: ", "))", "Missing components: \(m.missing.joined(separator: ", "))"))
                .lineLimit(1)
            Spacer()
            if m.installing {
                ProgressView().controlSize(.small)
            } else {
                Button(Tools.find("brew") == nil ? L("התקן Homebrew", "Install Homebrew") : L("התקן", "Install")) { m.installMissing() }
                    .controlSize(.large)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.orange.opacity(0.12))
    }
}

/// The versions' notes: an icon and one line per change; a small version heading when there are several.
struct WhatsNewList: View {
    let versions: [WhatsNewVersion]
    var alwaysHeadings = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(versions) { v in
                VStack(alignment: .leading, spacing: 8) {
                    if versions.count > 1 || alwaysHeadings {
                        Text(L("גרסה \(v.version)", "Version \(v.version)"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    ForEach(v.items.indices, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: v.items[i].icon).foregroundStyle(Color.accentColor).frame(width: 20)
                            Text(v.items[i].text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

private final class MeasuredHeight: ObservableObject { @Published var h: CGFloat = 0 }
private struct WhatsNewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One line at the top of the main window: "YTD is now version X" after an update, "What's new in X" before one.
/// Folded; "What's new" opens the notes in place (never a window in the way of paste → Enter).
struct WhatsNewBanner: View {
    @EnvironmentObject var m: AppModel
    @StateObject private var measured = MeasuredHeight()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles").foregroundStyle(Color.accentColor).font(.title3)
                Text(title).fontWeight(.medium)
                Spacer()
                Button(m.whatsNewOpen ? L("הסתר", "Hide") : L("מה חדש", "What's new")) { m.toggleWhatsNew() }
                Button { m.closeWhatsNew() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help(L("סגור", "Close"))
            }
            if m.whatsNewOpen {
                // Measure real wrapped content height (multi-line Hebrew items fit without artificial scrollbars),
                // capped at 190pt so many skipped versions scroll inside the banner.
                ScrollView {
                    WhatsNewList(versions: m.whatsNewShown, alwaysHeadings: m.whatsNewShowAll)
                        .padding(.leading, 36)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: WhatsNewHeightKey.self, value: g.size.height)
                        })
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: listHeight)
                .onPreferenceChange(WhatsNewHeightKey.self) { h in
                    if h > 0, abs(h - measured.h) > 1 { measured.h = h }
                }
                .transition(.opacity)
                HStack {
                    if m.whatsNewHasEarlier {
                        Button(m.whatsNewShowAll ? L("רק מה שחדש", "Only what's new") : L("גרסאות קודמות", "Earlier versions")) {
                            withAnimation(.easeOut(duration: 0.2)) { m.whatsNewShowAll.toggle() }
                        }
                        .buttonStyle(.borderless)
                        .padding(.leading, 36)
                    }
                    Spacer()
                    if case .preview = m.whatsNewMode {
                        Button(m.canSelfUpdate ? L("עדכן ופתח מחדש", "Update & reopen") : L("לדף הפרויקט", "Project page")) {
                            m.installAppUpdate()
                            m.closeWhatsNew()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.accentColor.opacity(0.08))
    }

    private var listHeight: CGFloat {
        if measured.h > 0 { return min(190, ceil(measured.h) + 2) }
        let shown = m.whatsNewShown
        let rows = shown.reduce(0) { $0 + $1.items.count }
        let heads = shown.count > 1 || m.whatsNewShowAll ? shown.count : 0
        return min(190, CGFloat(rows) * 34 + CGFloat(heads) * 26)
    }

    private var title: String {
        switch m.whatsNewMode {
        case .updated(let v): return L("האפליקציה עודכנה לגרסה \(v)", "YTD is now version \(v)")
        case .preview(let v): return L("מה חדש בגרסה \(v)", "What's new in version \(v)")
        case nil: return ""
        }
    }
}

/// Shown after a failed download when a newer yt-dlp is out but Homebrew doesn't have it yet.
struct GitHubYtdlpBanner: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: m.githubJustInstalled ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(m.githubJustInstalled ? Color.green : Color.accentColor).font(.title3)
            Text(message).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if m.githubInstalling {
                ProgressView().controlSize(.small)
            } else if m.githubJustInstalled {
                if m.jobs.contains(where: { $0.state == .failed }) {
                    Button(L("נסה שוב את מה שנכשל", "Retry what failed")) { m.retryFailed(); m.githubBannerHidden = true }
                        .controlSize(.large)
                }
            } else {
                Button(L("עדכן מ-GitHub", "Update from GitHub")) { m.installYtdlpFromGitHub() }
                    .controlSize(.large)
            }
            if !m.githubInstalling {
                Button { m.githubBannerHidden = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help(L("סגור", "Close"))
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background((m.githubJustInstalled ? Color.green : Color.accentColor).opacity(0.10))
    }

    private var message: String {
        if m.githubInstalling { return L("מוריד את yt-dlp מ-GitHub…", "Downloading yt-dlp from GitHub…") }
        if m.githubJustInstalled { return L("הותקנה גרסה \(m.version) של yt-dlp.", "yt-dlp is now version \(m.version).") }
        if m.updateState == .githubFailed {
            return L("ההורדה מ-GitHub נכשלה. יש חיבור לאינטרנט?", "The download from GitHub failed. Are you online?")
        }
        if case .notYet(let v) = m.updateState {
            return L("יצאה גרסה חדשה של yt-dlp (\(v)) ועוד לא הגיעה ל-Homebrew. ייתכן שהיא מתקנת את הכשל.",
                     "A new yt-dlp (\(v)) is out but hasn't reached Homebrew yet. It may fix the failure.")
        }
        return ""
    }
}

/// After a download that yt-dlp couldn't read: the build of last night may already have the fix.
struct NightlyBanner: View {
    @EnvironmentObject var m: AppModel
    let n: AppModel.Nightly
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "flask").foregroundStyle(Color.accentColor).font(.title3)
            Text(message).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if n.state == .installing {
                ProgressView().controlSize(.small)
            } else {
                Button(L("התקן ונסה שוב", "Install and retry")) { m.installNightly() }.controlSize(.large)
                Button { m.nightly = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help(L("סגור", "Close"))
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.accentColor.opacity(0.10))
    }

    private var message: String {
        switch n.state {
        case .installing: return L("מוריד את yt-dlp מ-GitHub…", "Downloading yt-dlp from GitHub…")
        case .failed: return L("ההורדה מ-GitHub נכשלה. יש חיבור לאינטרנט?", "The download from GitHub failed. Are you online?")
        case .offered:
            let date = n.tag.split(separator: ".").prefix(3).reversed().map { String(Int($0) ?? 0) }.joined(separator: ".")
            return L("ייתכן שהתיקון כבר קיים: יש גרסת פיתוח של yt-dlp מ-\u{2066}\(date)\u{2069}.", "The fix may already exist: there is a development build of yt-dlp from \(date).")
        }
    }
}

/// Soft rounded panel used for the preview, clip editor and download rows.
/// One set of measures for both windows: softly rounded, never full capsules.
/// Matches the system controls and grouped sections of the settings window.
enum UI {
    static let control: CGFloat = 7    // buttons, pills, chips, the Video/Audio switch
    static let field: CGFloat = 12     // the link field = control + its 5pt inset, so the button sits concentric
    static let card: CGFloat = 10      // cards, panels, banners (like the settings sections)
    static let small: CGFloat = 8      // thumbnails, code, list rows
    static let badge: CGFloat = 5      // small counters and tags
    static let gap: CGFloat = 14       // between rows of the top section
}

struct Card: ViewModifier {
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: UI.card).fill(Color.primary.opacity(0.05)))
    }
}

/// Optional add-ons: lighter than the main choices — outlined, filled only when switched on.
/// Uses a plain Button so keyboard Tab/Space navigation works natively alongside mouse clicks.
struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { ChipBody(configuration: configuration) }

    struct ChipBody: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let on = configuration.isOn
            Button {
                if enabled { configuration.isOn.toggle() }
            } label: {
                configuration.label
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(on ? Color.accentColor : Color.primary.opacity(0.85))
                    .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(on ? Color.accentColor.opacity(0.16) : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: UI.control, style: .continuous).strokeBorder(on ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.16), lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: UI.control, style: .continuous))
            }
            .buttonStyle(.plain)
            // a soft press: colors ease in, the chip dips and springs back
            .animation(.easeOut(duration: 0.18), value: on)
            .phaseAnimator([CGFloat(1), 0.96], trigger: on) { v, scale in v.scaleEffect(scale) } animation: { phase in
                phase == 1 ? .spring(response: 0.28, dampingFraction: 0.75) : .easeOut(duration: 0.07)
            }
            .opacity(enabled ? 1 : 0.4)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

/// The main action: drawn by hand so it is the same rounded control on every macOS version
/// (the system draws this kind of button differently on every macOS version).
struct CapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { CapsuleBody(configuration: configuration) }

    struct CapsuleBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.accentColor.opacity(enabled ? 1 : 0.45)))
                .overlay(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.black.opacity(configuration.isPressed ? 0.15 : 0)))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .contentShape(RoundedRectangle(cornerRadius: UI.control, style: .continuous))
        }
    }
}

/// Video / Audio: a switch whose highlight slides to the chosen side.
struct KindToggle: View {
    @EnvironmentObject var m: AppModel
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            segment(.video, L("וידאו", "Video"), "film")
            segment(.audio, L("אודיו", "Audio"), "music.note")
            segment(.subs, L("טקסט", "Text"), "captions.bubble")
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: UI.control, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        .fixedSize()
    }

    private func segment(_ kind: MediaKind, _ title: String, _ icon: String) -> some View {
        let on = m.kind == kind
        return Button {
            guard !on else { return }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { m.kind = kind }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 13, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.75))
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background {
                if on { RoundedRectangle(cornerRadius: UI.control - 2, style: .continuous).fill(Color.accentColor).matchedGeometryEffect(id: "thumb", in: ns) }
            }
            .contentShape(RoundedRectangle(cornerRadius: UI.control - 2, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension View {
    func card(padding: CGFloat = 14) -> some View { modifier(Card(padding: padding)) }
}

// Link field + download button, preview, one row of options, optional clip editor.
struct InputSection: View {
    @EnvironmentObject var m: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: UI.gap) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                TextField(L("הדבק קישור ולחץ Enter", "Paste a link and press Enter"), text: $m.url)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    // Hebrew (and the Hebrew placeholder) hugs the right edge; a pasted URL edits naturally left-to-right
                    .environment(\.layoutDirection, linkIsLatin ? .leftToRight : (m.isRTL ? .rightToLeft : .leftToRight))
                    .multilineTextAlignment(.leading)
                    .focused($focused)
                    .onSubmit { m.startDownload() }
                if m.fetching { ProgressView().controlSize(.small) }
                if !m.url.isEmpty {
                    Button { m.url = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 14)) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.tertiary)
                }
                Button { m.startDownload() } label: {
                    Label(downloadTitle, systemImage: m.pendingDownload ? "hourglass" : "arrow.down")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 6)
                        .frame(minWidth: 76)
                }
                .buttonStyle(CapsuleButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!m.canDownload)
            }
            // the same inset on every side, so the button's corners sit concentric in the field's
            .padding(.leading, 18)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: UI.field, style: .continuous).fill(Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: UI.field, style: .continuous)
                .strokeBorder(focused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: focused ? 2 : 1))

            if m.several {
                HStack(spacing: 12) {
                    Image(systemName: "list.number").font(.title3).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("\(m.links.count) קישורים", "\(m.links.count) links")).font(.headline)
                        Text(L("יירדו אחד אחרי השני, עם הבחירות שלמטה.", "They'll download one after the other, with the choices below.")).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .card()
            }

            if !m.files.isEmpty { FilesSection() } else {
                if m.info != nil || m.fetchError != nil || m.playlist != nil { PreviewRow() }
                if m.info != nil, m.playlist != nil { PlaylistQuestion() }
                if let prev = m.previousDownloads.first { AlreadyDownloaded(job: prev, more: m.previousDownloads.count - 1) }

                ControlsRow()

                if m.useRanges && !m.downloadsPlaylist && !m.several && m.info?.isLive != true { RangeEditor() }

                if m.noText {
                    Label(m.info?.isLive == true ? L("לשידור חי אין עדיין כתוביות.", "A live stream doesn't have subtitles yet.") : L("אין כתוביות לסרטון הזה", "This video has no subtitles"),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                if m.info?.isLive == true, m.kind != .subs {
                    Label(L("זה שידור חי. ההקלטה מתחילה מעכשיו ונמשכת עד שתעצור אותה, והקובץ נשמר כשעוצרים.",
                            "This is a live stream. Recording starts now and runs until you stop it; the file is saved when you stop."),
                          systemImage: "dot.radiowaves.left.and.right")
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                if m.currentOptions.needsConversion, m.info?.isLive != true {
                    Label(L("\(conversionRes) ב-H.264 דורש המרה במחשב, וזה איטי. כדי לקבל את הקובץ מהר: 1080p, או VP9/AV1.",
                            "\(conversionRes) in H.264 has to be converted on your Mac, which is slow. For a fast download pick 1080p, or VP9/AV1."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var conversionRes: String {
        m.currentOptions.targetHeight.map(qualityLabel) ?? L("האיכות הזו", "This quality")
    }

    /// True when the field holds left-to-right text (a link); empty or Hebrew text stays right-aligned.
    private var linkIsLatin: Bool {
        guard let first = m.url.unicodeScalars.first(where: { CharacterSet.letters.contains($0) }) else { return false }
        return !(0x0590...0x08FF).contains(first.value)
    }

    private var downloadTitle: String {
        if m.pendingDownload { return L("ממתין", "Waiting") }
        if !m.files.isEmpty { return L("עבד", "Process") + (m.files.count > 1 ? " \(m.files.count)" : "") }
        let n = m.downloadsPlaylist ? m.chosen.count : m.several ? m.links.count : m.useRanges ? m.ranges.count : 1
        return n > 1 ? L("הורד \(n)", "Download \(n)") : L("הורד", "Download")
    }
}

struct Chip: View {
    let text: String
    let symbol: String
    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: UI.badge, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

struct PreviewRow: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if let i = m.info {
            HStack(spacing: 16) {
                AsyncImage(url: i.thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) }
                    placeholder: { Color.primary.opacity(0.06) }
                    .frame(width: 176, height: 99)
                    .clipShape(RoundedRectangle(cornerRadius: UI.small))
                VStack(alignment: .leading, spacing: 8) {
                    Text(i.title).font(.title3.weight(.semibold)).lineLimit(2)
                    if !i.uploader.isEmpty {
                        Text(i.uploader).font(.body).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        if i.isLive { Chip(text: L("שידור חי", "LIVE"), symbol: "dot.radiowaves.left.and.right") }
                        if let d = i.duration { Chip(text: formatTime(d), symbol: "clock") }
                        if let h = i.maxHeight { Chip(text: qualityLabel(h), symbol: "sparkles.tv") }
                        if let f = i.fps, f > 30 { Chip(text: "\(f)fps", symbol: "speedometer") }
                        if !i.chapters.isEmpty {
                            Chip(text: L("\(i.chapters.count) פרקים", "\(i.chapters.count) chapters"), symbol: "list.bullet")
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .card()
        } else if let pl = m.playlist {
            HStack(spacing: 16) {
                AsyncImage(url: pl.entries.first?.thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) }
                    placeholder: { Color.primary.opacity(0.06) }
                    .frame(width: 176, height: 99)
                    .clipShape(RoundedRectangle(cornerRadius: UI.small))
                VStack(alignment: .leading, spacing: 8) {
                    Text(pl.title).font(.title3.weight(.semibold)).lineLimit(2)
                    Chip(text: L("פלייליסט", "Playlist") + " · " + m.playlistCount, symbol: "list.and.film")
                    Text(L("הסרטונים יירדו לתיקייה בשם הפלייליסט", "The videos will be saved to a folder named after the playlist")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                ChooseVideosButton()
            }
            .card()
        } else if let e = m.fetchError {
            HStack(spacing: 12) {
                Label(e, systemImage: "exclamationmark.triangle.fill")
                    .font(.body)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if m.fetchNeedsLogin {
                    Menu {
                        ForEach(m.cachedInstalledBrowsers, id: \.id) { b in Button(b.name) { m.loginAndRefetch(b.id) } }
                    } label: { Text(L("התחבר דרך…", "Sign in via…")) }
                    .fixedSize()
                }
                if m.fetchCanRetry {
                    Button(L("נסה שוב", "Try again")) { m.refetch() }
                }
            }
            .controlSize(.large)
            .card()
        }
    }
}

/// Shown when this video was already downloaded before (from the saved history).
struct AlreadyDownloaded: View {
    @ObservedObject var job: Job
    let more: Int
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("כבר הורדת את הסרטון הזה", "You already downloaded this video")
                     + (more > 0 ? L(" (\(more + 1) פעמים)", " (\(more + 1) times)") : ""))
                    .font(.headline)
                Text("\(job.date.formatted(date: .abbreviated, time: .shortened)) · \(job.subtitle)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(L("הצג ב-Finder", "Show in Finder")) { m.reveal(job) }
                .controlSize(.large)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: UI.card).fill(Color.orange.opacity(0.12)))
    }
}

/// Shown when the pasted link is one video out of a playlist.
struct PlaylistQuestion: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if let pl = m.playlist {
            HStack(spacing: 12) {
                Image(systemName: "list.and.film").font(.title3).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("הסרטון הזה הוא חלק מפלייליסט. מה להוריד?", "This video is part of a playlist. What should be downloaded?")).font(.headline)
                    Text(pl.title + " · " + m.playlistCount).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Picker("", selection: $m.wholePlaylist) {
                    Text(L("רק את הסרטון הזה", "Just this video")).tag(false)
                    Text(m.chosen.count < pl.entries.count ? m.playlistCount : L("את כל הפלייליסט (\(pl.entries.count))", "The whole playlist (\(pl.entries.count))")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .controlSize(.large)
                Button { m.showPicker = true } label: { Image(systemName: "checklist") }
                    .controlSize(.large)
                    .help(L("בחירת סרטונים…", "Choose videos…"))
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: UI.card).fill(Color.accentColor.opacity(0.12)))
        }
    }
}

struct ControlsRow: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: UI.gap) {
            FlowLayout(spacing: 10) {          // the language goes to a second line in a narrow window
                KindToggle()
                FormatPills()
                LanguagePill()
            }

            // Extras: one click each, state always visible
            HStack(spacing: 8) {
                Text(L("להוריד גם:", "Also get:")).foregroundStyle(.secondary)
                Group {
                    Toggle(isOn: extra($m.wantSubs)) { Label(L("כתוביות", "Subtitles"), systemImage: "captions.bubble") }
                        .help(L("כתוביות בעברית ובאנגלית (קובצי SRT)", "Hebrew and English subtitles (SRT files)"))
                    Toggle(isOn: extra($m.wantThumb)) { Label(L("תמונה", "Thumbnail"), systemImage: "photo") }
                        .help(L("התמונה הממוזערת של הסרטון (JPG)", "The video's thumbnail (JPG)"))
                    Toggle(isOn: extra($m.wantInfo)) { Label(L("תיאור", "Description"), systemImage: "doc.text") }
                        .help(L("קובץ טקסט עם התיאור, הערוץ, התאריך ומספר הצפיות", "A text file with the description, channel, date and view count"))
                }
                .disabled(m.kind == .subs)
                Spacer(minLength: 0)
                Toggle(isOn: $m.useRanges) { Label(L("רק קטע", "Clip only"), systemImage: "scissors") }
                    .help(L("הורד רק קטע מהסרטון", "Download only part of the video"))
                    .disabled(m.downloadsPlaylist || m.several || m.info?.isLive == true)
                // lit while advanced parameters are on, so they're never forgotten
                Toggle(isOn: Binding(get: { m.advancedCount > 0 }, set: { _ in m.showAdvanced = true })) {
                    Label(m.advancedCount > 0 ? L("מתקדם · \(m.advancedCount)", "Advanced · \(m.advancedCount)") : L("מתקדם", "Advanced"),
                          systemImage: "slider.horizontal.3")
                }
                .help(L("פרמטרים של yt-dlp ועיבוד ב-ffmpeg", "yt-dlp parameters and ffmpeg processing"))
            }
            .toggleStyle(ChipToggleStyle())
        }
        .controlSize(.large)
    }

    /// What comes along with a video; nothing does when only the text is wanted.
    private func extra(_ b: Binding<Bool>) -> Binding<Bool> { Binding(get: { b.wrappedValue && m.kind != .subs }, set: { b.wrappedValue = $0 }) }
}

/// The language to hear the video in, when it was dubbed: only an icon until another one is chosen. For text alone: which
/// subtitles to take.
struct LanguagePill: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if let i = m.info, !m.downloadsPlaylist {
            if m.kind == .subs, let list = i.subChoices, list.count > 1 {
                let now = m.subLang ?? list[0].code
                pill(name(list.first { $0.code == now } ?? list[0]), Binding(get: { now }, set: { m.subLang = $0 }), list.map { ($0.code, name($0)) }, L("שפת הכתוביות", "Subtitle language"))
            } else if m.kind != .subs, i.audioLangs.count > 1 {
                pill(m.audioLang.map(languageName), Binding(get: { m.audioLang ?? i.audioLangs[0] }, set: { m.audioLang = $0 == i.audioLangs[0] ? nil : $0 }),
                     i.audioLangs.enumerated().map { ($0.element, languageName($0.element) + ($0.offset == 0 ? L(" (מקורי)", " (original)") : "")) }, L("שפת הדיבור", "Spoken language"))
            }
        }
    }

    private func name(_ c: SubtitleChoice) -> String { languageName(c.code) + (c.auto ? L(" (אוטומטי)", " (automatic)") : "") }

    private func pill(_ text: String?, _ choice: Binding<String>, _ options: [(String, String)], _ help: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(Color.accentColor).allowsHitTesting(false)
            Menu {
                Picker("", selection: choice) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.inline).labelsHidden()
            } label: { Text(text ?? "").font(.system(size: 13)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize()
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).allowsHitTesting(false)
        }
        .padding(.horizontal, 10)
        .frame(height: SplitPills.h)
        .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.primary.opacity(0.08)))
        .contentShape(RoundedRectangle(cornerRadius: UI.control, style: .continuous))
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Quality pills: one pill (audio format) that splits into two (resolution + codec) like a drop

final class PillWidths: ObservableObject { @Published var w: [Int: CGFloat] = [:] }

struct PillWidthKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue()) { $1 } }
}

struct FormatPills: View {
    @EnvironmentObject var m: AppModel
    @StateObject private var widths = PillWidths()

    var body: some View {
        // YTD_SPLIT (test runs) freezes the animation at a point, to check its frames
        SplitPills(split: envSplitFrozen ?? (m.kind == .video ? 1 : 0), w: widths.w)
            // slower than the toggle, so the stretch and the division can be seen
            .animation(.timingCurve(0.45, 0, 0.4, 1, duration: 0.55), value: m.kind)
            .onPreferenceChange(PillWidthKey.self) { v in
                if v != widths.w { withAnimation(.snappy(duration: 0.2)) { widths.w = v } }
            }
    }
}

/// Draws both pill backgrounds in one blurred + thresholded layer, so as the second pill
/// leaves the first they stay joined by a stretching neck that snaps — then settle apart.
struct SplitPills: View, Animatable {
    @EnvironmentObject var m: AppModel
    @Environment(\.layoutDirection) private var dir
    var split: CGFloat
    var w: [Int: CGFloat]
    var animatableData: CGFloat { get { split } set { split = newValue } }

    static let h: CGFloat = 30, gap: CGFloat = 10, pad: CGFloat = 10

    var body: some View {
        let s = split, c = min(max(split, 0), 1)
        let wRes = w[0] ?? 90, wCodec = w[1] ?? 90, wAud = w[2] ?? 90
        let full = wRes + Self.gap + wCodec
        // 1) the single pill stretches to nearly the full length  2) it pinches and divides in two
        // linear inside: the one timing curve below sets the pace, so nothing slows down twice
        let t1 = min(max(s / 0.45, 0), 1)
        let t2 = (s - 0.45) / 0.55
        let t2c = min(max(t2, 0), 1)
        let stretched = wAud + (full * 0.94 - wAud) * t1
        // the halves pull a little further apart than their final places (the neck stretches and snaps), then settle back
        let pull = 16 * sin(.pi * min(max(t2c, 0), 1))
        let aRight = stretched + (wRes - stretched) * t2c - pull
        let bLeft = stretched * 0.5 + (wRes + Self.gap - stretched * 0.5) * t2c + pull
        let bRight = stretched + (full - stretched) * t2c
        let wA = max(aRight, 1)
        let xB = bLeft, wB = max(bRight - bLeft, 1)
        // thinner while stretched and at the moment of division, full again once apart
        let thin = 1 - 0.1 * t1 * (1 - min(max(t2, 0), 1)) - 0.12 * sin(.pi * min(max(t2, 0), 1))
        let hA = Self.h * thin, hB = Self.h * thin
        let total = max(wA, bRight)
        let rtl = dir == .rightToLeft
        let place = { (x: CGFloat, width: CGFloat) -> CGFloat in rtl ? total - x - width : x }
        let fill = Color.primary.opacity(0.08)
        let p = Self.pad

        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                ctx.addFilter(.alphaThreshold(min: 0.5, color: fill))
                ctx.addFilter(.blur(radius: 4))   // also rounds the corners: drawn 4pt sharper above to end up at UI.control
                ctx.drawLayer { l in
                    l.fill(RoundedRectangle(cornerRadius: UI.control - 4, style: .continuous).path(in: CGRect(x: place(0, wA) + p, y: p + (Self.h - hA) / 2, width: wA, height: hA)), with: .color(.black))
                    if s > 0.01 && wB > 1 {
                        l.fill(RoundedRectangle(cornerRadius: UI.control - 4, style: .continuous).path(in: CGRect(x: place(xB, wB) + p, y: p + (Self.h - hB) / 2, width: wB, height: hB)), with: .color(.black))
                    }
                }
            }
            .frame(width: total + 2 * p, height: Self.h + 2 * p)
            .offset(x: -p, y: -p)
            .allowsHitTesting(false)

            pill(0, resolutionMenu, width: wA)
                .offset(x: place(0, wA))
                .opacity(Double(min(max((c - 0.6) / 0.3, 0), 1)))
                .allowsHitTesting(s > 0.5)
            pill(2, singleMenu, width: wA)
                .offset(x: place(0, wA))
                .opacity(Double(min(max((0.3 - c) / 0.25, 0), 1)))
                .allowsHitTesting(s <= 0.5)
            pill(1, codecMenu, width: wB)
                .offset(x: place(xB, wB))
                .opacity(Double(min(max((s - 0.7) / 0.3, 0), 1)))
                .allowsHitTesting(s > 0.5)
        }
        .frame(width: total, height: Self.h, alignment: .topLeading)
        .environment(\.layoutDirection, .leftToRight)   // positions are mirrored by hand above
    }

    private func pill<V: View>(_ id: Int, _ menu: V, width: CGFloat) -> some View {
        // the menu draws its own image before the text, so the arrows are drawn after it here
        HStack(spacing: 5) {
            menu.fixedSize()
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                .allowsHitTesting(false)
        }
        .environment(\.layoutDirection, dir)
        .fixedSize()
        .background(GeometryReader { g in Color.clear.preference(key: PillWidthKey.self, value: [id: g.size.width + 28]) })
        .frame(width: width, height: Self.h)
        .clipped()
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 13))
    }

    private var resolutionMenu: some View {
        Menu {
            Picker("", selection: $m.maxHeight) {
                Text(bestLabel).tag(0)
                Divider()
                ForEach(m.resolutionChoices, id: \.self) { Text(resLabel($0)).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label(m.maxHeight == 0 ? bestLabel : resLabel(m.maxHeight)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help(L("רזולוציה", "Resolution"))
    }

    private var codecMenu: some View {
        Menu {
            Picker("", selection: $m.codec) {
                ForEach(m.codecChoices, id: \.self) { c in
                    Text(m.codecLabel(c) + (c == m.originalCodec ? L(" (מקורי)", " (original)") : "")).tag(c)
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label(m.codecLabel(m.codec)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help(L("H.264 נפתח בכל תוכנה. VP9 ו-AV1 מגיעים עד 4K בלי המרה, אבל לא כל תוכנה פותחת אותם (QuickTime לא מנגן VP9).", "H.264 opens in every app. VP9 and AV1 go up to 4K without conversion, but not every app can open them (QuickTime can't play VP9)."))
    }

    @ViewBuilder private var singleMenu: some View { if m.singleKind == .subs { textMenu } else { audioMenu } }

    private var textMenu: some View {
        Menu {
            Picker("", selection: $m.textFormat) {
                ForEach(TextFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label(m.textFormat.title) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help(L("כתוביות עם זמנים, או תמלול נקי לקריאה", "Subtitles with times, or a clean transcript to read"))
    }

    private var audioMenu: some View {
        Menu {
            Picker("", selection: $m.audioFormat) {
                ForEach(AudioFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { label(m.audioFormat.title) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
    }

    private var bestLabel: String {
        if let h = m.info?.maxHeight { return L("הכי טוב (\(qualityLabel(h)))", "Best (\(qualityLabel(h)))") }
        return L("הכי טוב", "Best")
    }

    private func resLabel(_ h: Int) -> String {
        var s = heightLabel(h)
        if m.codec == .h264, let info = m.info, min(h, info.maxHeight ?? h) > info.maxH264 { s += L(" · המרה", " · converted") }
        return s
    }
}

/// A clip-time field: when you leave it (or press Enter) what you typed is written out as a time — 12 → 00:12.
struct ClockField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .focused($focused)
            .onSubmit(tidy)
            .onChange(of: focused) { _, now in if !now { tidy() } }
    }

    private func tidy() {
        if let t = parseTypedTime(text) { text = fieldTime(t) }
    }
}

struct RangeEditor: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($m.ranges) { $r in
                HStack(spacing: 10) {
                    Image(systemName: "scissors").foregroundStyle(Color.accentColor)
                    Text(L("מ-", "From"))
                    ClockField(placeholder: "00:00", text: $r.start).frame(width: 96)
                    Text(L("עד", "to"))
                    ClockField(placeholder: L("הסוף", "end"), text: $r.end).frame(width: 96)
                    if let problem = m.rangeProblem(r) {
                        Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    } else if let p = r.parsed {
                        Text(p.1.map { L("משך \(formatTime($0 - p.0))", "Length \(formatTime($0 - p.0))") } ?? L("עד סוף הסרטון", "to the end of the video"))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if m.ranges.count > 1 {
                        Button { m.ranges.removeAll { $0.id == r.id } } label: {
                            Image(systemName: "minus.circle.fill").font(.title3)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
                .textFieldStyle(.roundedBorder)
            }
            HStack {
                Button { m.ranges.append(TimeRange()) } label: { Label(L("קטע נוסף", "Another clip"), systemImage: "plus") }
                    .buttonStyle(.borderless)
                if let chapters = m.info?.chapters, !chapters.isEmpty {
                    Menu {
                        ForEach(chapters) { c in
                            Button("\(formatTime(c.start))  \(c.title)") { m.addChapter(c) }
                        }
                        Divider()
                        Button(L("כל \(chapters.count) הפרקים, קובץ לכל פרק", "All \(chapters.count) chapters, one file each")) {
                            m.addAllChapters()
                        }
                    } label: {
                        Label(L("בחר פרק", "Pick a chapter"), systemImage: "list.bullet")
                    }
                    .fixedSize()
                }
                Spacer()
                Text(m.kind == .video && m.codec != .h264
                     ? L("קטע נחתך במדויק, ולכן נשמר כ-H.264 ולא כ-\(m.codec.title)", "Clips are cut exactly, so they are saved as H.264 rather than \(m.codec.title)")
                     : L("אפשר לכתוב \u{2066}145 → 01:45\u{2069} · \u{2066}1:30\u{2069} · \u{2066}1:02:03\u{2069} · \u{2066}1m30s\u{2069}",
                         "You can type 145 → 01:45 · 1:30 · 1:02:03 · 1m30s"))
                    .font(.callout).foregroundStyle(.tertiary)
            }
        }
        .controlSize(.large)
        .card()
    }
}

struct EmptyState: View {
    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.14)).frame(width: 80, height: 80)
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 13) {
                Tip(symbol: "music.note.list",
                    title: L("כמה סרטונים בבת אחת", "Several videos at once"),
                    text: L("קישור לפלייליסט, שלם או רק מה שתבחר, או כמה קישורים בהדבקה אחת.",
                            "A playlist link, all of it or the videos you choose, or several links in one paste."))
                Tip(symbol: "scissors",
                    title: L("רק קטע", "Just a part"),
                    text: L("לפי זמנים או לפי פרק. קישור עם זמן מתחיל את הקטע משם.",
                            "By time or chapter. A link with a timestamp starts the clip there."))
                Tip(symbol: "dot.radiowaves.left.and.right",
                    title: L("שידורים חיים", "Live streams"),
                    text: L("מקליט מהרגע שלוחצים עד שעוצרים, והקובץ נשמר כשעוצרים.",
                            "Records from when you press Download until you stop, then saves the file."))
                Tip(symbol: "doc.on.clipboard",
                    title: L("בלי להדביק", "No pasting needed"),
                    text: L("העתקת קישור? הוא נכנס לבד כשחוזרים לאפליקציה.",
                            "Copied a link? It fills in by itself when you come back to the app."))
                Tip(symbol: "film",
                    title: L("קובץ מהמחשב", "A file on this computer"),
                    text: L("גרור סרטון לחלון כדי להמיר אותו, להקטין אותו לשליחה או להוציא ממנו MP3.",
                            "Drag a video onto the window to convert it, shrink it for sharing or take an MP3 out of it."))
                Tip(symbol: "lock.open",
                    title: L("סרטונים נעולים", "Locked videos"),
                    text: L("הגבלת גיל או חברי ערוץ: בהגדרות מתחברים דרך הדפדפן.",
                            "Age-restricted or members-only: sign in through your browser in Settings."))
            }
            .frame(maxWidth: 520)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Tip: View {
    let symbol: String
    let title: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.accentColor.opacity(0.14)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        .frame(height: 40)
    }
}

private final class SearchText: ObservableObject { @Published var text = ProcessInfo.processInfo.environment["YTD_SEARCH"] ?? "" }

/// A small search field, for a long list.
struct SearchField: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField(L("חיפוש", "Search"), text: $text).textFieldStyle(.plain)
                .onExitCommand { text = "" }
                .accessibilityLabel(L("חיפוש ברשימה", "Search the list"))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                    .buttonStyle(.borderless).foregroundStyle(.tertiary)
                    .help(L("נקה", "Clear"))
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 190, height: 28)
        .background(RoundedRectangle(cornerRadius: UI.control, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: UI.control, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

struct DownloadsList: View {
    @EnvironmentObject var m: AppModel
    @StateObject private var search = SearchText()

    /// From this many downloads on, the list has a search field.
    private static let long = 9
    private var query: String { m.jobs.count >= Self.long ? search.text.trimmed : "" }
    private var found: [Job] { query.isEmpty ? m.jobs : m.jobs.filter { matchesSearch(query, "\($0.info.title) \($0.info.uploader) \($0.subtitle)") } }

    var body: some View {
        Group {
            if m.jobs.isEmpty {
                EmptyState()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(L("הורדות", "Downloads")).font(.title3.weight(.semibold))
                            Text(query.isEmpty ? "\(m.jobs.count)" : "\u{2066}\(found.count) / \(m.jobs.count)\u{2069}")
                                .font(.callout.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: UI.badge, style: .continuous).fill(Color.primary.opacity(0.08)))
                            Spacer()
                            if m.jobs.count >= Self.long { SearchField(text: $search.text) }
                            if query.isEmpty, m.resumable.count > 1 {
                                Button(L("המשך הכול (\(m.resumable.count))", "Continue all (\(m.resumable.count))")) { m.retryAll() }
                                    .buttonStyle(.borderless)
                            }
                            if query.isEmpty, m.jobs.contains(where: { [.done, .failed, .cancelled].contains($0.state) }) {
                                Button(L("נקה רשימה", "Clear list")) { m.clearFinished() }.buttonStyle(.borderless)
                            }
                        }
                        .padding(.bottom, 2)
                        ForEach(found) { JobRow(job: $0) }
                        if !query.isEmpty, found.isEmpty {
                            Text(L("לא נמצאו הורדות", "No downloads found")).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

struct JobRow: View {
    @ObservedObject var job: Job
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Color.primary.opacity(0.06)
                if let t = job.info.thumbnail {
                    AsyncImage(url: t) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.clear }
                }
                if job.opts.kind != .video || job.info.thumbnail == nil {
                    let icon = job.opts.kind == .audio ? "music.note" : job.opts.kind == .subs ? "captions.bubble" : "film"
                    if job.info.thumbnail == nil { Image(systemName: icon).font(.title2).foregroundStyle(.secondary) }
                    else { Image(systemName: icon).font(.title2).foregroundStyle(.white).shadow(radius: 3) }
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: UI.small))

            VStack(alignment: .leading, spacing: 6) {
                Text(job.info.title).font(.headline).lineLimit(1)
                Text(job.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if job.isActive {
                    if let p = job.progress { ProgressView(value: p).tint(.accentColor) }
                    else { ProgressView().progressViewStyle(.linear) }
                }
                HStack(spacing: 5) {
                    statusIcon
                    Text(job.detail)
                        .foregroundStyle(job.state == .failed ? Color.red : (job.warning ? Color.orange : Color.secondary))
                        .lineLimit(3)
                }
                .font(.callout)
                if job.state == .failed, !job.errorLine.isEmpty, !job.detail.contains(job.errorLine.prefix(40)) {
                    Text(job.errorLine)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                        .help(job.errorLine)
                }
            }
            Spacer(minLength: 8)
            actions
        }
        .card(padding: 12)
        .overlay(RoundedRectangle(cornerRadius: UI.card)
            .stroke(job.hovering ? Color.accentColor.opacity(0.35) : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onHover { job.hovering = $0 }
        .onTapGesture(count: 2) { m.openFile(job) }
        .onDrag {      // drag a finished file into DaVinci, Finder or any app
            guard job.state == .done, let o = job.output, FileManager.default.fileExists(atPath: o),
                  let p = NSItemProvider(contentsOf: URL(fileURLWithPath: o)) else { return NSItemProvider() }
            return p
        }
        .contextMenu {
            if job.state == .done {
                Button(L("פתח", "Open")) { m.openFile(job) }
                Button(L("הצג ב-Finder", "Show in Finder")) { m.reveal(job) }
            }
            if job.source == nil { Button(L("העתק קישור", "Copy link")) { m.copy(job.info.url) } }
            Button(L("העתק את יומן ההורדה", "Copy the download log")) { m.copyDetails(job) }
            Divider()
            Button(L("הסר מהרשימה", "Remove from list")) { m.remove(job) }
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch job.state {
        case .done where job.fileMissing: Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
        case .done where job.warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        default: EmptyView()
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch job.state {
            case .queued, .running, .processing:
                if job.info.isLive && job.isActive {
                    Button { m.cancel(job) } label: { Image(systemName: "stop.circle.fill") }
                        .help(L("עצור ושמור את מה שהוקלט", "Stop and keep what was recorded"))
                } else {
                    Button { m.cancel(job) } label: { Image(systemName: "xmark.circle.fill") }.help(L("בטל", "Cancel"))
                }
            case .done:
                if job.alreadyExisted {
                    Button { m.retry(job, overwrite: true) } label: { Image(systemName: "arrow.down.circle.fill") }
                        .help(L("הורד שוב והחלף את הקובץ הקיים", "Download again and replace the existing file"))
                }
                Button { m.openFile(job) } label: { Image(systemName: "play.circle.fill") }.help(L("פתח", "Open"))
                Button { m.reveal(job) } label: { Image(systemName: "folder.circle.fill") }.help(L("הצג ב-Finder", "Show in Finder"))
            case .failed where job.needsCookies:
                Menu {
                    ForEach(m.cachedInstalledBrowsers, id: \.id) { b in Button(b.name) { m.retry(job, browser: b.id) } }
                } label: { Text(L("נסה עם החשבון מ…", "Retry with account from…")) }
                .fixedSize()
                Button { m.report = ReportTarget(job: job) } label: { Image(systemName: "exclamationmark.bubble.fill") }
                    .help(L("דווח על התקלה…", "Report the problem…"))
                Button { m.retry(job) } label: { Image(systemName: "arrow.clockwise.circle.fill") }.help(L("נסה שוב", "Try again"))
            case .failed where job.needsFolder:
                Button(L("בחר תיקייה", "Choose folder")) { m.chooseFolder(for: job) }
                .buttonStyle(.bordered)
                .font(.body)
                Button { m.report = ReportTarget(job: job) } label: { Image(systemName: "exclamationmark.bubble.fill") }
                    .help(L("דווח על התקלה…", "Report the problem…"))
            case .failed:
                Button { m.report = ReportTarget(job: job) } label: { Image(systemName: "exclamationmark.bubble.fill") }
                    .help(L("דווח על התקלה…", "Report the problem…"))
                Button { m.retry(job) } label: { Image(systemName: "arrow.clockwise.circle.fill") }.help(L("נסה שוב", "Try again"))
            case .cancelled:
                Button { m.retry(job) } label: { Image(systemName: "arrow.clockwise.circle.fill") }
                    .help(job.restored ? L("המשך", "Continue") : L("נסה שוב", "Try again"))
            }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 26))
        .foregroundStyle(.secondary)
    }
}

struct FooterBar: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 14) {
            Button { m.openOutputFolder() } label: {
                Label((m.outputDir as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
            }
            .help(L("פתח את תיקיית ההורדות", "Open the downloads folder"))
            if m.updating {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L("מעדכן את yt-dlp…", "Updating yt-dlp…"))
                }
            }
            Spacer()
            switch m.appUpdate {
            case .available(let v):
                Button { m.installAppUpdate() } label: {
                    Label(L("גרסה \(v) זמינה · עדכן", "Version \(v) is out · Update"), systemImage: "arrow.down.circle.fill")
                }
                .foregroundStyle(Color.accentColor)
                .help(m.canSelfUpdate ? L("מעדכן ופותח את האפליקציה מחדש", "Updates and reopens the app")
                                      : L("פותח את דף הפרויקט", "Opens the project page"))
                if !m.previewNotes.isEmpty && m.whatsNewMode == nil {
                    Button(L("מה חדש?", "What's new?")) { m.showPreview() }
                        .help(L("מה תקבל בעדכון, לפני שמעדכנים", "What the update brings, before you update"))
                }
            case .installing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(m.hasActive ? L("YTD יתעדכן כשההורדות יסתיימו", "YTD will update when downloads finish")
                                     : L("מעדכן את YTD…", "Updating YTD…"))
                }
            default:
                EmptyView()
            }
            SettingsLink { Label(L("הגדרות", "Settings"), systemImage: "gearshape") }.help(L("הגדרות (⌘,)", "Settings (⌘,)"))
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.04))
    }
}
