import AVFoundation
import Combine
import SwiftUI
import UIKit

enum PhonePlayerPanel: Equatable {
    case speed, quality, danmaku, episodes(Int), series, queue, options

    var title: String {
        switch self {
        case .speed: "播放速度"
        case .quality: "清晰度"
        case .danmaku: "弹幕设置"
        case .episodes(let count): "选集 · 共 \(count) 集"
        case .series: "系列"
        case .queue: "播放列表"
        case .options: "播放选项"
        }
    }
}

struct PhonePlayerTool: View {
    let title: String
    var symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) }
                Text(title).monospacedDigit()
            }
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}

struct PhonePlayerStep {
    let label: String
    let enabled: Bool
    let action: () -> Void
}

struct PhonePlayerStage<VideoOverlay: View, Header: View, Tools: View, PanelContent: View>: View {
    let player: AVPlayer
    let title: String
    let subtitle: String
    let closeLabel: String
    let ready: Bool
    let ended: Bool
    let showsCloseFallback: Bool
    let transitionID: UUID
    var loadingTitle: String?
    var downloadProgress = 0.0
    @Binding var seconds: Double
    let duration: Double
    @Binding var panel: PhonePlayerPanel?
    let togglePlay: () -> Void
    let scrub: (Bool) -> Void
    var previous: PhonePlayerStep?
    var next: PhonePlayerStep?
    var toolsWidth: CGFloat = 396
    @ViewBuilder var videoOverlay: () -> VideoOverlay
    @ViewBuilder var header: () -> Header
    @ViewBuilder var tools: () -> Tools
    @ViewBuilder var panelContent: () -> PanelContent

    @Environment(\.playerCloseRequested) private var playerCloseRequested
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = 1.0
    @State private var systemVolume = PhoneSystemVolumeController()
    @State private var visible = true
    @State private var loadedOnce = false
    @State private var slowTransition = false
    @State private var playbackStatus = AVPlayer.TimeControlStatus.paused
    @State private var seeking = false
    @State private var boosting = false
    @State private var hideToken = UUID()
    @State private var adjustment: PhonePlayerAdjustment?
    @State private var adjustmentStartValue = 0.0
    @State private var adjustmentToken = UUID()
    @State private var seekState: PhonePlayerSeek?
    @State private var seekToken = UUID()
    @State private var zoomScale: CGFloat = PhonePlayerZoomPolicy.minimumScale
    @State private var zoomStartScale: CGFloat = PhonePlayerZoomPolicy.minimumScale
    @State private var zooming = false
    @State private var zoomHUDScale: CGFloat?
    @State private var zoomToken = UUID()
    @State private var orientationOwner = UUID()
    @State private var orientationLocked = false

