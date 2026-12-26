// PullPing demo: the app's REAL views over its own fake data. StatusPanelView (the status item popover) and NotificationContent (the top-right
// panel) are compiled from Sources/PullPing unchanged, as are Store, Fixtures, Attention and Theme; this file only draws them into bitmaps
// and composes the scenes. Nothing is ever shown on screen, no token or keychain is read, no network is touched, the installed app is never
// launched: the Store is the memory-only fixture store (Fixtures.sampleStore, persist: false).
import AppKit
import SwiftUI
import PadinaDesignSystem
import PullPingCore
@testable import PullPing

private let W = Demo.size.width, H = Demo.size.height

// MARK: - drawing a SwiftUI view into a bitmap the way a window would (AppKit controls included), transparent, at the kit's pixel scale

private final class ActiveWindow: NSWindow {  // controls draw their grey "inactive" look in a window that is not key; claim to be key
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// The status panel is a List (AppKit table) with a Picker and a Menu: ImageRenderer cannot draw those, so host the view in a borderless window
/// and cacheDisplay it, as the app's own ScreenshotRenderTests do.
@MainActor private func capture<V: View>(_ view: V, size: CGSize) -> CGImage {
    func settle(_ seconds: Double) { RunLoop.current.run(until: Date(timeIntervalSinceReferenceDate: CFAbsoluteTimeGetCurrent() + seconds)) }
    let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark).environment(\.controlActiveState, .key))
    let w = ActiveWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: .darkAqua)
    w.isOpaque = false; w.backgroundColor = .clear
    w.contentView = host
    host.frame = CGRect(origin: .zero, size: size)
    settle(0.5)
    host.layoutSubtreeIfNeeded()
    settle(0.5)  // the table fills its rows on the next run-loop turns
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * Demo.scale).rounded()), pixelsHigh: Int((size.height * Demo.scale).rounded()),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep.cgImage!
}

private func context(_ w: Int, _ h: Int) -> CGContext {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}

/// The panel is opaque: its corners are cut here, as the popover cuts them.
private func scaled(_ img: CGImage, by k: CGFloat, radius: CGFloat) -> CGImage {
    let c = context(Int((CGFloat(img.width) * k).rounded()), Int((CGFloat(img.height) * k).rounded()))
    let all = CGRect(x: 0, y: 0, width: c.width, height: c.height), r = radius * Demo.scale
    c.addPath(CGPath(roundedRect: all, cornerWidth: r, cornerHeight: r, transform: nil)); c.clip()
    c.draw(img, in: all)
    return c.makeImage()!
}

