import SwiftUI

let tangerine = Color(red: 1, green: 0.53, blue: 0.19)
let night = Color(red: 0.042, green: 0.044, blue: 0.062)
let mist = Color(red: 0.77, green: 0.77, blue: 0.82)

struct Backdrop: View {
    var body: some View {
        LinearGradient(colors: [Color(white: 0.105), night], startPoint: .top, endPoint: .center)
            .ignoresSafeArea()
    }
}

struct GuideView: View {
    @State private var store = GuideStore()
    @State private var favorites = FavoritesStore()
    @State private var scroll = GridScroll()
    @Namespace private var detailFocus
    @State private var pendingChannel: Channel.ID?
    /// Channel a `zootv://play` link asked for; honoured once the guide knows it.
    @State private var linkedChannel: String?
    /// The show keeps playing underneath while the guide is open over it.
    @State private var playback: PlaybackModel?
    @State private var guideOverShow = false
    @FocusState private var focusedChannel: String?
    /// What the info panel describes. Tiles report focus into it so moving focus doesn't rebuild the grid.
    @State private var selection = GuideSelection()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    private let window: TimeInterval = 2 * 60 * 60

    var body: some View {
        let channels = orderedChannels
        ZStack {
            if let playback {
                PlaybackView(model: playback, channels: channels, guide: store.guide,
                             guideShown: guideOverShow, showGuide: openGuide, close: closePlayback)
            }
            if playback == nil || guideOverShow {
                grid(channels: channels).onExitCommand(perform: playback == nil ? nil : { guideOverShow = false })
            }
        }
        .task {
            while !Task.isCancelled {
                if scenePhase == .active {
                    await refreshGuide()
                }
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshGuide() } }
        }
        .onOpenURL { url in
            guard let id = DeepLink.channelID(from: url) else { return }
            pendingChannel = nil
            linkedChannel = id
        }
        .task(id: scenePhase == .active ? linkedChannel : nil) {
            guard scenePhase == .active, let id = linkedChannel else { return }
            let channel = await store.channel(forLink: id)
            guard !Task.isCancelled, linkedChannel == id else { return }
            linkedChannel = nil
            if let channel { store.detail = nil; watch(channel) }
        }
        .onChange(of: store.guide?.channels) { _, _ in
            if let playback, let current = channels.first(where: { $0.id == playback.channel.id }) {
                playback.channel = current
            }
            // The rail binding is nil during programme focus. A rename must not steal it.
            if !channels.contains(where: { $0.id == selection.channelID }) {
                focusChannel(channels.first?.id)
            }
        }
        .sheet(item: $store.detail, onDismiss: {
            defer { pendingChannel = nil }
            if let id = pendingChannel, let channel = channels.first(where: { $0.id == id }) { watch(channel) }
        }) { presented in
            TimelineView(.periodic(from: .now, by: 10)) { context in
                let now = context.date
                let programme = store.detail ?? presented
                let channel = store.guide?.channels.first { $0.id == programme.channelID }
                VStack(alignment: .leading, spacing: 32) {
                    ProgrammeInfo(programme: programme, timingAt: now, channel: channel, detail: true)
                    if !programme.isLive(at: now) {
                        Label(programme.end <= now ? "This program has ended. Catch-up playback is not available." : "Future programs can’t be started early.",
                              systemImage: "info.circle")
                            .font(.system(size: 24, weight: .medium)).foregroundStyle(mist)
                    }
                    HStack(spacing: 28) {
                        TVAction("Watch this channel live", "play.fill", id: "watchLive", tipAlignment: .topLeading) {
                            pendingChannel = channel?.id
                            store.detail = nil
                        }
                        .disabled(channel == nil)
                        .prefersDefaultFocus(true, in: detailFocus)
                        TVAction("Back to guide", "arrow.uturn.backward", id: "Back to guide") { store.detail = nil }
                    }.padding(.top, 40)
                }
                .focusScope(detailFocus)
                .frame(maxWidth: 1160, minHeight: 600, idealHeight: 700, maxHeight: 760, alignment: .leading)
                .padding(.horizontal, 72).padding(.vertical, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { Backdrop() }
            }
        }
    }

