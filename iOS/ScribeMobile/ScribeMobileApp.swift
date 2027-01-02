import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI
import UIKit

/// The iOS app.
///
/// The engine and the hand-off presenter live in `AppObjects` rather than in
/// `@State` here. They used to be `@State`, which was right while a window
/// appearing was the only way this process could come to life; the watch remote
/// added a second way in — a `sendMessage` from the wrist launches this app into
/// the background, where no scene is ever created — and both entry points have
/// to reach the same recorder.
@main
struct ScribeMobileApp: App {

    @State private var engine = AppObjects.engine
    @State private var handoff = AppObjects.handoff

    /// Activated here, in the initialiser, and not from a view.
    ///
    /// This is the earliest point that runs on every launch, which is the only
    /// place a `WCSessionDelegate` can be installed and still catch the message
    /// that caused the launch. A `.task` on the root view would have been tidier
    /// and would have worked for every case except a background wake — that is,
    /// except the case the watch app exists for.
    init() {
        // iOS paints these red by itself, which would be the only colour on the screen.
        let bar = UITabBarAppearance()
        for item in [bar.stackedLayoutAppearance, bar.inlineLayoutAppearance, bar.compactInlineLayoutAppearance] {
            for state in [item.normal, item.selected] {
                state.badgeBackgroundColor = UIColor(Palette.ink)
                state.badgeTextAttributes = [.foregroundColor: UIColor(Palette.paper)]
            }
        }
        // One kind of headline everywhere.
        if let serif = UIFont.preferredFont(forTextStyle: .largeTitle).fontDescriptor.withDesign(.serif)?.withSymbolicTraits(.traitBold) {
            UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: UIFont(descriptor: serif, size: 32))]
        }
        UITabBar.appearance().standardAppearance = bar
        UITabBar.appearance().scrollEdgeAppearance = bar
        PhoneWatchLink.shared.start()
        ListeningPresence.shared.start()
        #if DEBUG
        BackgroundStartProbe.armIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(engine)
                .environment(engine.settings)
                .environment(handoff)
                .environment(PhoneLibrary.shared)
                .environment(WatchArrivals.shared)
                .environment(MacLink.shared)
        }
    }
}
