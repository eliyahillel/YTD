// Choosing videos from a playlist, a problem report, and what to do with files from this Mac.

import SwiftUI
import AppKit

extension AppModel {
    /// "24 videos", or "5 of 24 videos" once some were left out.
    var playlistCount: String {
        let n = playlist?.entries.count ?? 0, k = chosen.count
        return k < n ? L("\(k) מתוך \(n) סרטונים", "\(k) of \(n) videos") : L("\(n) סרטונים", "\(n) videos")
    }
}

struct ChooseVideosButton: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Button { m.showPicker = true } label: { Label(L("בחירת סרטונים…", "Choose videos…"), systemImage: "checklist") }.controlSize(.large)
    }
}

// MARK: - Choosing from a playlist

private final class Picked: ObservableObject {
    @Published var links: Set<String>
    @Published var query = "" { didSet { last = nil } }
    var last: Int?
    init(_ links: Set<String>) { self.links = links }
}

/// The playlist's videos with a check next to each. Shift + click marks everything between two clicks.
struct PlaylistPicker: View {
    let pl: PlaylistInfo
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var picked: Picked

    init(pl: PlaylistInfo, skipped: Set<String>) {
        self.pl = pl
        _picked = StateObject(wrappedValue: Picked(Set(pl.entries.map(\.url)).subtracting(skipped)))
    }

    private var shown: [(index: Int, video: VideoInfo)] {
        let all = pl.entries.enumerated().map { (index: $0.offset + 1, video: $0.element) }
        return picked.query.trimmed.isEmpty ? all : all.filter { matchesSearch(picked.query, $0.video.title + " " + $0.video.uploader) }
    }

    var body: some View {
        let shown = shown, all = shown.allSatisfy { picked.links.contains($0.video.url) }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pl.title).font(.headline).lineLimit(1)
                    Text(L("נבחרו \(picked.links.count) מתוך \(pl.entries.count)", "\(picked.links.count) of \(pl.entries.count) chosen")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if pl.entries.count > 15 { SearchField(text: $picked.query) }
                Button(all ? L("נקה הכול", "Clear all") : L("סמן הכול", "Select all")) {
                    if all { picked.links.subtract(shown.map(\.video.url)) } else { picked.links.formUnion(shown.map(\.video.url)) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(shown.enumerated()), id: \.element.video.url) { at, row in
                        Button { click(at, shown) } label: { line(row.index, row.video) }.buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
            Divider()
            HStack {
                Button(L("ביטול", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("סיום", "Done")) { m.choose(picked.links); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(picked.links.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 640, height: 600)
        .environment(\.layoutDirection, m.isRTL ? .rightToLeft : .leftToRight)
    }

    private func click(_ at: Int, _ shown: [(index: Int, video: VideoInfo)]) {
        let on = !picked.links.contains(shown[at].video.url)
        let from = NSEvent.modifierFlags.contains(.shift) ? picked.last ?? at : at
        let links = shown[min(from, at)...max(from, at)].map(\.video.url)
        if on { picked.links.formUnion(links) } else { picked.links.subtract(links) }
        picked.last = at
    }

    private func line(_ index: Int, _ v: VideoInfo) -> some View {
        let on = picked.links.contains(v.url)
        return HStack(spacing: 10) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 17)).foregroundStyle(on ? Color.accentColor : Color.secondary.opacity(0.6))
            Text("\(index)").monospacedDigit().foregroundStyle(.tertiary).frame(width: 34)
            AsyncImage(url: v.thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.primary.opacity(0.06) }
                .frame(width: 80, height: 45)
                .clipShape(RoundedRectangle(cornerRadius: UI.badge))
                .opacity(on ? 1 : 0.55)
            Text(v.title).lineLimit(1).foregroundStyle(on ? .primary : .secondary)
            Spacer(minLength: 8)
            if let d = v.duration { Text(formatTime(d)).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - A problem report

private final class Draft: ObservableObject {
    @Published var what = ""
    @Published var text: String
    @Published var copied = false
    init(_ text: String) { self.text = text }
    var whole: String { (what.trimmed.isEmpty ? "" : what.trimmed + "\n\n") + "```\n" + text.trimmed + "\n```" }
}

/// Everything that would be sent, to read and change first. GitHub's page opens with it, and it is sent from there.
struct ReportView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft: Draft

    init(text: String) { _draft = StateObject(wrappedValue: Draft(text)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("דיווח על תקלה", "Report a problem")).font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                Text(L("מה קרה?", "What happened?")).font(.headline)
                TextField("", text: $draft.what, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(L("מה שיצורף", "What's attached")).font(.headline)
                Text(L("אפשר לערוך ולמחוק. התיקייה האישית, כתובות מייל וסיסמאות כבר הוסרו.", "You can edit or delete anything. Your home folder, email addresses and passwords are already removed."))
                    .font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $draft.text)
                    .font(.system(size: 11, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: UI.small).fill(Color.primary.opacity(0.05)))
                    .environment(\.layoutDirection, .leftToRight)
            }
            Text(L("הדיווח ייפתח מוכן באתר GitHub, ונשלח רק כשתלחץ שם על Create. הוא גלוי לכולם, ודורש חשבון GitHub.", "The report opens ready-made on GitHub and is sent only when you press Create there. It is public, and needs a GitHub account."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button { m.copy(draft.whole); draft.copied = true } label: {
                    Label(draft.copied ? L("הועתק", "Copied") : L("העתק", "Copy"), systemImage: draft.copied ? "checkmark" : "doc.on.doc")
                }
                Spacer()
                Button(L("ביטול", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("המשך ל-GitHub", "Continue on GitHub")) { m.sendReport(draft.whole); dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.large)
        .padding(22)
        .frame(width: 600, height: 560)
        .environment(\.layoutDirection, m.isRTL ? .rightToLeft : .leftToRight)
    }
}

// MARK: - Files from this Mac

/// Puts its views in lines, like words.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [[(Int, CGSize)]] {
        var out: [[(Int, CGSize)]] = [[]], x: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { out.append([]); x = 0 }
            out[out.count - 1].append((i, s))
            x += s.width + spacing
        }
        return out
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600, l = lines(width, subviews)
        return CGSize(width: width, height: l.reduce(0) { $0 + ($1.map(\.1.height).max() ?? 0) } + spacing * CGFloat(max(0, l.count - 1)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            var x = bounds.minX
            for (i, s) in line { subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s)); x += s.width + spacing }
            y += (line.map(\.1.height).max() ?? 0) + spacing
        }
    }
}

/// "Up to … MB", for the "small" recipe.
struct SizeField: View {
    @EnvironmentObject var m: AppModel
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text(L("עד", "Up to"))
            TextField("", text: $m.ffSize)
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.center).frame(width: 64)
                .environment(\.layoutDirection, .leftToRight)
                .focused($focused)
                .onChange(of: focused) { _, now in if !now { m.ffSize = sizeText(sizeLimit(m.ffSize)) } }
                .accessibilityLabel(L("הגודל המרבי במגה-בייט", "The largest size in megabytes"))
            Text(L("מ״ב", "MB"))
        }
        .fixedSize()
    }
}

