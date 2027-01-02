import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI
import UIKit

/// One button, and what it is hearing.
struct ListenTab: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Settings.self) private var settings
    @Environment(HandoffPresenter.self) private var handoff
    @Environment(WatchArrivals.self) private var watch
    @Environment(MacLink.self) private var mac
    @State private var isExplaining = false

    private var isLive: Bool { engine.state != .idle }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.wide) {
                    dial
                    if isLive { controls } else { lengths }
                    problem
                    if isLive, let current = engine.currentSession { Notepad(folder: engine.store.directory(for: current.id)) { engine.mediaElapsed } }
                    if !isLive { arrivals }
                    if !words.isEmpty { transcript }
                    if !isLive { finished }
                }
                .frame(maxWidth: Space.readingWidth)
                .padding(.horizontal, Space.card).padding(.vertical, Space.large)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background { Wash(isLive ? .listening : .calm) }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("What Is Recorded", systemImage: "info.circle") { isExplaining = true } }
            }
            .sheet(isPresented: $isExplaining) { MicrophoneScopeExplanation() }
        }
    }

    private var title: String {
        switch engine.state {
        case .idle: "Listen"
        case .recording: "Listening"
        case .paused: engine.awaitingManualResume ? "Interrupted" : "Paused"
        case .stopping: "Saving"
        }
    }

    // MARK: The button

    private var dial: some View {
        VStack(spacing: Space.wide) {
            Button { isLive ? engine.stop() : engine.start() } label: {
                ZStack {
                    // Grows with the voice, so it can be seen from across a table that
                    // it is hearing something.
                    Circle().fill(Palette.ink.opacity(0.08)).overlay { Circle().strokeBorder(Palette.ink.opacity(0.10), lineWidth: 1) }.frame(width: 188, height: 188).scaleEffect(isLive ? 1 + CGFloat(engine.micLevel.squareRoot()) * 0.22 : 1)
                        .animation(.easeOut(duration: 0.14), value: engine.micLevel)
                    VStack(spacing: 8) {
                        Image(systemName: isLive ? "stop.fill" : "waveform").font(.system(size: 44, weight: .medium)).contentTransition(.symbolEffect(.replace))
                        Text(isLive ? "Stop" : "Listen").font(.title3.weight(.semibold))
                    }
                    .foregroundStyle(Palette.paper).frame(width: 164, height: 164)
                    // The satin of the ribbon, under clear glass.
                    .background(LinearGradient(colors: [Palette.slate, Palette.ink], startPoint: .topTrailing, endPoint: .bottomLeading), in: Circle())
                    .glassEffect(.clear.interactive(), in: Circle())
                    .shadow(color: .black.opacity(0.25), radius: 24, y: 14)
                }
            }
            .buttonStyle(.plain).disabled(engine.state == .stopping)
            .accessibilityLabel(isLive ? "Stop recording" : "Start recording")
            .sensoryFeedback(.start, trigger: isLive) { _, now in now }
            .sensoryFeedback(.stop, trigger: isLive) { _, now in !now }

            if isLive {
                VStack(spacing: 4) {
                    Text(formatDuration(engine.mediaElapsed)).font(.system(size: 52, weight: .light, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                    if let left = engine.remaining { Text("\(formatDuration(left)) left").font(.subheadline).monospacedDigit().foregroundStyle(Palette.quiet) }
                    if engine.pausedDuration >= 1 { Text("\(formatDuration(engine.pausedDuration)) paused").font(.subheadline).monospacedDigit().foregroundStyle(Palette.attention) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, Space.large)
    }

    private var controls: some View {
        GlassEffectContainer(spacing: Space.medium) {
            HStack(spacing: Space.medium) {
                Button { if engine.markCurrentMoment(source: .phone) { UIImpactFeedbackGenerator(style: .medium).impactOccurred() } } label: {
                    Label(engine.currentMarkers.isEmpty ? "Mark" : "Mark (\(engine.currentMarkers.count))", systemImage: "bookmark").frame(maxWidth: .infinity)
                }
                Button { engine.state == .paused ? engine.resume() : engine.pause() } label: {
                    Label(engine.state == .paused ? "Resume" : "Pause", systemImage: engine.state == .paused ? "play.fill" : "pause.fill").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.glass).controlSize(.large).disabled(engine.state == .stopping)
        }
    }

    private var lengths: some View {
        VStack(spacing: Space.small) {
            Picker("Stop by itself", selection: Binding(get: { settings.autoStopAfter ?? 0 }, set: { engine.setAutoStop($0 == 0 ? nil : $0) })) {
                Text("Listens until I stop it").tag(TimeInterval(0))
                Text("Stops after 15 minutes").tag(TimeInterval(900))
                Text("Stops after 30 minutes").tag(TimeInterval(1_800))
                Text("Stops after 1 hour").tag(TimeInterval(3_600))
                Text("Stops after 2 hours").tag(TimeInterval(7_200))
                Text("Stops after 4 hours").tag(TimeInterval(14_400))
            }
            .pickerStyle(.menu).buttonStyle(.glass).controlSize(.large)
            Text("Keeps listening with the screen locked.").font(.footnote).foregroundStyle(Palette.quiet)
        }
    }

    @ViewBuilder private var problem: some View {
        if let error = engine.lastError {
            HStack(alignment: .firstTextBaseline) {
                Label(error, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Palette.attention).frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss") { engine.dismissLastError() }
            }
            .card()
        } else if let notice = engine.trackNotice, engine.state.isActive {
            VStack(alignment: .leading, spacing: Space.small) {
                Label(notice.title, systemImage: "mic.slash").font(.body.weight(.medium)).foregroundStyle(Palette.attention)
                Text(notice.advice).font(.subheadline).foregroundStyle(Palette.quiet)
                Button("It\u{2019}s Fine") { engine.dismissTrackNotice() }
            }
            .frame(maxWidth: .infinity, alignment: .leading).card()
        } else if let status = engine.statusMessage { Text(status).font(.footnote).foregroundStyle(Palette.quiet) }
    }

    // MARK: From the watch, and to the Mac

    @ViewBuilder private var arrivals: some View {
        if !watch.arriving.isEmpty {
            VStack(alignment: .leading, spacing: Space.medium) {
                Label("From your Apple Watch", systemImage: "applewatch").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.quiet)
                ForEach(watch.arriving) { one in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(one.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.body.weight(.medium))
                        if let of = one.of {
                            ProgressView(value: Double(one.have), total: Double(max(1, of)))
                            HStack {
                                Text("\(one.have) of \(of) parts here").font(.footnote).foregroundStyle(Palette.quiet)
                                Spacer()
                                if one.isStuck(at: .now) {
                                    Menu("Go On Without the Rest") {
                                        Section("\(of - one.have) of \(of) parts are missing. If they come later, they are added.") { Button("Make a Recording Now") { watch.useWhatArrived(one.id) } }
                                    }
                                    .font(.footnote)
                                }
                            }
                        } else { Text("Still listening. \(one.have) \(one.have == 1 ? "part" : "parts") here already.").font(.footnote).foregroundStyle(Palette.quiet) }
                    }
                }
            }
            .card()
        }
        MacStatusCard()
    }

    // MARK: Words

    private var words: [TranscriptSegment] { engine.transcription.displaySegments }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            ForEach(words) { TranscriptRow(segment: $0) }
        }
        .card()
    }

    @ViewBuilder private var finished: some View {
        if settings.chatGPTHandoffEnabled, let id = handoff.lastFinishedSessionID, let session = engine.sessions.first(where: { $0.id == id }), !session.transcript.isEmpty { RecordScreenHandoff(session: session) }
    }
}

/// Where things stand with the Mac, in one line and one button.
struct MacStatusCard: View {
    @Environment(MacLink.self) private var mac
    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if mac.mac == nil {
            if !engine.sessions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Let your Mac do the hard part", systemImage: "macbook.and.iphone").font(.body.weight(.semibold))
                    Text("It can write down, tell people apart and pick out what was promised, then send that back here. On your Mac, open Scribe, Settings, Intelligence, and choose Pair iPhone.")
                        .font(.subheadline).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true)
                }
                .card()
            }
        } else if case .idle = mac.status, mac.waiting == 0 { EmptyView() } else {
            VStack(alignment: .leading, spacing: Space.small) {
                HStack {
                    Label(words, systemImage: "macbook.and.iphone").font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.small)
                    if case .failed = mac.status { Button("Try Again") { mac.sync(isAsked: true) } } else if case .idle = mac.status { Button("Send Now") { mac.sync(isAsked: true) } } else { ProgressView() }
                }
                if case .sending(_, let fraction) = mac.status { ProgressView(value: fraction) }
            }
            .card()
        }
    }

    private var words: String {
        switch mac.status {
        case .idle: "\(mac.waiting) \(mac.waiting == 1 ? "recording" : "recordings") to send to \(mac.mac?.name ?? "your Mac")"
        case .looking: "Looking for \(mac.mac?.name ?? "your Mac")"
        case .sending(let id, _): "Sending “\(engine.sessions.first { $0.id == id }?.title ?? "a recording")”"
        case .collecting: "Collecting what your Mac found"
        case .failed(let why): why
        }
    }
}
