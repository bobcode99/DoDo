import SwiftUI

struct ChapterListView: View {
    let chapters: [EpisodeChapter]
    let current: EpisodeChapter?
    let onSelect: (EpisodeChapter) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text("Chapters")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 20)
                .padding(.bottom, 12)

            ScrollViewReader { proxy in
                List(chapters) { chapter in
                    let isCurrent = chapter == current
                    Button {
                        onSelect(chapter)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(verbatim: chapter.title)
                                .fontWeight(isCurrent ? .semibold : .regular)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if isCurrent {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.footnote)
                                    .accessibilityHidden(true)
                            }
                            Text(Formatters.formatPlaybackTime(chapter.start))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                }
                .listStyle(.plain)
                .onAppear {
                    if let current { proxy.scrollTo(current.id, anchor: .center) }
                }
            }
        }
        // The popover inherits the small grey style of the button that opens it.
        .font(.body)
        .foregroundStyle(.primary)
        // A popover sizes to its content, and a list has no size of its own.
        .frame(minWidth: 340, minHeight: 380)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