    private var speed: PlaybackRate { PlaybackRate.resolve(rate) }
    private var contentTransitioning: Bool { loadedOnce && !ready && !showsCloseFallback }
    private var controlsVisible: Bool {
        (visible || ended) && !(loadedOnce && showsCloseFallback) && !boosting && adjustment == nil
            && seekState == nil && zoomHUDScale == nil && panel == nil
    }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            let panelWidth = min(360, geometry.size.width * 0.44)
            let inset = landscape && panel != nil ? panelWidth : 0
            ZStack {
                PhoneSystemVolumeView(controller: systemVolume)
                    .frame(width: 240, height: 44)
                    .opacity(0.001)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Color.black.ignoresSafeArea()
                ZStack {
                    PhoneVideoSurface(player: player)
                        .scaleEffect(zoomScale)
                        .clipped()
                    videoOverlay()
                        .padding(.top, controlsVisible || boosting ? geometry.safeAreaInsets.top + 48 : 0)
                        .padding(.bottom, controlsVisible ? geometry.safeAreaInsets.bottom + 90 : 0)
                }
                .allowsHitTesting(false)
                .padding(.trailing, inset)
                .ignoresSafeArea(edges: inset == 0 ? .all : [.top, .bottom, .leading])
                if panel == nil {
                    touchSurface(landscape: landscape).ignoresSafeArea()
                }
                if controlsVisible {
                    controls(landscape: landscape)
                        .transition(.opacity)
                }
                if panel == nil {
                    if showsCloseFallback {
                        if !controlsVisible { failureControls(landscape: landscape) }
                    } else if !ready, !loadedOnce || (slowTransition && !controlsVisible) {
                        loadingIndicator
                    }
                }
                if boosting {
                    Label("2× 加速中", systemImage: "forward.fill")
                        .font(.subheadline.bold()).monospacedDigit()
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.black.opacity(0.7), in: Capsule())
                        .padding(.top, 12)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                if let adjustment {
                    PhonePlayerAdjustmentHUD(adjustment: adjustment)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                                   value: adjustment.isActive)
                }
                if let zoomHUDScale {
                    PhonePlayerZoomHUD(scale: zoomHUDScale)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                                   value: zoomHUDScale)
                }
                if let seekState {
                    PhonePlayerSeekHUD(seek: seekState)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                                   value: seekState.isActive)
                }
                if let panel {
                    Color.black.opacity(landscape ? 0 : 0.32)
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture { self.panel = nil }
                        .accessibilityHidden(true)
                    panelView(panel, landscape: landscape)
                        .frame(width: landscape ? panelWidth : geometry.size.width,
                               height: landscape ? geometry.size.height : geometry.size.height * 0.54)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: landscape ? .trailing : .bottom)
                        .transition(.move(edge: landscape ? .trailing : .bottom))
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: panel)
            .onChange(of: landscape) {
                if !landscape { cancelAdjustment() }
                cancelSeek()
                resetZoom()
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(!(controlsVisible || showsCloseFallback) || panel != nil)
        .persistentSystemOverlays(controlsVisible || showsCloseFallback ? .automatic : .hidden)
        .preference(key: PlayerSwipeBlocked.self,
                    value: panel != nil || seeking || seekState?.isActive == true || boosting
                        || adjustment?.isActive == true || zooming || zoomHUDScale != nil)
        .task(id: contentTransitioning ? transitionID : nil) {
            slowTransition = false
            guard contentTransitioning else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            slowTransition = true
        }
        .task(id: hideToken) {
            guard visible, ready else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard playbackStatus == .playing, !seeking, !boosting,
                  adjustment == nil, seekState == nil, zoomHUDScale == nil,
                  panel == nil, !voiceOver else { return }
            withAnimation(.easeOut(duration: 0.2)) { visible = false }
        }
        .onReceive(player.publisher(for: \.timeControlStatus).removeDuplicates()) { status in
            guard playbackStatus != status else { return }
            playbackStatus = status
            if status == .paused { endBoost() }
            if status == .playing, visible { hideToken = UUID() }
        }
        .onChange(of: ready) {
            if ready {
                loadedOnce = true
                if visible { hideToken = UUID() }
            } else {
                resetPlaybackGestures()
            }
        }
        .onChange(of: transitionID) { resetPlaybackGestures() }
        .onChange(of: panel) {
            endBoost()
            cancelAdjustment()
            cancelSeek()
            finishZoomInteraction()
            if panel != nil { reveal() } else { hideToken = UUID() }
        }
        .onChange(of: phase) {
            if phase != .active {
                endBoost()
                cancelAdjustment()
                cancelSeek()
                finishZoomInteraction()
            }
        }
        .onChange(of: ObjectIdentifier(player)) {
            cancelSeek(restore: false)
            resetZoom()
            player.volume = 1
        }
        .onChange(of: rate) { if !boosting { player.applyPlaybackRate(speed) } }
        .onAppear {
            orientationLocked = PhoneOrientationController.shared.isLocked(by: orientationOwner)
            if ready { loadedOnce = true }
            player.volume = 1
        }
        .onDisappear {
            endBoost()
            cancelAdjustment()
            cancelSeek(restore: false)
            resetZoom()
            PhoneOrientationController.shared.release(owner: orientationOwner)
            orientationLocked = false
        }
    }

    private func touchSurface(landscape: Bool) -> some View {
        PhoneVideoGestures(
            landscape: landscape,
            canSeek: ready && duration.isFinite && duration > 0 && phase == .active
                && panel == nil && adjustment?.isActive != true,
            canZoom: ready && phase == .active && panel == nil,
            tap: {
                finishZoomInteraction()
                if visible && (ready || contentTransitioning) { visible = false } else { reveal() }
            },
            doubleTap: {
                finishZoomInteraction()
                if ready { togglePlay(); reveal() }
            },
            hold: { pressed in
                if !pressed { endBoost(); return }
                guard adjustment?.isActive != true,
                      seekState?.isActive != true,
                      !zooming, ready, !seeking, !ended, phase == .active,
                      player.timeControlStatus == .playing,
                      player.rate > 0, player.rate < 2 else { return }
                finishZoomInteraction()
                boosting = true
                player.rate = 2
            },
            adjust: { gesturePhase, kind, translation, height in
                adjust(gesturePhase, kind: kind, translation: translation, height: height)
            },
            seek: { gesturePhase, translationX, width in
                seek(gesturePhase, translationX: translationX, width: width)
            },
            zoom: { gesturePhase, magnification in
                zoom(gesturePhase, magnification: magnification)
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func endBoost() {
        guard boosting else { return }
        boosting = false
        if player.rate == 2, player.timeControlStatus != .paused { player.rate = player.defaultRate }
        if visible { hideToken = UUID() }
    }

    private func resetPlaybackGestures() {
        hideToken = UUID()
        endBoost()
        seeking = false
        cancelAdjustment()
        cancelSeek(restore: false)
        resetZoom()
    }

    private func reveal() {
        visible = true
        hideToken = UUID()
    }

    private func adjust(
        _ gesturePhase: PhonePlayerGesturePhase,
        kind: PhonePlayerAdjustmentKind,
        translation: CGPoint,
        height: CGFloat
    ) {
        switch gesturePhase {
        case .began:
            guard ready, phase == .active, panel == nil else { return }
            endBoost()
            finishZoomInteraction()
            adjustmentStartValue = kind == .brightness
                ? currentScreenBrightness()
                : systemVolume.currentValue()
            adjustmentToken = UUID()
            adjustment = PhonePlayerAdjustment(kind: kind, value: adjustmentStartValue, isActive: true)
        case .changed:
            guard let current = adjustment, current.kind == kind, current.isActive else { return }
            let value = PhonePlayerGesturePolicy.adjustedValue(
                initial: adjustmentStartValue,
                translationY: translation.y,
                height: height
            )
            let applied = applyAdjustment(kind, value: value)
            adjustmentToken = UUID()
            adjustment = PhonePlayerAdjustment(kind: kind, value: applied, isActive: true)
        case .ended:
            guard let current = adjustment, current.kind == kind, current.isActive else { return }
            let value = PhonePlayerGesturePolicy.adjustedValue(
                initial: adjustmentStartValue,
                translationY: translation.y,
                height: height
            )
            let applied = applyAdjustment(kind, value: value)
            adjustment = PhonePlayerAdjustment(kind: kind, value: applied, isActive: false)
            scheduleAdjustmentDismissal()
        case .cancelled:
            guard let current = adjustment, current.kind == kind, current.isActive else { return }
            _ = applyAdjustment(kind, value: adjustmentStartValue)
            adjustmentToken = UUID()
            adjustment = nil
        }
    }

    private func seek(
        _ gesturePhase: PhonePlayerGesturePhase,
        translationX: CGFloat,
        width: CGFloat
    ) {
        let total = duration.isFinite ? max(0, duration) : 0
        switch gesturePhase {
        case .began:
            guard ready, total > 0, phase == .active, panel == nil else { return }
            if seekState?.isActive == true { cancelSeek() }
            endBoost()
            finishZoomInteraction()
            cancelAdjustment()
            let start = min(total, max(0, seconds.isFinite ? seconds : 0))
            seekToken = UUID()
            seeking = true
            scrub(true)
            seekState = PhonePlayerSeek(
                start: start, target: start, duration: total, isActive: true
            )
        case .changed:
            guard var current = seekState, current.isActive else { return }
            current.target = PhonePlayerSeekPolicy.target(
                start: current.start,
                translationX: translationX,
                width: width,
                duration: current.duration
            )
            seekState = current
        case .ended:
            guard let current = seekState, current.isActive else { return }
            finishSeek(
                PhonePlayerSeekPolicy.target(
                    start: current.start,
                    translationX: translationX,
                    width: width,
                    duration: current.duration
                ),
                duration: current.duration
            )
        case .cancelled:
            guard let current = seekState, current.isActive else { return }
            finishSeek(current.start, duration: current.duration)
        }
    }

    private func finishSeek(_ target: Double, duration: Double) {
        seconds = target
        seeking = false
        scrub(false)
        let token = UUID()
        seekToken = token
        seekState = PhonePlayerSeek(
            start: seekState?.start ?? target,
            target: target,
            duration: duration,
            isActive: false
        )
        if visible { hideToken = UUID() }
        Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(1_500)) }
            catch { return }
            guard seekToken == token, seekState?.isActive == false else { return }
            seekState = nil
        }
    }

    private func cancelSeek(restore: Bool = true) {
        guard let current = seekState else { return }
        seekToken = UUID()
        seekState = nil
        guard current.isActive else { return }
        seeking = false
        if restore {
            seconds = current.start
            scrub(false)
        }
    }

    @discardableResult
    private func applyAdjustment(_ kind: PhonePlayerAdjustmentKind, value: Double) -> Double {
        let clamped = min(1, max(0, value))
        switch kind {
        case .brightness:
            setScreenBrightness(clamped)
            return clamped
        case .volume:
            return systemVolume.setValue(clamped)
        }
    }

    private func scheduleAdjustmentDismissal() {
        let token = UUID()
        adjustmentToken = token
        if visible { hideToken = UUID() }
        Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(1_500)) }
            catch { return }
            guard adjustmentToken == token, adjustment?.isActive == false else { return }
            adjustment = nil
        }
    }

    private func cancelAdjustment() {
        adjustmentToken = UUID()
        guard let current = adjustment, current.isActive else {
            adjustment = nil
            return
        }
        _ = applyAdjustment(current.kind, value: adjustmentStartValue)
        adjustment = nil
    }

    private func zoom(_ gesturePhase: PhonePlayerGesturePhase, magnification: CGFloat) {
        switch gesturePhase {
        case .began:
            guard ready, phase == .active, panel == nil else { return }
            endBoost()
            cancelAdjustment()
            cancelSeek()
            zoomStartScale = zoomScale
            zoomToken = UUID()
            zooming = true
            zoomHUDScale = zoomScale
        case .changed:
            guard zooming else { return }
            let scale = PhonePlayerZoomPolicy.scale(
                startingAt: zoomStartScale,
                magnification: magnification
            )
            zoomScale = scale
            zoomHUDScale = scale
        case .ended:
            guard zooming else { return }
            let scale = PhonePlayerZoomPolicy.scale(
                startingAt: zoomStartScale,
                magnification: magnification
            )
            zooming = false
            settleZoom(scale)
            scheduleZoomDismissal()
        case .cancelled:
            guard zooming else { return }
            zooming = false
            settleZoom(zoomStartScale)
            scheduleZoomDismissal()
        }
    }

    private func settleZoom(_ scale: CGFloat) {
        let settled = PhonePlayerZoomPolicy.settledScale(scale)
        if settled == scale {
            zoomScale = scale
        } else if reduceMotion {
            zoomScale = settled
        } else {
            withAnimation(.easeOut(duration: 0.16)) { zoomScale = settled }
        }
        zoomHUDScale = settled
    }

    private func scheduleZoomDismissal() {
        let token = UUID()
        zoomToken = token
        if visible { hideToken = UUID() }
        Task { @MainActor in
            do { try await Task.sleep(for: PhonePlayerZoomPolicy.fullHUDDuration) }
            catch { return }
            guard zoomToken == token, !zooming else { return }
            zoomHUDScale = nil
            if visible { hideToken = UUID() }
        }
    }

    private func finishZoomInteraction() {
        zoomToken = UUID()
        zooming = false
        zoomHUDScale = nil
        zoomScale = PhonePlayerZoomPolicy.settledScale(zoomScale)
    }

    private func resetZoom() {
        zoomToken = UUID()
        zooming = false
        zoomHUDScale = nil
        zoomScale = PhonePlayerZoomPolicy.minimumScale
        zoomStartScale = PhonePlayerZoomPolicy.minimumScale
    }

    private var activeScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }?.screen ?? scenes.first?.screen
    }

    private func currentScreenBrightness() -> Double {
        Double(activeScreen?.brightness ?? 0.5)
    }

    private func setScreenBrightness(_ value: Double) {
        activeScreen?.brightness = CGFloat(min(1, max(0, value)))
    }

    private var loadingIndicator: some View {
        VStack(spacing: 14) {
            ProgressView().tint(.white)
            if !loadedOnce, let loadingTitle {
                Text(loadingTitle).font(.callout)
                if downloadProgress > 0 {
                    ProgressView(value: downloadProgress).frame(width: 160).tint(.coral)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func playerHeader(landscape: Bool) -> some View {
        HStack(spacing: 6) {
            Button { playerCloseRequested.wrappedValue = true } label: { icon("chevron.left") }
                .accessibilityLabel(closeLabel)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if controlsVisible {
                header()
                if landscape { orientationLockButton }
            }
            if landscape {
                PhonePlayerBattery()
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 12).padding(.top, 4)
    }

    private func controls(landscape: Bool) -> some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.78), .clear, .clear, .black.opacity(0.9)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 0) {
                playerHeader(landscape: landscape)
                Spacer(minLength: 0)
                VStack(spacing: 5) {
                    if ready || contentTransitioning {
                        let canScrub = ready && duration.isFinite && duration > 0
                        HStack(spacing: 12) {
                            Text(canScrub ? clock(seconds) : "00:00").accessibilityIdentifier("playerElapsed")
                            Slider(value: canScrub ? $seconds : .constant(0), in: 0...(canScrub ? duration : 1)) { editing in
                                seeking = editing
                                scrub(editing)
                                reveal()
                            }
                            .disabled(!canScrub)
                            .tint(.coral).accessibilityLabel("播放进度")
                            Text(canScrub ? clock(duration) : "--:--")
                        }
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6)
                    }
                    HStack(spacing: 0) {
                        PhonePlayerTool(title: speed == .normal ? "倍速" : speed.label, symbol: "speedometer") {
                            panel = .speed
                        }
                        .accessibilityLabel("播放速度").accessibilityValue(speed.label)
                        tools()
                    }
                    .frame(maxWidth: landscape ? min(toolsWidth, 352) : toolsWidth)
                    .background(.white.opacity(0.12), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.5).allowsHitTesting(false))
                    .frame(maxWidth: .infinity, alignment: landscape ? .trailing : .center)
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
            }
            if ready || contentTransitioning {
                let paused = ready && playbackStatus == .paused
                HStack(spacing: landscape ? 12 : 34) {
                    if let previous { stepButton(previous, symbol: "backward.end.fill") }
                    Button { togglePlay(); reveal() } label: {
                        Group {
                            if contentTransitioning && slowTransition {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: ended ? "arrow.counterclockwise" : paused ? "play.fill" : "pause.fill")
                                    .font(.title.weight(.semibold))
                            }
                        }
                        .frame(width: 64, height: 64)
                        .background(.black.opacity(0.42), in: Circle())
                    }
                    .accessibilityLabel(!ready ? "正在准备播放" : ended ? "重播" : paused ? "播放" : "暂停")
                    if let next { stepButton(next, symbol: "forward.end.fill") }
                }
                .disabled(!ready)
                .shadow(radius: 4)
                .padding(.horizontal, landscape ? 8 : 0)
                .background(.black.opacity(landscape ? 0.28 : 0), in: Capsule())
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: landscape ? .trailing : .center)
            }
        }
        .buttonStyle(.plain)
        .tint(.white)
    }

    private func failureControls(landscape: Bool) -> some View {
        VStack(spacing: 0) {
            playerHeader(landscape: landscape)
            Spacer(minLength: 0)
        }
        .background(
            LinearGradient(colors: [.black.opacity(0.78), .clear],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        )
        .buttonStyle(.plain)
        .tint(.white)
    }

    private var orientationLockButton: some View {
        Button {
            if orientationLocked {
                PhoneOrientationController.shared.unlock(owner: orientationOwner)
            } else {
                PhoneOrientationController.shared.lock(owner: orientationOwner)
            }
            orientationLocked = PhoneOrientationController.shared.isLocked(by: orientationOwner)
            reveal()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: orientationLocked ? "lock.fill" : "lock.open")
                Text(orientationLocked ? "已锁定" : "锁定横屏")
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background(
                orientationLocked ? Color.coral : .white.opacity(0.14),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(orientationLocked ? "解除横屏锁定" : "锁定横屏")
        .accessibilityValue(orientationLocked ? "已锁定" : "未锁定")
        .accessibilityIdentifier("playerOrientationLock")
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private func stepButton(_ step: PhonePlayerStep, symbol: String) -> some View {
        Button {
            reveal()
            step.action()
        } label: { icon(symbol) }
            .disabled(!step.enabled).opacity(step.enabled ? 1 : 0.35)
            .accessibilityLabel(step.label)
    }

    private func clock(_ value: Double) -> String {
        let total = max(0, Int(value.isFinite ? value : 0))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func panelView(_ panel: PhonePlayerPanel, landscape: Bool) -> some View {
        VStack(spacing: 0) {
            if !landscape {
                Capsule().fill(.secondary).frame(width: 38, height: 5)
                    .frame(maxWidth: .infinity).frame(height: 24).contentShape(Rectangle())
                    .gesture(DragGesture().onEnded { gesture in
                        if gesture.translation.height > 36 { self.panel = nil }
                    })
            }
            Text(panel.title)
                .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("playerPanelTitle")
                .padding(.horizontal, 62)
                .frame(maxWidth: .infinity, minHeight: 48)
                .overlay(alignment: .trailing) {
                    Button { self.panel = nil } label: {
                        Text("完成").font(.subheadline.bold())
                            .frame(minWidth: 54, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.coral)
                    .padding(.trailing, 6)
                    .accessibilityIdentifier("playerPanelDone")
                }
            Divider()
            if panel == .speed {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                        ForEach(PlaybackRate.allCases, id: \.rawValue) { choice in
                            Button {
                                rate = choice.rawValue
                                self.panel = nil
                            } label: {
                                Text(choice.label).font(.body.monospacedDigit())
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(choice == speed ? Color.coral : .white.opacity(0.1),
                                                in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(choice == speed ? .isSelected : [])
                        }
                    }.padding(16)
                    Label("播放时长按画面可临时加速至 2×", systemImage: "hand.tap")
                        .font(.footnote).foregroundStyle(.white.opacity(0.72))
                }
            } else {
                panelContent()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.secondarySystemBackground))
        .accessibilityAction(.escape) { self.panel = nil }
    }
}

private struct PhonePlayerAdjustmentHUD: View {
    let adjustment: PhonePlayerAdjustment

    private var title: String {
        switch adjustment.kind {
        case .brightness: "亮度"
        case .volume: "音量"
        }
    }

    private var symbol: String {
        switch adjustment.kind {
        case .brightness:
            "sun.max.fill"
        case .volume:
            switch adjustment.value {
            case ..<0.01: "speaker.slash.fill"
            case ..<0.34: "speaker.wave.1.fill"
            case ..<0.67: "speaker.wave.2.fill"
            default: "speaker.wave.3.fill"
            }
        }
    }

    private var percent: Int {
        Int((adjustment.value * 100).rounded())
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                Text(title).font(.headline)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white)
                        .frame(width: geometry.size.width * CGFloat(adjustment.value))
                }
            }
            .frame(width: 132, height: 4)
            Text("\(percent)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.82))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(minWidth: 168)
        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("playerAdjustment")
        .accessibilityLabel(title)
        .accessibilityValue("\(percent)%")
    }
}

private struct PhonePlayerZoomHUD: View {
    let scale: CGFloat

    private var valueLabel: String {
        String(format: "%.1f×", Double(scale))
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.title3.weight(.semibold))
                Text("画面缩放").font(.headline)
            }
            Text(valueLabel)
                .font(.title2.bold().monospacedDigit())
            Text(scale <= PhonePlayerZoomPolicy.minimumScale ? "原始大小" : "双指捏合可缩小")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.76))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .frame(minWidth: 168)
        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("playerZoom")
        .accessibilityLabel("画面缩放")
        .accessibilityValue(valueLabel)
    }
}

