import SwiftUI
import TVServices

@main struct ZooTVApp: App {
    var body: some Scene {
        WindowGroup { GuideView().preferredColorScheme(.dark) }
    }
}

@MainActor @Observable final class GuideStore {
    private var state = GuideRefresh()
    private var request: Task<Void, Never>?
    var guide: Guide? { state.guide }
    var error: String? { state.warning }
    var lastSuccess: Date? { state.lastSuccess }
    var loading: Bool { request != nil }
    var detail: Programme?

    func refresh() async {
        if let request { return await request.value }
        let task = Task {
            defer { request = nil }
            do {
                let loaded = try await GuideClient().load()
                try Task.checkCancellation()
                state.record(.success(loaded), at: Date())
                if let detail {
                    self.detail = guide?.listing(id: detail.id, on: detail.channelID)
                }
                TVTopShelfContentProvider.topShelfContentDidChange()
            } catch is CancellationError {
            } catch {
                state.record(.failure(error), at: Date())
            }
        }
        request = task
        await task.value
    }

    func channel(forLink id: String) async -> Channel? {
        // Top Shelf loads independently and may know about a new channel first.
        if let cached = guide?.channels.first(where: { $0.id == id }) { return cached }
        if let request {
            await request.value
            if let channel = guide?.channels.first(where: { $0.id == id }) { return channel }
        }
        guard !Task.isCancelled else { return nil }
        await refresh()
        return guide?.channels.first { $0.id == id }
    }
}

extension Date {
    var clock: String { formatted(date: .omitted, time: .shortened) }
    func guideTime(relativeTo now: Date) -> String {
        Calendar.current.isDate(self, inSameDayAs: now) ? clock : formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
