import SwiftUI

private final class CountUpClock: ObservableObject {
    let start = Date()
    @Published var finished = false
}

struct UsageCountUp<Content: View>: View {
    let animate: Bool
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var animation = CountUpClock()

    var body: some View {
        if animate && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: animation.finished)) { frame in
                let t = min(1, max(0, frame.date.timeIntervalSince(animation.start) / 0.5))
                content(animation.finished ? 1 : 1 - pow(1 - t, 3))
            }
            .task {
                // AppKit can skip the last scheduled frame. Commit the exact final value.
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !Task.isCancelled { animation.finished = true }
            }
        } else {
            content(1)
        }
    }
}
