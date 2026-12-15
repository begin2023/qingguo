import SwiftUI

struct LocalVideoThumbnail: View {
    let video: LocalVideo
    let active: Bool
    let progress: LocalVideoProgress?
    var loadsImage = true
    @ViewState private var image: CGImage?
    @ViewState private var failed = false
    @ViewState private var loadedID: String?

    private var fraction: Double? {
        guard let progress, progress.duration > 0, progress.seconds > 1 else { return nil }
        return min(1, max(0, progress.seconds / progress.duration))
    }

    var body: some View {
        Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                ZStack {
                    LinearGradient(
                        colors: [Color(white: 0.18), Color(white: 0.07)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity)
                    } else {
                        Image(systemName: failed ? "exclamationmark.triangle" : "film")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.58))
                    }
                    if active {
                        Circle()
                            .fill(.black.opacity(0.62))
                            .frame(width: 31, height: 31)
                            .overlay {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .offset(x: 1)
                            }
                    }
                    if let fraction {
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.28))
                                Rectangle().fill(Color.coral)
                                    .frame(width: max(0, geometry.size.width - 12) * fraction)
                            }
                            .frame(width: max(0, geometry.size.width - 12), height: 3)
                            .padding(.horizontal, 6)
                            .padding(.bottom, 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(active ? Color.coral : Color.primary.opacity(0.09),
                                  lineWidth: active ? 2 : 1)
            }
            .animation(.easeOut(duration: 0.16), value: image != nil)
            .accessibilityHidden(true)
            .task(id: "\(video.thumbnailID)|\(loadsImage)") {
                guard loadsImage else { return }
                if loadedID != video.thumbnailID {
                    image = nil
                    failed = false
                    loadedID = video.thumbnailID
                }
                let loaded = await LocalThumbnailStore.shared.image(for: video)
                guard !Task.isCancelled else { return }
                image = loaded
                failed = loaded == nil
            }
    }
}
