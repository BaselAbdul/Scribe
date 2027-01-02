import SwiftUI

/// One button. Everything else waits until it has been pressed.
struct ListenScreen: View {
    @Environment(WatchListener.self) private var listener
    @Environment(WatchDelivery.self) private var delivery
    @State private var isChoosing = false

    var body: some View {
        if listener.isActive { LiveScreen() } else { ready }
    }

    private var ready: some View {
        ScrollView {
            VStack(spacing: 10) {
                Button { Task { await listener.start() } } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "waveform").font(.system(size: 34, weight: .medium))
                        Text("Listen").font(.system(size: 17, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 96)
                }
                .buttonStyle(PorcelainButtonStyle(radius: 32))
                // Finger and thumb together, for a hand that is holding something.
                .handGestureShortcut(.primaryAction)
                .accessibilityHint("Starts recording with this watch")

                Button { isChoosing = true } label: {
                    HStack {
                        Image(systemName: "timer")
                        Text(listener.limit.title)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 15))
                }
                .buttonStyle(.glass)
                .accessibilityLabel("How long: \(listener.limit.title)")

                if let problem = listener.problem {
                    Button { listener.dismissProblem() } label: { Text(problem).font(.footnote).foregroundStyle(.primary).multilineTextAlignment(.leading) }.buttonStyle(.plain).accessibilityHint("Dismisses this")
                } else if let ending = listener.lastEnding { ended(ending) }
                sending
            }
            // The dots for the pages are on the right, and do not belong on the button.
            .padding(.leading, 4).padding(.trailing, 8)
        }
        .containerBackground(for: .navigation) { WatchWash() }
        .navigationTitle("Scribe")
        .sheet(isPresented: $isChoosing) { LengthPicker() }
    }

    private func ended(_ note: ListenNote) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("\(WatchLink.formatDuration(note.duration)) recorded", systemImage: "checkmark.circle.fill").font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
            if note.ending != .stopped { Text(note.ending.words).font(.footnote).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What is still on the watch, and that it is safe there.
    @ViewBuilder private var sending: some View {
        let waiting = delivery.recordings.filter { $0.sent < $0.made }
        if let first = waiting.first {
            VStack(alignment: .leading, spacing: 4) {
                Text(waiting.count == 1 ? "Going to your iPhone" : "\(waiting.count) recordings going to your iPhone").font(.footnote)
                ProgressView(value: Double(waiting.reduce(0) { $0 + $1.sent }), total: Double(max(1, waiting.reduce(0) { $0 + $1.made }))).tint(WatchPalette.porcelain)
                Text("Kept safe here until it arrives.").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).id(first.id)
        } else if listener.lastEnding != nil {
            Label("On your iPhone", systemImage: "iphone").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// While it listens.
struct LiveScreen: View {
    @Environment(WatchListener.self) private var listener
    @Environment(\.isLuminanceReduced) private var isDim

    var body: some View {
        TimelineView(.periodic(from: .now, by: isDim ? 60 : 1)) { context in
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: listener.state == .listening ? "record.circle.fill" : listener.state == .starting ? "circle.dotted" : "pause.circle").font(.system(size: 12, weight: .semibold))
                        .symbolEffect(.pulse, isActive: listener.state == .listening && !isDim)
                    Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(isDim ? .secondary : .primary)
                }
                Text(WatchLink.formatDuration(listener.clock?.elapsed(at: context.date) ?? 0))
                    .font(.system(size: 44, weight: .light, design: .rounded)).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
                    .foregroundStyle(isDim ? .secondary : .primary)
                if let left = listener.clock?.remaining(at: context.date) {
                    Button { listener.addTime() } label: { Text("\(WatchLink.formatDuration(left)) left, add 15 min").font(.system(size: 13)).monospacedDigit() }
                        .buttonStyle(.plain).foregroundStyle(left <= 60 ? .primary : .secondary).accessibilityLabel("\(Int(left / 60)) minutes left. Add 15 minutes")
                }
                // With the wrist down the screen is seen by everybody else, so it shows
                // no more than a clock would.
                if !isDim { bars }
                if let problem = listener.problem { Text(problem).font(.footnote).foregroundStyle(.primary).multilineTextAlignment(.center) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .containerBackground(for: .navigation) { if isDim { WatchPalette.eigengrau } else { WatchWash(isListening: true) } }
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Mark", systemImage: "bookmark") { listener.mark() }.accessibilityLabel("Mark this moment")
                Button("Stop", systemImage: "stop.fill") { listener.stop() }.controlSize(.large).buttonStyle(.glassProminent).tint(WatchPalette.porcelain).foregroundStyle(WatchPalette.eigengrau).handGestureShortcut(.primaryAction)
                Button(listener.state == .paused ? "Resume" : "Pause", systemImage: listener.state == .paused ? "play.fill" : "pause.fill") {
                    listener.state == .paused ? listener.resume() : listener.pause()
                }
            }
        }
    }

    private var title: String {
        switch listener.state {
        case .idle, .starting: "Starting"
        case .listening: listener.marks.isEmpty ? "Listening" : "Listening, \(listener.marks.count) marked"
        case .paused: "Paused"
        case .interrupted: "Waiting for the microphone"
        }
    }

    private var bars: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<15, id: \.self) { index in
                let distance = abs(Double(index) - 7) / 7
                Capsule().fill(listener.state == .listening ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .frame(width: 3, height: 3 + CGFloat(listener.level) * 24 * (1 - distance * 0.75))
            }
        }
        .frame(height: 28).animation(.easeOut(duration: 0.18), value: listener.level).accessibilityHidden(true)
    }
}

struct LengthPicker: View {
    @Environment(WatchListener.self) private var listener
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(ListenLimit.allCases) { limit in
                Button { listener.limit = limit; dismiss() } label: {
                    HStack {
                        Text(limit.title)
                        Spacer()
                        if listener.limit == limit { Image(systemName: "checkmark").foregroundStyle(WatchPalette.porcelain) }
                    }
                }
                .accessibilityAddTraits(listener.limit == limit ? .isSelected : [])
            }
            .navigationTitle("Listen for")
        }
    }
}

/// The dark of closed eyes, and the logo's ribbon in it, for the glass to bend. It comes
/// forward while the watch is listening.
struct WatchWash: View {
    var isListening = false

    var body: some View {
        ZStack {
            WatchPalette.eigengrau
            Ribbon().environment(\.colorScheme, .dark).frame(width: 150, height: 290).rotationEffect(.degrees(14)).offset(x: 34).blur(radius: 5).opacity(isListening ? 0.34 : 0.20)
        }
    }
}

/// The one thing to press, in the porcelain of the logo's tile.
struct PorcelainButtonStyle: ButtonStyle {
    var radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .foregroundStyle(WatchPalette.eigengrau)
            .background(LinearGradient(colors: [.white, Color(white: 0.80)], startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.9), lineWidth: 1).mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center)) }
            .scaleEffect(configuration.isPressed ? 0.96 : 1).opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
