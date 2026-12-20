import SwiftUI
import Openhongguo

struct EpisodePicker: View {
    let episodes: [Episode]
    let current: Episode?
    var progress: ProgressRecord? = nil
    let select: (Episode) -> Void
    private let columns = 5
    @Environment(\.colorScheme) private var scheme
    @ViewState private var position = ScrollPosition(idType: Int.self)

    private var accent: Color {
        scheme == .dark ? Color(red: 1, green: 0.56, blue: 0.58) : Color(red: 0.73, green: 0.11, blue: 0.19)
    }

    private var currentRow: Int? {
        currentIndex.map { $0 / columns }
    }

    private var currentIndex: Int? {
        guard let current else { return nil }
        return episodes.firstIndex(where: { $0.id == current.id })
    }

    var body: some View {
        VStack(spacing: 10) {
            if let current, let row = currentRow {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(.easeOut(duration: 0.22)) { position.scrollTo(id: row, anchor: .center) }
                    } label: {
                        Label("定位到 \(current.number) 集", systemImage: "scope")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
                            .padding(.horizontal, 10).frame(height: 28).background(accent.opacity(0.12), in: Capsule())
                    }.buttonStyle(HoverStyle()).help("回到当前播放的第 \(current.number) 集")
                }
            }
            if episodes.count > 100 {
                episodeRanges
            }
            ScrollView {
                // Scroll to whole rows, including rows whose buttons are still offscreen.
                LazyVStack(spacing: 9) {
                    ForEach(0..<((episodes.count + columns - 1) / columns), id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(0..<columns, id: \.self) { column in
                                let index = row * columns + column
                                if index < episodes.count { cell(episodes[index]) }
                                else { Color.clear.frame(height: 38) }
                            }
                        }
                    }
                }.scrollTargetLayout().padding(.trailing, 5)
            }
            .scrollPosition($position)
            .onChange(of: current?.id, initial: true) {
                if let row = currentRow { position.scrollTo(id: row, anchor: .center) }
            }
        }
    }

    @ViewBuilder private var episodeRanges: some View {
        let rangeSize = 50
        let spacing: CGFloat = 6
        let height: CGFloat = 26
        let rangeColumns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3)
        let maxRows = 3
        let starts = Array(stride(from: 0, to: episodes.count, by: rangeSize))
        let activeStart = currentIndex.map { $0 / rangeSize * rangeSize }
        let buttons = ForEach(starts, id: \.self) { start in
            let end = min(start + rangeSize, episodes.count)
            let active = activeStart == start
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    position.scrollTo(id: start / columns, anchor: .top)
                }
            } label: {
                Text("\(episodes[start].number)–\(episodes[end - 1].number)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(active ? Color.white : .primary)
                    .padding(.horizontal, 9).frame(maxWidth: .infinity).frame(height: height)
                    .background(active ? Color(red: 0.83, green: 0.16, blue: 0.25)
                                       : Color.primary.opacity(scheme == .dark ? 0.1 : 0.06),
                                in: Capsule())
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoverStyle())
            .help("跳转到第 \(episodes[start].number)–\(episodes[end - 1].number) 集")
            .accessibilityAddTraits(active ? .isSelected : [])
        }
        let grid = LazyVGrid(columns: rangeColumns, spacing: spacing) { buttons }
        if starts.count <= rangeColumns.count * maxRows {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: spacing) { buttons }.fixedSize(horizontal: true, vertical: false)
                grid
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Keep room for the episode list when there are many ranges.
            ScrollViewReader { proxy in
                ScrollView { grid }
                    .frame(height: CGFloat(maxRows) * (height + spacing) - spacing)
                    .onChange(of: activeStart, initial: true) {
                        if let activeStart { proxy.scrollTo(activeStart, anchor: .center) }
                    }
            }
        }
    }

    private func cell(_ episode: Episode) -> some View {
        let selected = current?.id == episode.id
        let completed = progress?.completedEpisodes.contains(episode.number) ?? false
        let inProgress = progress?.episode == episode.number && !completed
        let furthest = !selected && !completed && progress?.furthestEpisode == episode.number
        let fill = selected ? Color(red: 0.83, green: 0.16, blue: 0.25) : Color.primary.opacity(scheme == .dark ? 0.11 : 0.06)
        return Button { select(episode) } label: {
            ZStack {
                Text(String(episode.number)).font(.system(size: 15, weight: selected ? .bold : .medium)).monospacedDigit()
                if completed && !selected {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 10))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(4)
                } else if furthest {
                    Circle().fill(accent).frame(width: 4, height: 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(5)
                }
                if inProgress, let fraction = progressFraction(for: episode) {
                    GeometryReader { proxy in
                        Capsule().fill(selected ? Color.white : accent).frame(width: proxy.size.width * fraction, height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }.padding(.horizontal, 5).padding(.bottom, 3)
                }
            }
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(selected ? Color.white : .primary)
                .background(fill, in: RoundedRectangle(cornerRadius: 8))
                .opacity(episode.playable ? 1 : 0.5)
        }.buttonStyle(HoverStyle()).disabled(!episode.playable)
            .help(episodeHelp(episode, completed: completed, inProgress: inProgress, furthest: furthest))
            .accessibilityValue(episodeAccessibilityValue(completed: completed, inProgress: inProgress, furthest: furthest))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func progressFraction(for episode: Episode) -> Double? {
        guard let progress, progress.episode == episode.number, progress.seconds > 0, progress.duration > 0 else { return nil }
        return min(1, max(0, progress.seconds / progress.duration))
    }

    private func episodeHelp(_ episode: Episode, completed: Bool, inProgress: Bool, furthest: Bool) -> String {
        if completed { return "第 \(episode.number) 集 · 已看完" }
        if inProgress, let progress {
            return "第 \(episode.number) 集 · 看到 \(time(progress.seconds))"
        }
        if furthest { return "第 \(episode.number) 集 · 最远看到" }
        return "第 \(episode.number) 集"
    }

    private func episodeAccessibilityValue(completed: Bool, inProgress: Bool, furthest: Bool) -> String {
        if completed { return "已看完" }
        if inProgress, let progress { return "看到 \(Int(progress.seconds)) 秒" }
        if furthest { return "最远看到" }
        return "未观看"
    }

    private func time(_ seconds: Double) -> String {
        String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

struct EpisodeMenu: View {
    let episodes: [Episode]
    let current: Episode?
    var progress: ProgressRecord? = nil
    let select: (Episode) -> Void
    @Binding var presented: Bool

    var body: some View {
        Button { presented.toggle() } label: {
            Label("选集", systemImage: "square.grid.2x2").font(.system(size: 13, weight: .semibold))
                .fixedSize().frame(height: 26).contentShape(Rectangle())
        }.buttonStyle(HoverStyle()).help("打开选集列表")
        .popover(isPresented: $presented, arrowEdge: .top) {
            EpisodePanel(episodes: episodes, current: current, progress: progress, close: { presented = false }) { episode in
                presented = false
                select(episode)
            }
            .padding(8)
            .presentationBackground(.clear)
            .preferredColorScheme(.dark)
        }
    }
}

struct EpisodePanel: View {
    let episodes: [Episode]
    let current: Episode?
    var progress: ProgressRecord? = nil
    let close: () -> Void
    let select: (Episode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("选集").font(.system(size: 17, weight: .bold))
                Text("共 \(episodes.count) 集").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.76))
                Spacer()
                PlayerPanelCloseButton(action: close)
            }
            EpisodePicker(episodes: episodes, current: current, progress: progress) { episode in
                select(episode)
            }
        }
        .frame(width: 300, height: 396)
        .padding(16)
        .foregroundStyle(.white)
        .playerPanelSurface(cornerRadius: 16)
    }
}
