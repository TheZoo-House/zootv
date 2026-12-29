import SwiftUI
import AVKit

@MainActor @Observable final class PlaybackModel {
    let player = AVPlayer()
    var channel: Channel
    var error: String?
    private(set) var session = PlaybackSession()
    var buffering: Bool { session.buffering }
    var hasPicture = false
    var needsResume: Bool { session.phase == .paused && player.currentItem == nil }
    private var tunedURL: URL?
    private var endObservers: [NSObjectProtocol] = []
    private var statusObservation: NSKeyValueObservation?
    private var timeObservation: NSKeyValueObservation?
    private var timeout: Task<Void, Never>?
    private var subtitleTask: Task<Void, Never>?
    /// WebVTT tracks of the current item; nil hides the Subtitles control.
    private(set) var subtitles: (group: AVMediaSelectionGroup, options: [AVMediaSelectionOption])?
    private(set) var subtitlesOn = UserDefaults.standard.bool(forKey: "subtitlesOn")
    init(channel: Channel) {
        self.channel = channel
        // The viewer's On/Off choice must win over system caption defaults.
        player.appliesMediaSelectionCriteriaAutomatically = false
    }

    isolated deinit { stop() }

    // Explicit Watch / Top Shelf actions always return a paused viewer to live TV.
    func watch(_ requested: Channel) {
        if channel.id != requested.id || tunedURL != requested.streamURL ||
            session.phase == .paused || session.phase == .stopped || error != nil {
            tune(requested)
        } else {
            channel = requested
        }
    }

    /// `automatic` re-tunes after a stall or failure keep the retry budget; viewer tunes reset it.
    func tune(_ channel: Channel, automatic: Bool = false) {
        stop()
        session.begin(automatic: automatic)
        let generation = session.id
        self.channel = channel
        error = nil; hasPicture = false
        // Keep AVPlayer's default read-ahead: a cap below Tunarr's 4 s HLS segment length stalls on every network hiccup.
        tunedURL = channel.streamURL
        let item = AVPlayerItem(url: channel.streamURL)
        let identity = ObjectIdentifier(item)
        let started = ContinuousClock.now
        // Status and terminal notifications can race. Both must charge the same retry budget.
        let itemFailed: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, let current = self.player.currentItem, ObjectIdentifier(current) == identity,
                      let recovery = self.session.fail(session: generation, earlyEnd: started.duration(to: .now) < .seconds(30))
                else { return }
                self.recover(recovery, message)
            }
        }
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: item, queue: nil) { _ in
                itemFailed("The live stream ended. Try tuning in again.")
            }
            endObservers.append(token)
        }
        statusObservation = item.observe(\.status, options: [.new]) { item, _ in
            if item.status == .failed { itemFailed("This channel could not play. Check your connection and try again.") }
        }
        timeObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self, self.session.id == generation else { return }
                switch status {
                case .playing:
                    guard self.session.phase != .paused,
                          self.session.receive(.playing, session: generation) else { return }
                    self.timeout?.cancel(); self.timeout = nil
                case .waitingToPlayAtSpecifiedRate:
                    guard self.session.phase != .paused,
                          self.session.receive(.waiting, session: generation) else { return }
                    self.armTimeout(generation)
                default: break
                }
            }
        }
        player.replaceCurrentItem(with: item)
        armTimeout(generation)
        player.play()
        subtitleTask = Task { [weak self] in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  !Task.isCancelled, let self, self.session.id == generation else { return }
            // AVFoundation lists a CEA-608 "CC" option for every HLS stream without CLOSED-CAPTIONS=NONE; Tunarr never sends 608.
            let options = group.options.filter { $0.mediaType == .subtitle }
            guard !options.isEmpty else { return }
            self.subtitles = (group, options)
            self.applySubtitles()
        }
    }
    func toggleSubtitles() {
        subtitlesOn.toggle()
        UserDefaults.standard.set(subtitlesOn, forKey: "subtitlesOn")
        applySubtitles()
    }
    private func applySubtitles() {
        guard let (group, options) = subtitles, let item = player.currentItem else { return }
        let index = Subtitles.option(languages: options.map { $0.extendedLanguageTag ?? $0.locale?.identifier },
                                     preferred: Locale.preferredLanguages, enabled: subtitlesOn)
        item.select(index.map { options[$0] }, in: group)
    }
    func togglePause() {
        guard error == nil, session.phase != .stopped else { return }
        if needsResume { tune(channel); return }
        if session.phase != .paused {
            session.receive(.paused, session: session.id)
            timeout?.cancel(); timeout = nil
            player.pause()
        } else {
            session.receive(.waiting, session: session.id)
            armTimeout(session.id)
            player.play()
        }
    }
    private func armTimeout(_ generation: UUID) {
        guard timeout == nil else { return }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, let recovery = self.session.expire(session: generation) else { return }
            self.recover(recovery, "Playback is not responding. Check your connection and try again.")
        }
    }
    private func recover(_ recovery: PlaybackSession.Recovery, _ message: String) {
        if recovery == .retry { tune(channel, automatic: true) } else { fail(message) }
    }
    private func fail(_ message: String) {
        stop(); error = message
    }
    func scenePhaseChanged(_ phase: ScenePhase) {
        // Siri and other temporary overlays must keep the current stream and picture intact.
        if phase == .background { stop(background: true) }
        else if phase == .active, session.resumeOnActive, error == nil { tune(channel) }
    }
    func stop(background: Bool = false) {
        tunedURL = nil
        session.stop(background: background); hasPicture = false; subtitles = nil
        timeout?.cancel(); timeout = nil
        subtitleTask?.cancel(); subtitleTask = nil
        statusObservation?.invalidate(); statusObservation = nil
        timeObservation?.invalidate(); timeObservation = nil
        for token in endObservers { NotificationCenter.default.removeObserver(token) }
        endObservers.removeAll()
        player.pause(); player.replaceCurrentItem(with: nil)
    }
}

