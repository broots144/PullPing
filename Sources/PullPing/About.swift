import AppKit
import PadinaDesignSystem
import SwiftUI

enum AboutInfo {
    static let kofi = URL(string: "https://ko-fi.com/roypadina")!
    static let github = URL(string: "https://github.com/roypadina/PullPing")!
}

// Custom About window (the standard panel's fixed-height credits box clipped the text).
@MainActor
enum AboutWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            w.title = "About PullPing"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let window { AccessoryWindows.shared.show(window) }
    }
}

struct AboutView: View {
    private let info = Bundle.main.infoDictionary ?? [:]

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)  // decorative; the title below names the app

            VStack(spacing: 2) {
                Text("PullPing").font(PDType.sentence)
                Text("Version \(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))")
                    .font(PDType.meta)
                    .foregroundStyle(Theme.look.secondaryInk)
                Button("Check for Updates…") { Updates.check() }.pdButton(tip: "Look for a newer version").padding(.top, 4)
            }

            VStack(spacing: 8) {
                Text("Made by Roy Padina").font(PDType.title)
                Text("I'm a software engineer from Israel who builds small, focused Mac tools to fix the little annoyances in my own day — then shares them free and open source.")
                Text("If this app saves you time, a coffee on Ko-fi keeps the next one coming. ☕")
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Link(destination: AboutInfo.kofi) {
                    Text("Support on Ko-fi ☕").frame(minWidth: 140)
                }
                .pdButton(.filled, tip: "Open ko-fi.com in the browser")

                Link(destination: AboutInfo.github) {
                    Text("GitHub").frame(minWidth: 70)
                }
                .pdButton(tip: "Open the source code in the browser")
            }

            Link("Report an issue", destination: AboutInfo.github.appendingPathComponent("issues"))
                .font(PDType.meta).foregroundStyle(Theme.look.accent)
            Button("PullPing Guide") { GuideWindow.showTour() }
                .buttonStyle(.plain)
                .font(PDType.meta).foregroundStyle(Theme.look.accent)
                .help("A short tour of the panel, accounts, notifications, the window, reminders and agents")

            Divider()

            VStack(spacing: 8) {
                Text("Have an idea, or want to help build it?").font(PDType.title)
                Text("Feature requests and pull requests are welcome. Ko-fi supporters go to the front of the queue.")
                    .font(PDType.meta)
                    .foregroundStyle(Theme.look.secondaryInk)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Link(destination: URL(string: "https://github.com/roypadina/PullPing/issues/new?template=feature_request.yml")!) {
                        Text("Request a feature").frame(minWidth: 120)
                    }
                    .pdButton(tip: "Open a form on GitHub")

                    Link(destination: URL(string: "https://github.com/roypadina/PullPing/blob/main/CONTRIBUTING.md")!) {
                        Text("Contribute").frame(minWidth: 90)
                    }
                    .pdButton(tip: "How to help, on GitHub")
                }
            }

            Text("© Roy Padina · MIT")
                .font(PDType.small)
                .foregroundStyle(Theme.look.secondaryInk)
        }
        .font(PDType.font(13)).foregroundStyle(Theme.look.ink)
        .padding(24)
        .frame(width: 380)
        .background(Theme.look.window)
        .environment(\.pdFloats, .system)
    }
}
