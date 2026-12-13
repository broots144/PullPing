import AppKit
import SwiftUI

/// Names the app on every pop-up (the Padina apps' pop-ups look alike): its icon and name, top left.
struct PopupSourceTag: View {
    static var iconOverride: NSImage?  // render tests: the repo's AppIcon.icns (a test runner has no app icon)
    static let name = "PullPing"

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: Self.iconOverride ?? NSApp.applicationIconImage).resizable().interpolation(.high)
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)
            // Fixed colour: `.secondary` would turn into a dim tint inside a signal-coloured row.
            Text(Self.name).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .fixedSize()
        }
    }

    /// The "·" between the tag and the row's first item.
    static func dot(_ size: CGFloat) -> some View {
        Text("·").font(.system(size: size, weight: .semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
    }

    /// The thin rule between the tag and the row's first item (Capsule).
    static func divider(_ height: CGFloat) -> some View {
        Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: height).accessibilityHidden(true)
    }
}
