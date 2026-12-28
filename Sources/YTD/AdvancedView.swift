// Advanced sheet: yt-dlp parameters catalog & command line, visual format picker, and ffmpeg post-processing.

import SwiftUI

private let envAdvCompact = ProcessInfo.processInfo.environment["YTD_ADVCOMPACT"] != nil

struct AdvancedView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $m.advTab) {
                Text("yt-dlp").tag(0)
                Text("ffmpeg").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
            .padding(.vertical, 14)
            Divider()
            ScrollView {
                Group {
                    if m.advTab == 0 { YtdlpPane() } else { FFmpegPane() }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button(L("אפס הכול", "Reset all")) { m.resetAdvanced() }
                    .disabled(m.advancedCount == 0)
                Spacer()
                Button(L("סיום", "Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 700, height: 660)
        .environment(\.layoutDirection, m.isRTL ? .rightToLeft : .leftToRight)
    }
}

/// Monospaced, always left-to-right: commands read wrong when mirrored.
struct CodeText: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: UI.small).fill(Color.primary.opacity(0.06)))
            .environment(\.layoutDirection, .leftToRight)
    }
}

struct YtdlpPane: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(L("הפרמטרים האלה נוספים לכל הורדה, מעל מה שנבחר במסך הראשי.",
                   "These parameters are added to every download, on top of what's chosen on the main screen."))
                .foregroundStyle(.secondary)

            ForEach(envAdvCompact ? [] : Array(advSections.indices), id: \.self) { s in
                VStack(alignment: .leading, spacing: 14) {
                    Text(L(advSections[s].0, advSections[s].1)).font(.headline)
                    ForEach(ytdlpCatalog.filter { $0.section == s }) { AdvRow(o: $0) }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L("פרמטרים נוספים", "More parameters")).font(.headline)
                Text(L("כל פרמטר של yt-dlp, או פקודה שלמה שהעתקת. קישור שבתוך הפקודה עובר לשורת הקישור.",
                       "Any yt-dlp parameter, or a whole command you copied. A link inside the command moves to the link field."))
                    .font(.callout).foregroundStyle(.secondary)
                TextField("--embed-metadata --limit-rate 5M", text: $m.advText, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(2...6)
                    .textFieldStyle(.roundedBorder)
                    .environment(\.layoutDirection, .leftToRight)
                CommandHistory(list: m.ytdlpHistory, ffmpeg: false)
                Link(L("כל הפרמטרים של yt-dlp ↗", "All yt-dlp parameters ↗"),
                     destination: URL(string: "https://github.com/yt-dlp/yt-dlp#usage-and-options")!)
                    .font(.callout)
            }

            let x = m.ytdlpExtra
            if !x.removed.isEmpty {
                Label(L("הושמטו כי האפליקציה מנהלת אותם בעצמה: \u{2066}\(x.removed.joined(separator: " "))\u{2069}",
                        "Left out because the app handles them itself: \(x.removed.joined(separator: " "))"),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if !x.args.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("מה שיתווסף לפקודה", "Added to the command")).font(.headline)
                    CodeText(text: "yt-dlp … " + shellJoin(x.args))
                }
            }
        }
    }
}

struct AdvRow: View {
    let o: AdvOption
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(o.title).fontWeight(.medium)
                Text(o.help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(o.flags).font(.caption.monospaced()).foregroundStyle(.tertiary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Spacer(minLength: 12)
            control
        }
    }

