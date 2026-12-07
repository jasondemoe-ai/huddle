import AppKit
import SwiftUI

/// Developer aid: `HUDDLE_SNAPSHOT_DIR=/path` makes Huddle photograph its own window on each screen,
/// save PNGs there, and quit. Needs no Screen Recording permission (it only draws its own window).
@MainActor
enum Snapshotter {
    static func runIfRequested(model: AppModel) {
        guard let dir = ProcessInfo.processInfo.environment["HUDDLE_SNAPSHOT_DIR"] else { return }
        let size = ProcessInfo.processInfo.environment["HUDDLE_SNAPSHOT_SIZE"]?.split(separator: "x").compactMap { Double($0) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 400 }) else { return }
            if let size, size.count == 2 { window.setContentSize(NSSize(width: size[0], height: size[1])) }
            if let event = ProcessInfo.processInfo.environment["HUDDLE_SNAPSHOT_EVENT"] {
                if let list = model.lists.first { model.setSource(.list(list.id)) }
                model.draft.eventName = event
                model.dropSkippedFromSelection()
            }
            let screens: [(String, SidebarItem)] = [("compose", .compose), ("activity", .activity), ("fixFailed", .fixFailed), ("history", .history), ("replies", .replies),
                                                    ("people", .people), ("settings", .settings)]
            for (name, item) in screens {
                model.selection = item
                try? await Task.sleep(for: .seconds(1.5))
                save(window, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
            for step in 1...2 {
                model.selection = .compose
                model.draft.step = step
                try? await Task.sleep(for: .seconds(1.2))
                save(window, to: URL(fileURLWithPath: dir).appendingPathComponent("compose-step\(step + 1).png"))
            }
            NSApp.terminate(nil)
        }
    }

    static func save(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
