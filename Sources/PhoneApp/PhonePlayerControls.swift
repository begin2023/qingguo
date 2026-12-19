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

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("playbackRate", store: PhoneTestEnvironment.store) private var rate = 1.0
    @AppStorage("phonePlayerVolume", store: PhoneTestEnvironment.store) private var volume = 1.0
    @State private var visible = true
    @State private var playbackStatus = AVPlayer.TimeControlStatus.paused
    @State private var seeking = false
    @State private var boosting = false
    @State private var hideToken = UUID()
    @State private var adjustment: PhonePlayerAdjustment?
    @State private var adjustmentStartValue = 0.0
    @State private var adjustmentToken = UUID()
    @State private var originalBrightness: Double?
    @State private var lastAppliedBrightness: Double?

    private var speed: PlaybackRate { PlaybackRate.resolve(rate) }
    private var controlsVisible: Bool {
        (visible || !ready || ended) && !boosting && adjustment == nil && panel == nil
    }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            let panelWidth = min(360, geometry.size.width * 0.44)
            let inset = landscape && panel != nil ? panelWidth : 0
            ZStack {
                Color.black.ignoresSafeArea()
                ZStack {
                    PhoneVideoSurface(player: player)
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
                    controls
                        .transition(.opacity)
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
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(!controlsVisible || panel != nil)
        .persistentSystemOverlays(controlsVisible ? .automatic : .hidden)
        .phoneEdgeSwipeBack(enabled: panel == nil && !seeking) { dismiss() }
        .task(id: hideToken) {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard ready, playbackStatus == .playing, !seeking, !boosting,
                  adjustment == nil, panel == nil, !voiceOver else { return }
            withAnimation(.easeOut(duration: 0.2)) { visible = false }
        }
        .onReceive(player.publisher(for: \.timeControlStatus).removeDuplicates()) { status in
            guard playbackStatus != status else { return }
            playbackStatus = status
            if status == .paused { endBoost() }
            reveal()
        }
        .onChange(of: ready) {
            if !ready {
                endBoost()
                seeking = false
                cancelAdjustment()
            }
            reveal()
        }
        .onChange(of: panel) {
            endBoost()
            cancelAdjustment()
            reveal()
        }
        .onChange(of: phase) {
            if phase != .active {
                endBoost()
                cancelAdjustment()
            }
            if phase == .background { restoreBrightnessIfUnchanged() }
            if phase == .active { syncBrightnessBaselineOnActive() }
        }
        .onChange(of: ObjectIdentifier(player)) {
            player.volume = Float(volume)
        }
        .onChange(of: rate) { if !boosting { player.applyPlaybackRate(speed) } }
        .onAppear {
            captureBrightnessBaseline()
            player.volume = Float(volume)
        }
        .onDisappear {
            endBoost()
            cancelAdjustment()
            restoreBrightnessIfUnchanged()
        }
    }

    private func touchSurface(landscape: Bool) -> some View {
        PhoneVideoGestures(landscape: landscape, tap: {
            if visible && ready { visible = false } else { reveal() }
        }, doubleTap: {
            if ready { togglePlay(); reveal() }
        }, hold: { pressed in
            if !pressed { endBoost(); return }
            guard adjustment?.isActive != true,
                  ready, !seeking, !ended, phase == .active, player.timeControlStatus == .playing,
                  player.rate > 0, player.rate < 2 else { return }
            boosting = true
            player.rate = 2
        }, adjust: { gesturePhase, kind, translation, height in
            adjust(gesturePhase, kind: kind, translation: translation, height: height)
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func endBoost() {
        guard boosting else { return }
        boosting = false
        if player.rate == 2, player.timeControlStatus != .paused { player.rate = player.defaultRate }
        if visible { hideToken = UUID() }
    }

    private func reveal() {
        visible = true
        hideToken = UUID()
    }

    private func adjust(
        _ gesturePhase: PhonePlayerAdjustmentPhase,
        kind: PhonePlayerAdjustmentKind,
        translation: CGPoint,
        height: CGFloat
    ) {
        switch gesturePhase {
        case .began:
            guard ready, phase == .active, panel == nil else { return }
            endBoost()
            if kind == .brightness, originalBrightness == nil {
                captureBrightnessBaseline()
            }
            adjustmentStartValue = kind == .brightness ? currentScreenBrightness() : Double(player.volume)
            adjustmentToken = UUID()
            adjustment = PhonePlayerAdjustment(kind: kind, value: adjustmentStartValue, isActive: true)
        case .changed:
            guard let current = adjustment, current.kind == kind, current.isActive else { return }
            let value = PhonePlayerGesturePolicy.adjustedValue(
                initial: adjustmentStartValue,
                translationY: translation.y,
                height: height
            )
            applyAdjustment(kind, value: value)
            adjustmentToken = UUID()
            adjustment = PhonePlayerAdjustment(kind: kind, value: value, isActive: true)
        case .ended:
            guard let current = adjustment, current.kind == kind, current.isActive else { return }
            let value = PhonePlayerGesturePolicy.adjustedValue(
                initial: adjustmentStartValue,
                translationY: translation.y,
                height: height
            )
            applyAdjustment(kind, value: value)
            adjustment = PhonePlayerAdjustment(kind: kind, value: value, isActive: false)
            scheduleAdjustmentDismissal()
        case .cancelled:
            guard var current = adjustment, current.kind == kind, current.isActive else { return }
            current.isActive = false
            adjustment = current
            scheduleAdjustmentDismissal()
        }
    }

    private func applyAdjustment(_ kind: PhonePlayerAdjustmentKind, value: Double) {
        let clamped = min(1, max(0, value))
        switch kind {
        case .brightness:
            setScreenBrightness(clamped)
            lastAppliedBrightness = clamped
        case .volume:
            volume = clamped
            player.volume = Float(clamped)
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
        adjustment = nil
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

    private func captureBrightnessBaseline() {
        originalBrightness = currentScreenBrightness()
        lastAppliedBrightness = nil
    }

    private func syncBrightnessBaselineOnActive() {
        if let lastAppliedBrightness,
           abs(currentScreenBrightness() - lastAppliedBrightness) <= 0.015 {
            return
        }
        captureBrightnessBaseline()
    }

    private func restoreBrightnessIfUnchanged() {
        guard let originalBrightness, let lastAppliedBrightness else { return }
        let current = currentScreenBrightness()
        if abs(current - lastAppliedBrightness) <= 0.015 {
            setScreenBrightness(originalBrightness)
        }
        self.originalBrightness = nil
        self.lastAppliedBrightness = nil
    }

    private var controls: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.78), .clear, .clear, .black.opacity(0.9)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Button { dismiss() } label: { icon("chevron.left") }
                        .accessibilityLabel(closeLabel)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                        if !subtitle.isEmpty {
                            Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    header()
                }
                .padding(.horizontal, 12).padding(.top, 4)
                Spacer(minLength: 0)
                VStack(spacing: 5) {
                    if ready && duration > 0 {
                        HStack(spacing: 12) {
                            Text(clock(seconds)).accessibilityIdentifier("playerElapsed")
                            Slider(value: $seconds, in: 0...duration) { editing in
                                seeking = editing
                                scrub(editing)
                                reveal()
                            }
                            .tint(.coral).accessibilityLabel("播放进度")
                            Text(clock(duration))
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
                    .frame(maxWidth: toolsWidth)
                    .background(.white.opacity(0.12), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.5).allowsHitTesting(false))
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
            }
            if ready {
                let paused = playbackStatus == .paused
                HStack(spacing: 34) {
                    if let previous { stepButton(previous, symbol: "backward.end.fill") }
                    Button { togglePlay(); reveal() } label: {
                        Image(systemName: ended ? "arrow.counterclockwise" : paused ? "play.fill" : "pause.fill")
                            .font(.title.weight(.semibold)).frame(width: 64, height: 64)
                            .background(.black.opacity(0.42), in: Circle())
                    }
                    .accessibilityLabel(ended ? "重播" : paused ? "播放" : "暂停")
                    if let next { stepButton(next, symbol: "forward.end.fill") }
                }
                .shadow(radius: 4)
            }
        }
        .buttonStyle(.plain)
        .tint(.white)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3.weight(.semibold))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private func stepButton(_ step: PhonePlayerStep, symbol: String) -> some View {
        Button { step.action(); reveal() } label: { icon(symbol) }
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
    let tap: () -> Void
    let doubleTap: () -> Void
    let hold: (Bool) -> Void
    let adjust: (
        PhonePlayerAdjustmentPhase,
        PhonePlayerAdjustmentKind,
        CGPoint,
        CGFloat
    ) -> Void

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
        pan.delegate = target
        view.addGestureRecognizer(single)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(press)
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.actions = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var actions: PhoneVideoGestures
        private var activeKind: PhonePlayerAdjustmentKind?
        init(_ actions: PhoneVideoGestures) { self.actions = actions }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if let pan = gesture as? UIPanGestureRecognizer {
                guard let window = pan.view?.window else { return false }
                let translation = pan.translation(in: window)
                let start = PhonePlayerGesturePolicy.startLocation(
                    location: pan.location(in: window),
                    translation: translation
                )
                return PhonePlayerGesturePolicy.kind(
                    startLocation: start,
                    size: window.bounds.size,
                    translation: translation,
                    isLandscape: actions.landscape
                ) != nil
            }
            guard let window = gesture.view?.window else { return false }
            return gesture.location(in: window).x > PhonePlayerGesturePolicy.minimumLeadingInset
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            (gestureRecognizer is UILongPressGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
                || (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UILongPressGestureRecognizer)
        }

        @objc func single() { actions.tap() }
        @objc func double() { actions.doubleTap() }
        @objc func press(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began: actions.hold(true)
            case .ended, .cancelled, .failed: actions.hold(false)
            default: break
            }
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard let window = gesture.view?.window else { return }
            let translation = gesture.translation(in: window)
            switch gesture.state {
            case .began:
                let start = PhonePlayerGesturePolicy.startLocation(
                    location: gesture.location(in: window),
                    translation: translation
                )
                guard let kind = PhonePlayerGesturePolicy.kind(
                    startLocation: start,
                    size: window.bounds.size,
                    translation: translation,
                    isLandscape: actions.landscape
                ) else { return }
                activeKind = kind
                actions.hold(false)
                actions.adjust(.began, kind, translation, window.bounds.height)
            case .changed:
                guard let activeKind else { return }
                guard actions.landscape else {
                    actions.adjust(.cancelled, activeKind, translation, window.bounds.height)
                    self.activeKind = nil
                    return
                }
                actions.adjust(.changed, activeKind, translation, window.bounds.height)
            case .ended:
                guard let activeKind else { return }
                if actions.landscape {
                    actions.adjust(.ended, activeKind, translation, window.bounds.height)
                } else {
                    actions.adjust(.cancelled, activeKind, translation, window.bounds.height)
                }
                self.activeKind = nil
            case .cancelled, .failed:
                guard let activeKind else { return }
                actions.adjust(.cancelled, activeKind, translation, window.bounds.height)
                self.activeKind = nil
            default:
                break
            }
        }
    }
}
