import SwiftUI

/// The chapter playing at `time`, between the scrubber's two clocks. Opens the
/// list of chapters: a sheet on iPhone, a popover where there is room for one.
struct PlayerChapterButton: View {
    let chapters: [EpisodeChapter]
    let time: TimeInterval
    let onSelect: (EpisodeChapter) -> Void

    @State private var isShowingList = false

    var body: some View {
        let current = chapters.chapter(at: time)
        Button {
            isShowingList = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "list.bullet.indent")
                    .accessibilityHidden(true)
                // Before the first chapter starts there is no title to show.
                if let current {
                    Text(verbatim: current.title)
                } else {
                    Text("Chapters")
                }
            }
            .lineLimit(1)
            // The label is one caption line; this gives it a finger-sized
            // target without moving the transport row down.
            .padding(.vertical, 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -14)
        .accessibilityLabel(current.map { Text("Chapter: \($0.title)") } ?? Text("Chapters"))
        .accessibilityHint("Shows all chapters")
        .popover(isPresented: $isShowingList) {
            ChapterListView(chapters: chapters, current: current) { chapter in
                isShowingList = false
                onSelect(chapter)
            }
        }
    }
}