/// Full-screen video plus its info bar. Stays mounted while the guide is shown on top so the show keeps playing.
struct PlaybackView: View {
    let model: PlaybackModel
    let channels: [Channel]
    let guide: Guide?
    let guideShown: Bool
    let showGuide: () -> Void
    /// Stops the show and returns to the plain guide.
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var showInfo = false
    @FocusState private var controlsFocus: String?
    @State private var hideTask: Task<Void, Never>?

    private var controlsAvailable: Bool {
        !guideShown && scenePhase != .background && model.error == nil && !model.needsResume
    }
    private var canSurf: Bool { channels.contains { $0.id != model.channel.id } }
    private var videoState: String {
        if model.error != nil { return "Playback failed" }
        switch model.session.phase {
        case .paused: return "paused"
        case .stopped, .failed: return "stopped"
        case .playing where model.hasPicture: return "playing-\(model.channel.number)"
        default: return "buffering"
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            let generation = model.session.id
            NativePlayer(player: model.player, state: videoState) {
                if model.session.id == generation { model.hasPicture = true }
            }.id(generation).ignoresSafeArea().accessibilityHidden(guideShown || model.error != nil || model.needsResume)
            if !guideShown {
                if model.needsResume {
                    VStack(spacing: 26) {
                        Text(model.channel.name).font(.title.bold()).padding(.bottom, 56)
                        TVAction("Resume", "play.fill", id: "resumePlayback") { model.togglePause(); reveal() }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background { Backdrop() }
                } else if !showInfo && model.error == nil {
                    // Invisible focus target so Select/swipes can reveal controls. A custom style is required:
                    // tvOS draws a white highlight platter over focused `.plain` buttons.
                    Button { reveal() } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                        .buttonStyle(RemoteButtonStyle()).focusEffectDisabled()
                        .focused($controlsFocus, equals: "surface")
                        .accessibilityIdentifier("showControls")
                        .accessibilityLabel("Show channel controls")
                }
                if model.buffering {
                    VStack(spacing: 20) {
                        ProgressView().tint(tangerine)
                        Text("\(model.session.reconnecting ? "Reconnecting to" : "Tuning") \(model.channel.name)…").font(.headline)
                    }.padding(.horizontal, 60).padding(.vertical, 40).background(night.opacity(0.92), in: RoundedRectangle(cornerRadius: 24))
                }
                if let error = model.error {
                    VStack(spacing: 24) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 64)).foregroundStyle(tangerine)
                        Text("Unable to play").font(.title.bold())
                        Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        HStack(spacing: 30) {
                            TVAction("Retry", "arrow.clockwise", id: "retryPlayback") { model.tune(model.channel); reveal() }
                            TVAction("Guide", "square.grid.2x2.fill", id: "closePlayback") { close() }
                        }.padding(.top, 64)
                    }.frame(maxWidth: 900).padding(60).background(night.opacity(0.96), in: RoundedRectangle(cornerRadius: 28))
                } else if showInfo && !model.needsResume {
                    overlay.transition(.opacity)
                }
            }
        }
        .onChange(of: controlsAvailable, initial: true) { _, available in
            if available { reveal() } else { dismissControls() }
        }
        .onChange(of: voiceOver) { _, _ in if showInfo { reveal() } }
        .onDisappear { dismissControls() }
        .onChange(of: controlsFocus) { _, focus in
            if showInfo, focus != nil, focus != "surface" { reveal() }
        }
        .onExitCommand(perform: guideShown ? nil : {
            // Back hides visible controls first; a second press stops the show and returns to the guide.
            if showInfo && model.error == nil && !model.needsResume { hide() } else { close() }
        })
        .onMoveCommand { direction in
            guard controlsAvailable else { return }
            if !showInfo && canSurf && (direction == .up || direction == .down) {
                surf(direction == .up ? 1 : -1)
            } else {
                reveal()
            }
        }
        .onPlayPauseCommand {
            guard !guideShown, model.error == nil, scenePhase != .background else { return }
            model.togglePause()
            reveal()
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
    /// Keep the picture visible above the shared programme title and remote controls.
    private var overlay: some View {
        TimelineView(.everyMinute) { context in
            let current = guide?.now(on: model.channel, at: context.date)
            HStack(alignment: .bottom, spacing: 80) {
                VStack(alignment: .leading, spacing: 12) {
                    if let current {
                        ProgrammeInfo(programme: current, timingAt: nil, channel: model.channel)
                    } else {
                        HStack(spacing: 14) {
                            if !model.channel.number.isEmpty { Text(model.channel.number).monospacedDigit().fixedSize().foregroundStyle(tangerine) }
                            Text(model.channel.name)
                        }.font(.system(size: 44, weight: .bold)).lineLimit(1)
                        Text("No program information").font(.system(size: 27)).foregroundStyle(mist)
                    }
                    if model.session.phase == .paused {
                        Label("Paused", systemImage: "pause.fill").font(.callout.bold()).foregroundStyle(tangerine)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 24) {
                    TVAction("Previous channel", "chevron.left", id: "previousChannel", focus: $controlsFocus) { surf(-1) }
                        .disabled(!canSurf)
                    TVAction("Guide", "square.grid.2x2.fill", id: "backToGuide", focus: $controlsFocus) { showGuide() }
                    // Always present so the row doesn't shift when the track list loads; dimmed until a track exists.
                    TVAction(model.subtitlesOn ? "Subtitles On" : "Subtitles Off",
                            model.subtitlesOn ? "captions.bubble.fill" : "captions.bubble", id: "subtitles", focus: $controlsFocus) {
                        model.toggleSubtitles(); reveal()
                    }.disabled(model.subtitles == nil)
                    TVAction("Next channel", "chevron.right", id: "nextChannel", focus: $controlsFocus, tipAlignment: .topTrailing) { surf(1) }
                        .disabled(!canSurf)
                }.fixedSize()
            }
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .background {
                VStack(spacing: 0) {
                    Spacer()
                    // Short fade, then near-solid behind the text so bright scenes stay readable.
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: night.opacity(0.84), location: 0.52),
                                           .init(color: night.opacity(0.99), location: 1)],
                                   startPoint: .top, endPoint: .bottom).frame(height: 620)
                }.ignoresSafeArea().allowsHitTesting(false)
            }
        }
    }
    private func surf(_ step: Int) {
        guard canSurf, let first = channels.first else { return }
        let next = channels.neighbor(of: model.channel.id, step: step) ?? first
        model.tune(next)
        reveal()
    }
    private func dismissControls() {
        hideTask?.cancel()
        hideTask = nil
        showInfo = false
        controlsFocus = nil
    }
    private func reveal() {
        guard controlsAvailable else { return }
        if !showInfo {
            withAnimation(.easeOut(duration: 0.2)) { showInfo = true }
            controlsFocus = "backToGuide"
        }
        hideTask?.cancel()
        guard model.session.phase != .paused, !voiceOver else { return }
        hideTask = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            if controlsAvailable && model.session.phase != .paused { hide() }
        }
    }
    private func hide() {
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.3)) { showInfo = false }
        controlsFocus = "surface"
    }
}