    private var orderedChannels: [Channel] {
        guard let guide = store.guide else { return [] }
        let ids = guide.channels.lazy.filter { favorites.isFavorite($0.id) }.map(\.id)
        return guide.orderedChannels(favorites: Set(ids))
    }

    private func refreshGuide() async {
        await store.refresh()
        guard let guide = store.guide else { return }
        // Posters are ready before focus reaches them, so scrolling never waits for one.
        await PosterLoader.shared.preload(guide.posters(for: orderedChannels, at: .now), maxPixels: GuidePoster.pixels(at: displayScale))
    }

    private func grid(channels: [Channel]) -> some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            VStack(alignment: .leading, spacing: 30) {
                header(context.date).focusSection()
                if let guide = store.guide {
                    guideBody(guide, channels: channels, now: context.date)
                } else if let error = store.error, !store.loading {
                    Spacer()
                    ContentUnavailableView {
                        Label("Couldn’t load channels", systemImage: "exclamationmark.triangle")
                    } description: { Text(error) } actions: {
                        retryGuide
                            .padding(.top, 60)
                    }
                    Spacer()
                } else {
                    Spacer()
                    ProgressView("Finding your channels…").tint(tangerine).frame(maxWidth: .infinity)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                // Dim, don't hide, the show playing underneath.
                if playback == nil { Backdrop() } else { night.opacity(0.91).ignoresSafeArea() }
            }
        }
    }

    private func watch(_ channel: Channel) {
        linkedChannel = nil
        guideOverShow = false
        if let playback {
            playback.watch(channel)
        } else {
            let model = PlaybackModel(channel: channel)
            playback = model
            model.tune(channel)
        }
    }

    private var retryGuide: some View {
        TVAction("Try again", "arrow.clockwise", id: "retryGuide", size: store.guide == nil ? 88 : 50) { Task { await refreshGuide() } }
    }

    private func focusChannel(_ id: String?) {
        let channels = orderedChannels
        let target = channels.first { $0.id == id } ?? channels.first
        if let target { selection.focus(channel: target.id) }
        focusedChannel = target?.id
    }

    private func closePlayback() {
        let channel = playback?.channel.id
        playback?.stop(); playback = nil; guideOverShow = false
        focusChannel(channel)
    }

    private func openGuide() {
        guideOverShow = true
        focusChannel(playback?.channel.id)
    }

    private func header(_ now: Date) -> some View {
        HStack(spacing: 22) {
            HStack(spacing: 0) {
                Text("Zoo").foregroundStyle(.white)
                Text("TV").foregroundStyle(tangerine)
            }
            .font(.system(size: 48, weight: .black, design: .rounded).italic()).tracking(-2.6)
            .fixedSize().accessibilityElement(children: .ignore).accessibilityLabel("ZooTV")
            Spacer()
            if let warning = store.error ?? favorites.syncError, store.guide != nil {
                let updated = store.error != nil ? store.lastSuccess.map { " Updated \($0.guideTime(relativeTo: now))." } ?? "" : ""
                Label(warning + updated, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 22)).foregroundStyle(tangerine).lineLimit(1)
                if store.error != nil {
                    if store.loading { ProgressView().tint(tangerine).frame(width: 50, height: 50) }
                    else { retryGuide }
                }
                Spacer()
            }
            Text(now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).fixedSize()
                .font(.system(size: 26, weight: .medium)).foregroundStyle(mist)
            Rectangle().fill(.white.opacity(0.28)).frame(width: 2, height: 28)
            Text(now.clock).fixedSize().font(.system(size: 32, weight: .bold).monospacedDigit())
        }.lineLimit(1)
    }

    private func guideBody(_ guide: Guide, channels: [Channel], now: Date) -> some View {
        // x = 0 is "now", so rows slide left as time passes, like a DVR guide; the rest scrolls horizontally.
        let lastEnd = guide.lastEnd ?? now
        return VStack(alignment: .leading, spacing: 24) {
            InfoPanel(guide: guide, now: now, selection: selection, defaultChannel: channels.first)
                .frame(maxWidth: 1540, alignment: .leading)
            GeometryReader { geometry in
                let labelWidth: CGFloat = 254, inset: CGFloat = 20, rowHeight: CGFloat = 106
                let rowGap: CGFloat = 9
                let viewport = max(400, geometry.size.width - labelWidth)
                // Two hours fill the visible width.
                let perSecond = (viewport - inset) / window
                let contentWidth = max(viewport, lastEnd.timeIntervalSince(now) * perSecond + inset * 2)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Text("CHANNELS").font(.system(size: 20, weight: .bold)).tracking(2.4)
                            .foregroundStyle(mist).padding(.leading, 20)
                            .frame(width: labelWidth, alignment: .leading)
                        TimeRuler(scroll: scroll, end: lastEnd, now: now, perSecond: perSecond, inset: inset, width: viewport)
                            .frame(width: viewport, height: 40, alignment: .leading).clipped()
                    }
                    .padding(.bottom, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.15)).frame(height: 1) }
                    ScrollView(.vertical) {
                        HStack(alignment: .top, spacing: 0) {
                            VStack(spacing: rowGap) {
                                ForEach(channels) { channel in
                                    Button { watch(channel) } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 12) {
                                                if !channel.number.isEmpty {
                                                    Text(channel.number).font(.system(size: 31, weight: .heavy, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                                                }
                                                if favorites.isFavorite(channel.id) {
                                                    Image(systemName: "star.fill").font(.system(size: 22)).accessibilityHidden(true)
                                                }
                                            }.foregroundStyle(.tint)
                                            Text(channel.name).font(.system(size: 24, weight: .semibold)).lineLimit(2)
                                        }
                                        .padding(.horizontal, 20)
                                        .frame(width: labelWidth, height: rowHeight, alignment: .leading)
                                    }
                                    .buttonStyle(TileStyle(fill: .clear, activeRow: {
                                        selection.channelID == channel.id && selection.programmeID != nil
                                    }) { selection.focus(channel: channel.id) })
                                    .focused($focusedChannel, equals: channel.id)
                                    .accessibilityIdentifier("channel-\(channel.number)")
                                    .accessibilityLabel("\(channel.displayName), \(favorites.isFavorite(channel.id) ? "Favorite, " : "")Watch live")
                                    .contextMenu {
                                        Button(favorites.isFavorite(channel.id) ? "Remove from Favorites" : "Add to Favorites",
                                               systemImage: favorites.isFavorite(channel.id) ? "star.slash" : "star") {
                                            favorites.toggle(channel.id)
                                            focusedChannel = channel.id
                                        }
                                    }
                                }
                            }
                            // One horizontal scroller for every row keeps them in step, like a real guide.
                            ScrollViewReader { proxy in
                                ScrollView(.horizontal) {
                                    VStack(alignment: .leading, spacing: rowGap) {
                                        ForEach(channels) { channel in
                                            GuideRow(channel: channel, schedule: guide.visible(on: channel, from: now, to: lastEnd),
                                                     unavailable: guide.scheduleUnavailable, now: now,
                                                     perSecond: perSecond, height: rowHeight, viewport: viewport - inset * 2,
                                                     selection: selection, scroll: scroll) { programme in
                                                if programme.isLive(at: Date()) { watch(channel) } else { store.detail = programme }
                                            }
                                            .equatable()
                                            .frame(width: contentWidth - inset * 2, height: rowHeight, alignment: .leading)
                                        }
                                    }
                                    .padding(.horizontal, inset)
                                    .id("guideStart")
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("grid")).minX } action: { scroll.x = -$0 }
                                }
                                .onChange(of: scroll.returnToStart) { _, _ in
                                    withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("guideStart", anchor: .leading) }
                                }
                                .coordinateSpace(.named("grid"))
                                .frame(width: viewport)
                                .mask(LinearGradient(stops: [.init(color: .white, location: 0.965), .init(color: .clear, location: 1)],
                                                     startPoint: .leading, endPoint: .trailing))
                            }
                        }
                        // Room for the focused tile's scale and shadow inside the clipped scroll area.
                        .padding(.vertical, 16).padding(.leading, 30)
                    }.padding(.leading, -30)
                }
                // Back first returns a scrolled guide to now, then to the show; otherwise tvOS handles it.
                .onExitCommand(perform: !scroll.scrolled && playback == nil ? nil : {
                    if scroll.scrolled { backToNow() } else { guideOverShow = false }
                })
            }
        }
    }

    private func backToNow() {
        scroll.returnToStart.toggle()
        focusChannel(selection.channelID)
    }
}