    @ViewBuilder private var control: some View {
        switch o.kind {
        case .toggle:
            Toggle("", isOn: m.advBool(o.id)).toggleStyle(.switch).labelsHidden()
        case .text(let placeholder):
            HStack(spacing: 8) {
                if o.id == "format", let rows = m.info?.formatRows, !rows.isEmpty {
                    Button(L("בחר מהסרטון…", "Choose…")) { m.showFormats = true }
                        .popover(isPresented: $m.showFormats) {
                            FormatPicker(rows: rows, value: m.advString("format"))
                                .environment(\.layoutDirection, .leftToRight)
                        }
                }
                TextField(placeholder, text: m.advString(o.id))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 170)
                    .environment(\.layoutDirection, .leftToRight)
            }
        case .choice(let options):
            Picker("", selection: m.advString(o.id)) {
                Text(L("רגיל", "Default")).tag("")
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(width: 120)
        }
    }
}

/// The video's real formats; click a video row and an audio row (or one row that has both).
struct FormatPicker: View {
    let rows: [FormatRow]
    @Binding var value: String

    private var chosen: Set<String> { Set(value.split(separator: "+").map(String.init)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("לחץ על שורת וידאו ועל שורת אודיו. הן יתחברו לקובץ אחד.",
                   "Click a video row and an audio row. They'll be joined into one file."))
                .font(.callout).foregroundStyle(.secondary).padding(12)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 0) {
                    GridRow {
                        ForEach(["ID", "", L("רזולוציה", "Resolution"), "FPS", L("וידאו", "Video"), L("אודיו", "Audio"),
                                 "kbps", L("גודל", "Size"), ""], id: \.self) { Text($0).font(.caption.weight(.semibold)) }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    ForEach(rows.reversed()) { r in
                        GridRow {
                            Text(r.id).fontWeight(.semibold)
                            Text(r.ext)
                            Text(r.res)
                            Text(r.fps.map(String.init) ?? "")
                            Text(r.vcodec)
                            Text(r.acodec)
                            Text(r.kbps.map(String.init) ?? "")
                            Text(r.size.map { fileSize($0) } ?? "")
                            Text(r.note).foregroundStyle(.secondary)
                        }
                        .font(.system(.callout, design: .monospaced))
                        .padding(.vertical, 5)
                        .background(chosen.contains(r.id) ? Color.accentColor.opacity(0.22) : Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { pick(r) }
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .frame(width: 720, height: 420)
    }

    private func pick(_ r: FormatRow) {
        if r.kind == .both { value = chosen.contains(r.id) ? "" : r.id; return }
        let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var video = value.split(separator: "+").map(String.init).first { byId[$0]?.kind == .video }
        var audio = value.split(separator: "+").map(String.init).first { byId[$0]?.kind == .audio }
        if r.kind == .video { video = video == r.id ? nil : r.id } else { audio = audio == r.id ? nil : r.id }
        value = [video, audio].compactMap { $0 }.joined(separator: "+")
    }
}

struct FFmpegPane: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("כשההורדה מסתיימת, ffmpeg מעבד את הקובץ ושומר אותו כקובץ חדש לידו.",
                   "When the download finishes, ffmpeg processes the file and saves the result as a new file next to it."))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                RecipeCard(title: L("בלי עיבוד", "No processing"), help: L("הקובץ נשמר כמו שירד.", "The file is kept as downloaded."),
                           selected: m.ffRecipe.isEmpty) { m.ffRecipe = "" }
                ForEach(ffRecipes.filter { !$0.fileOnly && $0.make(m.kind, m.audioFormat) != nil && !envAdvCompact }) { r in
                    RecipeCard(title: r.title, help: r.help, selected: m.ffRecipe == r.id) { m.ffRecipe = r.id }
                    if r.id == "small", m.ffRecipe == "small" { SizeField().padding(.leading, 40).frame(maxWidth: .infinity, alignment: .leading) }
                }
                RecipeCard(title: L("פקודה משלך", "Your own command"),
                           help: L("כל מה ש-ffmpeg יודע לעשות: פילטרים, קודקים, חיתוך, מיפוי ערוצים.",
                                   "Anything ffmpeg can do: filters, codecs, trimming, stream mapping."),
                           selected: m.ffRecipe == "custom") { m.ffRecipe = "custom" }
            }