private struct PhonePlayerSeekHUD: View {
    let seek: PhonePlayerSeek

    private var title: String {
        if seek.delta > 0.5 { return "快进" }
        if seek.delta < -0.5 { return "快退" }
        return "调整进度"
    }

    private var symbol: String {
        if seek.delta > 0.5 { return "forward.end.fill" }
        if seek.delta < -0.5 { return "backward.end.fill" }
        return "slider.horizontal.3"
    }

    private var deltaLabel: String {
        let amount = clock(abs(seek.delta))
        if seek.delta > 0.5 { return "+\(amount)" }
        if seek.delta < -0.5 { return "-\(amount)" }
        return amount
    }

    private var progress: Double {
        guard seek.duration > 0 else { return 0 }
        return min(1, max(0, seek.target / seek.duration))
    }

    private func clock(_ value: Double) -> String {
        let total = max(0, Int(value.isFinite ? value : 0))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    var body: some View {
        VStack(spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                Text(title).font(.headline)
                Spacer(minLength: 10)
                Text(deltaLabel)
                    .font(.subheadline.bold().monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(clock(seek.target))
                    .font(.title2.bold().monospacedDigit())
                Text("/ \(clock(seek.duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                Spacer(minLength: 0)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white)
                        .frame(width: geometry.size.width * progress)
                }
            }
            .frame(height: 5)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 230)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("playerSeek")
        .accessibilityLabel(title)
        .accessibilityValue("\(clock(seek.target)) / \(clock(seek.duration))")
    }
}

struct PhoneVideoSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        guard let layer = view.layer as? AVPlayerLayer, layer.player !== player else { return }
        layer.videoGravity = .resizeAspect
        layer.player = player
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        (view.layer as? AVPlayerLayer)?.player = nil
    }
}