/// One channel's programmes. Equatable so focus changes elsewhere in the guide skip rebuilding its tiles.
private struct GuideRow: View, Equatable {
    let channel: Channel
    let schedule: [Programme]
    let unavailable: Bool
    let now: Date
    let perSecond: CGFloat
    let height: CGFloat
    let viewport: CGFloat
    let selection: GuideSelection
    let scroll: GridScroll
    let open: (Programme) -> Void
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.channel == b.channel && a.unavailable == b.unavailable && a.schedule == b.schedule && a.now == b.now && a.perSecond == b.perSecond
            && a.height == b.height && a.viewport == b.viewport
    }
    var body: some View {
        // Only build tiles from a little behind the screen to a few screens ahead; rebuilt as scrolling moves on.
        let low = CGFloat(scroll.chunk - 2) * 1000, high = CGFloat(scroll.chunk + 5) * 1000
        ZStack(alignment: .leading) {
            if schedule.isEmpty {
                Text(unavailable ? "Schedule unavailable" : "No schedule published").font(.system(size: 25)).foregroundStyle(mist)
                    .padding(.horizontal, 24).frame(width: viewport, height: height, alignment: .leading)
                    .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(schedule) { programme in
                let begin = max(programme.start, now)
                let left = begin.timeIntervalSince(now) * perSecond
                let span = programme.end.timeIntervalSince(begin) * perSecond
                let width = max(1, span - min(9, span * 0.15))
                if left < high && left + width > low {
                    let live = programme.isLive(at: now)
                    // tvOS centres a focused view wider than the screen, so only the start of a long
                    // programme takes focus; the tile's background still spans its full length.
                    let focusWidth = min(width, viewport * 0.75)
                    Button { open(programme) } label: {
                        Group {
                            if focusWidth >= 72 {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(programme.displayTitle).font(.system(size: 27, weight: .semibold))
                                    ViewThatFits(in: .horizontal) {
                                        Text("\(programme.start.clock) – \(programme.end.clock)")
                                        Text(programme.start.clock)
                                        Color.clear.frame(height: 1)
                                    }
                                    .font(.system(size: 22, weight: .medium).monospacedDigit())
                                    .opacity(0.76)
                                }
                                .padding(.horizontal, focusWidth >= 145 ? 22 : 10)
                            } else if focusWidth >= 24 {
                                Image(systemName: "ellipsis").font(.system(size: 14)).frame(maxWidth: .infinity)
                            } else {
                                Color.clear
                            }
                        }
                        .lineLimit(1)
                        .frame(width: focusWidth, height: height, alignment: .leading)
                        .clipped()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(TileStyle(fill: live ? Color(red: 0.195, green: 0.142, blue: 0.136) : .white.opacity(0.068),
                                           extent: width) {
                        selection.focus(programme: programme)
                    })
                    .accessibilityIdentifier("\(live ? "live" : "future")-\(channel.number)-\(programme.start.timeIntervalSince1970)")
                    .accessibilityLabel("\(channel.displayName), \(programme.displayTitle), \(programme.timingLabel(at: now)), \(programme.start.guideTime(relativeTo: now)) to \(programme.end.clock)")
                    .accessibilityHint(live ? "Watch live" : "Show program details")
                    .padding(.leading, left)
                }
            }
        }
    }
}

