import SwiftUI
import Openhongguo

struct EpisodePicker: View {
    let episodes: [Episode]
    let current: Episode?
    let select: (Episode) -> Void
    private let columns = 5
    @Environment(\.colorScheme) private var scheme
    @ViewState private var position = ScrollPosition(idType: Int.self)

    private var accent: Color {
        scheme == .dark ? Color(red: 1, green: 0.56, blue: 0.58) : Color(red: 0.73, green: 0.11, blue: 0.19)
    }

    private var currentRow: Int? {
        guard let current, let index = episodes.firstIndex(where: { $0.id == current.id }) else { return nil }
        return index / columns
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
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(stride(from: 0, to: episodes.count, by: 50)), id: \.self) { start in
                            let end = min(start + 50, episodes.count)
                            let active = currentIndex.map { ($0 >= start && $0 < end) } ?? false
                            Button {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    position.scrollTo(id: start / columns, anchor: .top)
                                }
                            } label: {
                                Text("\(episodes[start].number)–\(episodes[end - 1].number)")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(active ? Color.white : .primary)
                                    .padding(.horizontal, 9).frame(height: 26)
                                    .background(active ? Color(red: 0.83, green: 0.16, blue: 0.25)
                                                        : Color.primary.opacity(scheme == .dark ? 0.1 : 0.06),
                                                in: Capsule())
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(HoverStyle())
                            .help("跳转到第 \(episodes[start].number)–\(episodes[end - 1].number) 集")
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }.padding(.horizontal, 1)
                }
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

    private func cell(_ episode: Episode) -> some View {
        let selected = current?.id == episode.id
        let fill = selected ? Color(red: 0.83, green: 0.16, blue: 0.25) : Color.primary.opacity(scheme == .dark ? 0.11 : 0.06)
        return Button { select(episode) } label: {
            Text(String(episode.number)).font(.system(size: 15, weight: selected ? .bold : .medium)).monospacedDigit()
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(selected ? Color.white : .primary)
                .background(fill, in: RoundedRectangle(cornerRadius: 8))
                .opacity(episode.playable ? 1 : 0.5)
        }.buttonStyle(HoverStyle()).disabled(!episode.playable).help("第 \(episode.number) 集")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct EpisodeMenu: View {
    let episodes: [Episode]
    let current: Episode?
    let select: (Episode) -> Void
    @Binding var presented: Bool

    var body: some View {
        Button { presented.toggle() } label: {
            Label("选集", systemImage: "square.grid.2x2").font(.system(size: 13, weight: .semibold))
                .fixedSize().frame(height: 26).contentShape(Rectangle())
        }.buttonStyle(HoverStyle()).help("打开选集列表")
        .popover(isPresented: $presented, arrowEdge: .top) {
            EpisodePanel(episodes: episodes, current: current, close: { presented = false }) { episode in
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
            EpisodePicker(episodes: episodes, current: current) { episode in
                select(episode)
            }
        }
        .frame(width: 300, height: 396)
        .padding(16)
        .foregroundStyle(.white)
        .playerPanelSurface(cornerRadius: 16)
    }
}