            if m.ffRecipe == "custom" {
                CustomCommand()
            }

            if !m.ffRecipe.isEmpty {
                Toggle(L("שמור גם את הקובץ המקורי", "Also keep the original file"), isOn: $m.ffKeep)
                if let step = m.ffStep, let args = args(step) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("הפקודה שתרוץ", "The command that will run")).font(.headline)
                        CodeText(text: "ffmpeg -i 'video.mp4' \(shellJoin(args)) 'video [\(step.tag)].\(step.ext.isEmpty ? "mp4" : step.ext)'")
                    }
                } else if m.ffRecipe == "custom" {
                    Text(L("כתוב פרמטרים כדי להפעיל.", "Type some parameters to turn this on.")).foregroundStyle(.secondary)
                } else if m.ffStep?.sizeMB != nil, m.info?.duration != nil {
                    TooLong()
                }
            }
        }
    }

    /// The "small" recipe depends on the length: its command is shown once a video is there.
    private func args(_ step: FFStep) -> [String]? {
        guard let mb = step.sizeMB else { return step.args }
        return m.info?.duration.flatMap { sizePlan(mb, $0) }.map { smallArgs($0) }
    }
}

/// Your own ffmpeg parameters and the new file's type.
struct CustomCommand: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("הפרמטרים שבין הקובץ שירד לקובץ החדש. אפשר גם להדביק פקודה שלמה: הקלט והפלט יוחלפו לבד.",
                   "The parameters between the downloaded file and the new one. You can also paste a whole command: its input and output are replaced automatically."))
                .font(.callout).foregroundStyle(.secondary)
            TextField("-vf hflip -c:v h264_videotoolbox -q:v 60 -c:a copy", text: $m.ffCustom, axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .environment(\.layoutDirection, .leftToRight)
            CommandHistory(list: m.ffHistory, ffmpeg: true)
            HStack(spacing: 10) {
                Text(L("סוג הקובץ החדש", "New file type"))
                TextField(L("כמו המקור", "Same as source"), text: $m.ffExt)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .environment(\.layoutDirection, .leftToRight)
                Spacer()
                Link(L("התיעוד של ffmpeg ↗", "ffmpeg documentation ↗"),
                     destination: URL(string: "https://ffmpeg.org/ffmpeg.html")!)
            }
            .font(.callout)
        }
    }
}

/// Recent and pinned commands under a command field: click to use, pin to keep on top, x to forget.
struct CommandHistory: View {
    let list: [SavedCommand]
    let ffmpeg: Bool
    @EnvironmentObject var m: AppModel

    var body: some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("פקודות אחרונות", "Recent commands")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(m.sortedCommands(list)) { c in
                    HStack(spacing: 8) {
                        Button { m.useCommand(c, ffmpeg: ffmpeg) } label: {
                            HStack(spacing: 6) {
                                Text(c.text).lineLimit(1).truncationMode(.middle)
                                if !c.ext.isEmpty { Text("→ .\(c.ext)").foregroundStyle(.secondary) }
                                Spacer(minLength: 0)
                            }
                            .font(.system(.callout, design: .monospaced))
                            .environment(\.layoutDirection, .leftToRight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("השתמש בפקודה הזו", "Use this command"))
                        Button { m.togglePin(c, ffmpeg: ffmpeg) } label: { Image(systemName: c.pinned ? "pin.fill" : "pin") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(c.pinned ? Color.accentColor : .secondary)
                            .help(c.pinned ? L("בטל הצמדה", "Unpin") : L("הצמד למעלה", "Pin to the top"))
                        Button { m.forget(c, ffmpeg: ffmpeg) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help(L("מחק מההיסטוריה", "Remove from history"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: UI.small).fill(Color.primary.opacity(c.pinned ? 0.07 : 0.035)))
                }
            }
        }
    }
}

struct RecipeCard: View {
    let title: String
    let help: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: UI.card).fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