/// Native tvOS action with a name that appears when remote focus rests on it.
struct TVAction: View {
    let title: String
    let symbol: String
    let id: String
    let focus: FocusState<String?>.Binding?
    let size: CGFloat
    let tipAlignment: Alignment
    let action: () -> Void
    @FocusState private var localFocus: String?
    @State private var showTitle = false

    init(_ title: String, _ symbol: String, id: String, focus: FocusState<String?>.Binding? = nil,
         size: CGFloat = 88, tipAlignment: Alignment = .top, action: @escaping () -> Void) {
        self.size = size
        self.tipAlignment = tipAlignment
        self.title = title; self.symbol = symbol; self.id = id; self.focus = focus; self.action = action
    }

    var body: some View {
        let target = focus ?? $localFocus
        let focused = target.wrappedValue == id
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .font(.system(size: size * 0.37, weight: .semibold))
                .foregroundStyle(focused ? night : .white)
                .frame(width: size, height: size)
                .background(focused ? tangerine : Color.white.opacity(0.14), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(focused ? 0 : 0.20), lineWidth: 1.5) }
        }
        .buttonStyle(RemoteButtonStyle()).focusEffectDisabled()
        .accessibilityIdentifier(id)
        .focused(target, equals: id)
        .scaleEffect(focused ? 1.1 : 1)
        .animation(.easeOut(duration: 0.16), value: focused)
        .overlay(alignment: tipAlignment) {
            if focused && showTitle {
                Text(title).font(.system(size: 24, weight: .semibold)).fixedSize()
                    .foregroundStyle(.white).shadow(color: .black, radius: 4, y: 1)
                    .offset(y: -51).transition(.opacity)
            }
        }
        .task(id: focused) {
            showTitle = false
            guard focused else { return }
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            withAnimation(.easeOut(duration: 0.16)) { showTitle = true }
        }
    }
}

private struct RemoteButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.42)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
    }
}

// AVPlayerLayer avoids AVPlayerViewController taking over tvOS focus/modal accessibility.
private struct NativePlayer: UIViewRepresentable {
    let player: AVPlayer
    let state: String
    let onReady: () -> Void
    func makeUIView(context: Context) -> PlayerSurface {
        let view = PlayerSurface()
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "liveVideo"
        view.accessibilityLabel = "Live video"
        view.videoLayer.videoGravity = .resizeAspect
        view.videoLayer.player = player
        view.onReady = onReady
        view.observeReadiness()
        return view
    }
    func updateUIView(_ view: PlayerSurface, context: Context) {
        view.videoLayer.player = player
        view.accessibilityValue = state
        view.onReady = onReady
    }
    static func dismantleUIView(_ view: PlayerSurface, coordinator: ()) {
        view.observation?.invalidate()
        view.videoLayer.player = nil
        view.onReady = nil
    }
}

private final class PlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var onReady: (() -> Void)?
    var observation: NSKeyValueObservation?
    func observeReadiness() {
        observation = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            if ready { Task { @MainActor [weak self] in self?.onReady?() } }
        }
    }
}