/// Centre (points, y-down) of the light pixels in the top-right corner of the notification panel: the Dismiss (xmark) button.
private func dismissButtonCenter(_ img: CGImage) -> CGPoint {
    let c = context(img.width, img.height)
    c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    let p = c.data!.assumingMemoryBound(to: UInt8.self), bpr = c.bytesPerRow
    var (minX, maxX, minY, maxY) = (Int.max, 0, Int.max, 0)
    for y in 0..<Int(34 * Demo.scale) {
        for x in (img.width - Int((24 + 24) * Demo.scale))..<(img.width - Int(24 * Demo.scale)) {  // the card's last 24 pt, inside the 24 pt inset
            let o = y * bpr + x * 4
            if p[o + 3] > 200, Int(p[o]) + Int(p[o + 1]) + Int(p[o + 2]) > 3 * 100 {  // the Island's grey xmark on black
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
    }
    return CGPoint(x: CGFloat(minX + maxX) / 2 / Demo.scale, y: CGFloat(minY + maxY) / 2 / Demo.scale)
}

// MARK: - fake data: the app's own Fixtures (generic "octo-org" repos, accounts "Personal" / "Work"), trimmed so the panel shows every section

/// Fixtures.swift sampleStore: one pull request or issue per bucket. Keep five: mine with changes requested + failed CI (PR_2), mine approved and
/// ready to merge (PR_1), my issue with a new comment (I_1), someone else's pull request awaiting my review (PR_3, the one that "arrives"), and mine
/// waiting on CI (PR_11, in the collapsed Waiting on Others group).
@MainActor private func makeStore(arrived: Bool) -> Store {
    let store = Fixtures.sampleStore()
    let keep: Set<String> = arrived ? ["PR_2", "PR_1", "I_1", "PR_3", "PR_11"] : ["PR_2", "PR_1", "I_1", "PR_11"]
    store.mutateAutomationFile { file in  // Handle with Agent on: its button leads the cards and the notification
        (file.enabled, file.findSessions, file.handler.enabled) = (true, false, true)
        file.targets = [LaunchTarget(id: "terminal", name: "Terminal", launcher: .terminal)]
    }
    let now = Date()  // only ever compared with Store.now a few ms later: "just now" / "now" come out the same on every render
    store.setTracked { state in
        state.prs = state.prs.filter { keep.contains($0.key) }
        // EventEngine.swift:78: a direct review request is recorded with an empty summary, so the panel reads "carol asked you to review".
        state.prs["PR_3"]?.events[0].summary = ""
        if arrived {
            // Poller.swift:216 / Store.handle: the poll that delivered the request stamps lastPollAt (header "Updated just now", Theme.swift:128),
            // and the request itself is as old as that poll (row "carol requested your review · now", Theme.swift:119).
            state.lastPollAt = [Fixtures.personal.id: now, Fixtures.work.id: now]
            state.prs["PR_3"]?.events[0].at = now
            state.prs["PR_3"]?.updatedAt = now
        }
    }
    return store
}

// MARK: - status item: StatusItem.swift render() = the packaged template glyph (Assets/icons/menubar@2x.png), then the count when > 0

private func glyphSlot(_ width: CGFloat) -> String {  // reserves the glyph's width in the kit's status item; the glyph is drawn over it
    var s = ""
    while (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width < width { s += " " }
    return s
}

private let glyph: CGImage = {  // tinted like a menu bar template image
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PULLPING_ASSETS"]! + "/menubar@2x.png")
    let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
    let ctx = context(img.width, img.height)
    let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
    ctx.draw(img, in: r); ctx.setBlendMode(.sourceIn); ctx.setFillColor(CGColor(gray: 1, alpha: 0.95)); ctx.fill(r)
    return ctx.makeImage()!
}()
private let glyphSize: CGFloat = 18  // menubar.png is 18x18 pt; NSStatusBarButton imagePosition .imageLeading, a few points before the title

@MainActor private func drawBar(_ c: Canvas, count: Int, active: Bool = false) -> CGRect {
    let text = count > 0 ? "\(count)" : ""  // StatusItem.swift: button.title = store.badgeCount > 0 ? "\(store.badgeCount)" : ""
    let f = c.menuBar(app: StatusItem(text: glyphSlot(glyphSize + (count > 0 ? 4 : 0)) + text), appActive: active)
    c.draw(glyph, in: CGRect(x: f.minX + 8, y: (Demo.barHeight - glyphSize) / 2, width: glyphSize, height: glyphSize))
    return f
}

// MARK: - scenes

@MainActor func pullPingScenes() -> [Scene] {
    (PDApp.name, PDApp.icon) = ("PullPing", NSImage(contentsOfFile: ProcessInfo.processInfo.environment["PULLPING_ASSETS"]! + "/AppIcon.icns"))  // this binary has no app icon
    let calm = makeStore(arrived: false), busy = makeStore(arrived: true)
    let before = calm.badgeCount, after = busy.badgeCount  // Store.badgeCount: what needs me (review requests, changes requested, new comments...)

    // The panel the app shows when PR_3's review request arrives: Store.show(_:) builds the model from the event, the style (alert: Settings
    // default for the Review requested reason, stays until acted on) and the account label.
    let pr3 = busy.tracked.prs["PR_3"]!
    let alert = busy.settings.needStyle(.toReview) == .alert
    let model = PanelModel(pr: pr3, events: pr3.events, alert: alert, account: busy.login(for: pr3),
                           actions: busy.handlerActions(pr3, event: pr3.events.last, scenario: nil))
    // The Island draws its own card, shadow and transparent inset: capture the panel's whole frame (`AlertStyle.panelSize`).
    let note = capture(NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }),
                       size: model.style.panelSize)
    // NotificationPanels.frame: 12 pt margin, top right; the card sits `inset` in from the frame's sides, at its top.
    let noteOrigin = CGPoint(x: W - 12 - model.style.panelSize.width + model.style.inset, y: Demo.barHeight + 12)
    let dismiss = dismissButtonCenter(note)
    let dismissAt = CGPoint(x: noteOrigin.x + dismiss.x, y: noteOrigin.y + dismiss.y)

    // The status item popover (StatusPanelView.size, 430 x 680 pt), once per scope. @AppStorage reads the panel's saved account: register it in memory only.
    let panelKey = DefaultsKey.panelAccount
    UserDefaults.standard.register(defaults: [panelKey: ""])
    let allImage = capture(StatusPanelView(store: busy), size: StatusPanelView.size)
    UserDefaults.standard.register(defaults: [panelKey: Fixtures.work.id.uuidString])
    let workImage = capture(StatusPanelView(store: busy), size: StatusPanelView.size)
    UserDefaults.standard.register(defaults: [panelKey: ""])

    // 680 pt is taller than the 600 pt canvas: draw it at 0.7, clear of the caption pill (the canvas is a scaled-down desktop anyway).
    let k: CGFloat = 0.7, radius: CGFloat = 16
    let popAll = scaled(allImage, by: k, radius: radius), popWork = scaled(workImage, by: k, radius: radius)
    let popSize = CGSize(width: CGFloat(popAll.width) / Demo.scale, height: CGFloat(popAll.height) / Demo.scale)
    let item = Canvas(background: nil).menuBar(app: StatusItem(text: glyphSlot(glyphSize + 4) + "\(after)"))
    let popOrigin = CGPoint(x: min(item.midX - popSize.width / 2, W - popSize.width - 8), y: Demo.barHeight + 6)  // NSPopover under the item, 6 pt gap
    func inPopover(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: popOrigin.x + x * k, y: popOrigin.y + y * k) }
    // StatusPanelView header, points in the unscaled panel (measured on the capture): the "Work N" segment of the account picker.
    let workSegment = inPopover(289, 22)
    let itemCenter = CGPoint(x: item.midX, y: Demo.barHeight / 2)

    // 1. the status item: the count of what needs me (before the review request)
    let s1 = Scene(name: "menu bar", duration: 2.2, caption: "A count of pull requests that need you") { _ in
        let c = Canvas()
        _ = drawBar(c, count: before)
        return c.image
    }

    // 2. the review request arrives: the count goes up and a panel fades in (NotificationPanels.add: 0.25 s fade, no slide); an alert stays until
    //    acted on. A click on its xmark dismisses it (NotificationPanels.remove: 0.15 s fade).
    let arrive = 0.40, click2 = 2.05
    let path2 = CursorPath(start: CGPoint(x: W * 0.46, y: H * 0.50), moves: [.init(t0: 1.35, t1: 1.90, to: dismissAt)], clicks: [click2])
    let s2 = Scene(name: "arrives", duration: 3.0, caption: "A review request arrives as a panel that stays") { t in
        let c = Canvas()
        _ = drawBar(c, count: t >= arrive ? after : before)
        let a = ramp(t, arrive, arrive + 0.25) * (1 - ramp(t, click2, click2 + 0.15))
        if a > 0 { c.draw(note, at: noteOrigin, alpha: CGFloat(a)) }  // no kit material: the Island card is opaque
        let click = path2.click(t)
        c.cursor(at: path2.position(t), alpha: CGFloat(ramp(t, 1.30, 1.50)), press: click.press, pulse: click.pulse)
        return c.image
    }

    // 3. a click on the icon opens the popover (StatusItem.togglePopover): To Review / Your Pull Requests / Mentions, Assigned & Reminders with status chips; the cursor then heads for "Work"
    let open3 = 0.90
    let path3 = CursorPath(start: dismissAt, moves: [.init(t0: 0.10, t1: 0.75, to: itemCenter), .init(t0: 2.05, t1: 2.75, to: workSegment)],
                           clicks: [open3])
    let s3 = Scene(name: "panel", duration: 3.4, caption: "What needs you first, with whose turn it is") { t in
        let c = Canvas()
        let opened = t >= open3
        _ = drawBar(c, count: after, active: opened)
        if opened { c.panel(popAll, at: popOrigin, radius: radius, alpha: CGFloat(ramp(t, open3, open3 + 0.12))) }
        let click = path3.click(t)
        c.cursor(at: path3.position(t), alpha: 1, press: click.press, pulse: click.pulse)
        return c.image
    }

    // 4. the account picker: "Work" shows only that account's pull requests (StatusPanelView.accountPicker); a click outside closes the popover
    let pick = 0.35, away = 1.95
    let path4 = CursorPath(start: workSegment, moves: [.init(t0: 1.35, t1: 1.85, to: CGPoint(x: W * 0.30, y: H * 0.60))], clicks: [pick, away])
    let s4 = Scene(name: "accounts", duration: 2.8, caption: "Switch between your personal and work accounts") { t in
        let c = Canvas()
        let open = 1 - ramp(t, away, away + 0.12)
        _ = drawBar(c, count: after, active: open > 0)
        if open > 0 { c.panel(t >= pick ? popWork : popAll, at: popOrigin, radius: radius, alpha: CGFloat(open)) }
        let click = path4.click(t)
        c.cursor(at: path4.position(t), alpha: CGFloat(1 - ramp(t, away + 0.15, away + 0.40)), press: click.press, pulse: click.pulse)
        return c.image
    }
    return [s1, s2, s3, s4]
}

@main struct PullPingDemo {
    @MainActor static func main() { Demo.run(scenes: pullPingScenes()) }
}
