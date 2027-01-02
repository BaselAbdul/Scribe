import ScribeTranscribe
import ScribeUI
import SwiftUI

/// Says what a download is for, how big it is and where it comes from, and does nothing
/// until it is asked.
@MainActor
struct ModelDownloadRow: View {
    var title: String
    var detail: String
    var fetcher: ModelFetcher
    var then: @MainActor () -> Void = {}
    /// Something that can be done without.
    var skip: (@MainActor () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.sized(14, weight: .semibold))
                    Text(fetcher.isInstalled ? "Ready." : "\(detail) \(fetcher.set.formattedSize) from \(fetcher.set.host), once.").quiet().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.medium)
                if fetcher.isInstalled {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.ink).accessibilityLabel("Ready")
                } else if fetcher.fraction != nil {
                    Button("Cancel") { fetcher.cancel() }
                } else {
                    if let skip { Button("Skip", action: skip).buttonStyle(.textLink).font(.sized(12)).accessibilityLabel("Skip \(title)") }
                    Button("Download") { fetcher.start(then: then) }.accessibilityLabel("Download for \(title)")
                }
            }
            if let fraction = fetcher.fraction {
                HStack { ProgressView(value: fraction).tint(Palette.ink); Text("\(Int(fraction * 100))%").quiet().monospacedDigit() }
            }
            if let problem = fetcher.problem { Text(problem).font(.sized(12, weight: .medium)).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
