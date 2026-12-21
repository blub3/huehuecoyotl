import SwiftUI

struct PlaybackChapter: Identifiable, Equatable {
    let id: Int
    let title: String
    let start: Double

    var displayTitle: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "Chapter \(id + 1)") : name
    }

    var displayTime: String {
        guard start < Double(Int64.max) else { return "–:––" }
        return Duration.seconds(start).formatted(.time(pattern: start >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func current(in chapters: [Self], at position: Double) -> Int? {
        chapters.last(where: { $0.start <= position })?.id
    }

    static func previous(in chapters: [Self], current: Int?, at position: Double) -> Self? {
        guard let index = chapters.firstIndex(where: { $0.id == current }) else { return nil }
        // Linux follows mpv's five-second threshold for restarting the current chapter.
        return position - chapters[index].start > 5 ? chapters[index] : chapters[max(0, index - 1)]
    }

    static func next(in chapters: [Self], current: Int?) -> Self? {
        let index = (chapters.firstIndex { $0.id == current } ?? -1) + 1
        return chapters.indices.contains(index) ? chapters[index] : nil
    }
}

struct ChapterControls: View {
    let chapters: [PlaybackChapter]
    let current: Int?
    let position: Double
    let jump: (PlaybackChapter) -> Void

    var body: some View {
        HStack(spacing: 8) {
            step(PlaybackChapter.previous(in: chapters, current: current, at: position),
                 title: "Previous Chapter", symbol: "backward.end.fill", key: .pageUp)
            Menu {
                ForEach(chapters) { chapter in
                    Button {
                        jump(chapter)
                    } label: {
                        let label = "\(chapter.displayTitle) · \(chapter.displayTime)"
                        if chapter.id == current {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                Label("Chapters", systemImage: "list.bullet.indent").labelStyle(.iconOnly)
            }
            .help("Chapters")
            .menuIndicator(.hidden)
            step(PlaybackChapter.next(in: chapters, current: current),
                 title: "Next Chapter", symbol: "forward.end.fill", key: .pageDown)
        }
        .buttonStyle(.borderless)
    }

    private func step(_ chapter: PlaybackChapter?, title: LocalizedStringKey,
                      symbol: String, key: KeyEquivalent) -> some View {
        Button {
            if let chapter { jump(chapter) }
        } label: {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        }
        .help(Text(title))
        .keyboardShortcut(key, modifiers: [])
        .disabled(chapter == nil)
    }
}