/// Files dropped on the window: what they are, and what to do with them.
struct FilesSection: View {
    @EnvironmentObject var m: AppModel
    private static let icons = ["mp4": "film", "mp3": "music.note", "prores": "movieclapper", "hevc": "archivebox", "small": "paperplane", "vertical": "rectangle.portrait",
                                "loudnorm": "waveform", "fps30": "speedometer", "mute": "speaker.slash", "gif": "photo.stack", "custom": "terminal"]

    var body: some View {
        if let f = m.files.first {
            let id = m.fileRecipe, recipe = ffRecipes.first { $0.id == id }, longest = m.files.compactMap(\.duration).max() ?? 0
            HStack(spacing: 12) {
                Image(systemName: f.hasVideo ? "film" : "waveform").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.files.count > 1 ? L("\(m.files.count) קבצים", "\(m.files.count) files") : f.name).font(.headline).lineLimit(1)
                    Text(m.files.count > 1 ? m.files.map(\.name).joined(separator: " · ") : [f.duration.map(formatTime), fileSize(f.size)].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { m.files = [] } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).foregroundStyle(.secondary).help(L("סגור", "Close"))
            }
            .card()
            FlowLayout {
                ForEach(m.fileRecipes, id: \.self) { r in
                    Toggle(isOn: Binding(get: { id == r }, set: { _ in m.chosenFileRecipe = r })) {
                        Label(ffRecipes.first { $0.id == r }?.title ?? L("פקודה משלך", "Your own command"), systemImage: Self.icons[r] ?? "gearshape")
                    }
                }
            }
            .toggleStyle(ChipToggleStyle())
            if id == "custom" { CustomCommand() } else {
                HStack(spacing: 16) {
                    Text(recipe?.help ?? "").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if id == "small" { SizeField() }
                }
            }
            if id == "small", longest > 0, sizePlan(sizeLimit(m.ffSize), longest) == nil { TooLong() }
            Text(L("הקובץ המקורי לא משתנה. החדש נשמר לידו.", "The original file isn't changed. The new one is saved next to it.")).font(.callout).foregroundStyle(.tertiary)
        }
    }
}

struct TooLong: View {
    var body: some View {
        Label(L("הסרטון ארוך מדי בשביל הגודל הזה.", "The video is too long for this size."), systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
    }
}