/// The programme (or channel) the info panel describes.
@MainActor @Observable final class GuideSelection {
    private(set) var programmeID: Programme.ID?
    private(set) var channelID: String?
    func focus(programme: Programme) { programmeID = programme.id; channelID = programme.channelID }
    func focus(channel: String) { programmeID = nil; channelID = channel }
}

/// Only this part of the guide observes focus, so moving the remote doesn't redraw every row.
private struct InfoPanel: View {
    let guide: Guide
    let now: Date
    let selection: GuideSelection
    let defaultChannel: Channel?
    var body: some View {
        let channel = guide.channels.first { $0.id == selection.channelID } ?? defaultChannel
        let programme = channel.flatMap { guide.preview(on: $0, focusedID: selection.programmeID, at: now) }
        HStack(spacing: 32) {
            if let channel {
                GuidePoster(url: programme?.artworkURL, channel: channel)
                    .id(programme?.artworkURL)
                if let programme {
                    ProgrammeInfo(programme: programme, timingAt: now, channel: channel)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(channel.name).font(.system(size: 58, weight: .bold)).lineLimit(1)
                        Text("No program information").font(.system(size: 28)).foregroundStyle(mist)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Only the focused listing owns a poster task. SwiftUI cancels it on identity changes.
private struct GuidePoster: View {
    let url: URL?
    let channel: Channel
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?
    private static let height: CGFloat = 216
    static func pixels(at scale: CGFloat) -> Int { Int(height * scale) }

    init(url: URL?, channel: Channel) {
        self.url = url; self.channel = channel
        _image = State(initialValue: url.flatMap(PosterLoader.shared.cached))
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [tangerine.opacity(0.30), .white.opacity(0.05)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image {
                Image(decorative: image, scale: scale).resizable().scaledToFill()
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "play.tv.fill").font(.system(size: 34))
                    Text(channel.number).font(.system(size: 40, weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.5)
                }.foregroundStyle(tangerine).padding(12)
            }
        }
        .frame(width: Self.height * 2 / 3, height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("guidePoster")
        .accessibilityLabel(image == nil ? channel.displayName : "Program poster")
        .task(id: url) {
            guard let url else { return }
            let loaded = try? await PosterLoader.shared.poster(url, maxPixels: Self.pixels(at: scale))
            if !Task.isCancelled { image = loaded }
        }
    }
}

/// The same programme hierarchy on the guide, detail sheet and video overlay.
struct ProgrammeInfo: View {
    let programme: Programme
    /// Only browsing surfaces need a live or upcoming label.
    let timingAt: Date?
    let channel: Channel?
    var detail = false

    var body: some View {
        let preview = timingAt != nil && !detail
        VStack(alignment: .leading, spacing: detail ? 22 : 7) {
            HStack(spacing: 18) {
                if let timingAt {
                    HStack(spacing: 8) {
                        if programme.isLive(at: timingAt) { Circle().frame(width: 10, height: 10) }
                        Text(programme.timingLabel(at: timingAt)).font(.system(size: 19, weight: .heavy)).tracking(1.3)
                    }
                    .padding(.horizontal, 13).padding(.vertical, 5)
                    .foregroundStyle(night)
                    .background(tangerine, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .fixedSize()
                }
                if let channel {
                    HStack(spacing: 9) {
                        if !channel.number.isEmpty {
                            Text(channel.number).monospacedDigit().fixedSize().foregroundStyle(timingAt == nil ? tangerine : .white)
                        }
                        Text(channel.name)
                    }.fontWeight(.semibold)
                    Circle().frame(width: 5, height: 5).foregroundStyle(mist)
                }
                if let timingAt, preview, let minutes = programme.minutesLeft(at: timingAt) {
                    Text("\(programme.start.clock) – \(programme.end.clock)  ·  \(minutes) min left")
                        .monospacedDigit().foregroundStyle(mist).layoutPriority(1)
                } else if preview {
                    Text("Starts \(programme.start.formatted(.dateTime.weekday(.wide).hour().minute()))")
                        .monospacedDigit().foregroundStyle(mist).layoutPriority(1)
                } else {
                    let start = detail ? programme.start.formatted(.dateTime.weekday(.wide).hour().minute()) : programme.start.clock
                    Text("\(start) – \(programme.end.clock)").monospacedDigit().foregroundStyle(mist).layoutPriority(1)
                }
            }
            .font(.system(size: 25, weight: .medium)).lineLimit(1)
            Text(programme.displayTitle)
                .font(.system(size: detail ? 76 : 60, weight: .bold))
                .lineLimit(detail ? 3 : 1).minimumScaleFactor(0.75)
                .layoutPriority(1)
                .accessibilityIdentifier(preview ? "guidePreviewTitle" : "programmeTitle")
            if detail {
                let summary = Text(programme.summary.isEmpty ? "No description is available for this program." : programme.summary)
                    .font(.system(size: 31)).lineSpacing(6)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .vertical) {
                    summary
                    ScrollView { summary.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 20) }
                        .scrollIndicators(.visible)
                        .focusable()
                }
            } else if !programme.summary.isEmpty {
                Text(programme.summary)
                    .font(.system(size: 27)).lineSpacing(3)
                    .foregroundStyle(.white.opacity(0.85)).lineLimit(preview ? 3 : 2)
            }
        }
    }
}

/// Horizontal scroll position of the guide grid. Kept outside view state so scrolling only redraws the time ruler.
@MainActor @Observable final class GridScroll {
    var x: CGFloat = 0 {
        didSet {
            // Ignore small overscroll at the leading edge.
            if (x > 30) != scrolled { scrolled = x > 30 }
            if Int(x / 1000) != chunk { chunk = Int(x / 1000) }
        }
    }
    private(set) var scrolled = false
    /// Which 1000-point stretch is on screen; rows only build tiles near it.
    private(set) var chunk = 0
    /// An explicit scroll request works even for a single-channel lineup.
    var returnToStart = false
}

/// Half-hour labels that follow the grid's horizontal scroll.
private struct TimeRuler: View {
    let scroll: GridScroll
    let end: Date
    let now: Date
    let perSecond: CGFloat
    let inset: CGFloat
    let width: CGFloat
    var body: some View {
        let ticks = Guide.rulerTicks(now: now, end: end, offset: scroll.x, width: width, inset: inset, pointsPerSecond: perSecond)
        ZStack(alignment: .leading) {
            ForEach(ticks, id: \.self) { tick in
                HStack(spacing: 10) {
                    Capsule().fill(mist.opacity(0.55)).frame(width: 2, height: 16)
                    Text(tick.guideTime(relativeTo: now)).font(.system(size: 23, weight: .semibold).monospacedDigit()).foregroundStyle(mist)
                }.offset(x: inset + tick.timeIntervalSince(now) * perSecond - scroll.x)
            }
        }
    }
}

/// Only the channel rail scales on focus. Programme tiles keep their time boundaries.
struct TileStyle: ButtonStyle {
    var fill: Color
    /// Width the tile's background spans when it is wider than the focusable label.
    var extent: CGFloat?
    var activeRow: () -> Bool = { false }
    var onFocus: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration, fill: fill, extent: extent, activeRow: activeRow, onFocus: onFocus)
    }
    private struct Tile: View {
        let configuration: Configuration
        let fill: Color
        let extent: CGFloat?
        let activeRow: () -> Bool
        let onFocus: () -> Void
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? night : .white)
                .tint(focused ? night : tangerine)
                .background(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(focused ? AnyShapeStyle(LinearGradient(colors: [Color(red: 1, green: 0.68, blue: 0.29), tangerine],
                                                                    startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(fill))
                        .overlay {
                            if !focused && activeRow() {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(tangerine, lineWidth: 3)
                            }
                        }
                        .frame(width: extent)
                }
                .scaleEffect(configuration.isPressed ? 0.98 : focused && extent == nil ? 1.04 : 1)
                .shadow(color: tangerine.opacity(focused ? 0.20 : 0), radius: 15, y: 4)
                .zIndex(focused ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: focused)
                .onChange(of: focused, initial: true) { _, focused in if focused { onFocus() } }
        }
    }
}
