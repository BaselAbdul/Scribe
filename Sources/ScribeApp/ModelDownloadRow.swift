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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(fetcher.isInstalled ? "Ready." : "\(detail) \(fetcher.set.formattedSize) from huggingface.co, once.").quiet().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.medium)
                if fetcher.isInstalled {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.ink).accessibilityLabel("Ready")
                } else if fetcher.fraction != nil {
                    Button("Cancel") { fetcher.cancel() }
                } else {
                    Button("Download") { fetcher.start(then: then) }.accessibilityLabel("Download for \(title)")
                }
            }
            if let fraction = fetcher.fraction {
                HStack { ProgressView(value: fraction).tint(Palette.ink); Text("\(Int(fraction * 100))%").quiet().monospacedDigit() }
            }
            if let problem = fetcher.problem { Text(problem).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