private struct PhoneVideoGestures: UIViewRepresentable {
    let landscape: Bool
    let canSeek: Bool
    let canZoom: Bool
    let tap: () -> Void
    let doubleTap: () -> Void
    let hold: (Bool) -> Void
    let adjust: (
        PhonePlayerGesturePhase,
        PhonePlayerAdjustmentKind,
        CGPoint,
        CGFloat
    ) -> Void
    let seek: (PhonePlayerGesturePhase, CGFloat, CGFloat) -> Void
    let zoom: (PhonePlayerGesturePhase, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let target = context.coordinator
        let single = UITapGestureRecognizer(target: target, action: #selector(Coordinator.single))
        let double = UITapGestureRecognizer(target: target, action: #selector(Coordinator.double))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        let press = UILongPressGestureRecognizer(target: target, action: #selector(Coordinator.press))
        press.minimumPressDuration = 0.35
        press.allowableMovement = 18
        press.delegate = target
        let pan = UIPanGestureRecognizer(target: target, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        pan.delegate = target
        let pinch = UIPinchGestureRecognizer(target: target, action: #selector(Coordinator.pinch))
        pinch.delegate = target
        target.attach(pan: pan)
        view.addGestureRecognizer(single)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(press)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(pinch)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.actions = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var actions: PhoneVideoGestures
        private var activeIntent: PhonePlayerGestureIntent?
        private var pendingIntent: PhonePlayerGestureIntent?
        private weak var panGesture: UIPanGestureRecognizer?
        private var pinching = false
        init(_ actions: PhoneVideoGestures) { self.actions = actions }

        func attach(pan: UIPanGestureRecognizer) {
            panGesture = pan
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if let pan = gesture as? UIPanGestureRecognizer {
                guard !pinching, pan.numberOfTouches <= 1 else { return false }
                pendingIntent = panIntent(pan)
                return pendingIntent != nil
            }
            if gesture is UIPinchGestureRecognizer {
                return actions.canZoom && gesture.view?.window != nil
            }
            guard !pinching else { return false }
            guard let window = gesture.view?.window else { return false }
            return gesture.location(in: window).x > PhonePlayerGesturePolicy.minimumLeadingInset
        }

        private func panIntent(_ gesture: UIPanGestureRecognizer) -> PhonePlayerGestureIntent? {
            guard let window = gesture.view?.window else { return nil }
            let translation = gesture.translation(in: window)
            let velocity = gesture.velocity(in: window)
            let direction = hypot(translation.x, translation.y) >= 8 ? translation : velocity
            let start = PhonePlayerGesturePolicy.startLocation(
                location: gesture.location(in: window),
                translation: translation
            )
            return PhonePlayerGesturePolicy.intent(
                startLocation: start,
                size: window.bounds.size,
                translation: direction,
                isLandscape: actions.landscape,
                canSeek: actions.canSeek
            )
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            ((gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
                || (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
                || (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UILongPressGestureRecognizer)
                || (gestureRecognizer is UILongPressGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer))
                || (gestureRecognizer is UILongPressGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
                || (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UILongPressGestureRecognizer)
        }

        @objc func single() { actions.tap() }
        @objc func double() { actions.doubleTap() }
        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                guard actions.canZoom else { return }
                pinching = true
                cancelActiveGesture()
                panGesture?.isEnabled = false
                actions.hold(false)
                actions.zoom(.began, gesture.scale)
            case .changed:
                guard pinching else { return }
                actions.zoom(.changed, gesture.scale)
            case .ended:
                guard pinching else { return }
                actions.zoom(.ended, gesture.scale)
                finishPinch()
            case .cancelled, .failed:
                guard pinching else { return }
                actions.zoom(.cancelled, gesture.scale)
                finishPinch()
            default:
                break
            }
        }

        private func cancelActiveGesture() {
            pendingIntent = nil
            guard let activeIntent else { return }
            switch activeIntent {
            case .adjust(let kind):
                actions.adjust(.cancelled, kind, .zero, 0)
            case .seek:
                actions.seek(.cancelled, 0, 0)
            }
            self.activeIntent = nil
        }

        private func finishPinch() {
            pinching = false
            panGesture?.isEnabled = true
        }

        @objc func press(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                guard !pinching, activeIntent == nil else { return }
                actions.hold(true)
            case .ended, .cancelled, .failed: actions.hold(false)
            default: break
            }
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard let window = gesture.view?.window else { return }
            let translation = gesture.translation(in: window)
            switch gesture.state {
            case .began:
                guard !pinching else { return }
                guard let intent = pendingIntent ?? panIntent(gesture) else { return }
                pendingIntent = nil
                activeIntent = intent
                actions.hold(false)
                switch intent {
                case .adjust(let kind):
                    actions.adjust(.began, kind, translation, window.bounds.height)
                case .seek:
                    actions.seek(.began, translation.x, window.bounds.width)
                }
            case .changed:
                guard !pinching else { return }
                guard let activeIntent else { return }
                switch activeIntent {
                case .adjust(let kind):
                    guard actions.landscape else {
                        actions.adjust(.cancelled, kind, translation, window.bounds.height)
                        self.activeIntent = nil
                        return
                    }
                    actions.adjust(.changed, kind, translation, window.bounds.height)
                case .seek:
                    actions.seek(.changed, translation.x, window.bounds.width)
                }
            case .ended:
                guard let activeIntent else { return }
                switch activeIntent {
                case .adjust(let kind):
                    if actions.landscape {
                        actions.adjust(.ended, kind, translation, window.bounds.height)
                    } else {
                        actions.adjust(.cancelled, kind, translation, window.bounds.height)
                    }
                case .seek:
                    actions.seek(.ended, translation.x, window.bounds.width)
                }
                self.activeIntent = nil
            case .cancelled, .failed:
                guard let activeIntent else { return }
                switch activeIntent {
                case .adjust(let kind):
                    actions.adjust(.cancelled, kind, translation, window.bounds.height)
                case .seek:
                    actions.seek(.cancelled, translation.x, window.bounds.width)
                }
                self.activeIntent = nil
            default:
                break
            }
        }
    }
}
