import AppKit
import HuddleCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Diagnostics.runIfRequested() { NSApp.terminate(nil); return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    // Closing the window doesn't stop a send in progress; the menu bar icon stays.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if SendEngine.isUpdating { return .terminateNow }   // installing a new version: it carries on after relaunch
        guard let model = MainActor.assumeIsolated({ self.model }), MainActor.assumeIsolated({ model.engine.isRunning }) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Texts are still going out"
        alert.informativeText = "If you quit now, Huddle pauses this send. Next time you open it, you can press Resume."
        alert.addButton(withTitle: "Keep Sending")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}

@main
struct HuddleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Huddle", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 940, minHeight: 620)
                .onAppear { delegate.model = model; Snapshotter.runIfRequested(model: model) }
        }
        .defaultSize(width: 1100, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Reminder") { model.selection = .compose; model.draft.step = 0 }.keyboardShortcut("n")
            }
        }

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            Image(systemName: model.engine.isRunning ? "paperplane.fill" : "person.3.fill")
        }

        Settings {
            SettingsView().environment(model).frame(width: 560, height: 620)
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) var model
    @Environment(\.openWindow) var openWindow

    var body: some View {
        if let c = model.engine.campaign {
            Text(c.name)
            Text("\(model.engine.counts.succeeded) of \(model.engine.counts.total) went through")
            if !model.engine.statusLine.isEmpty { Text(model.engine.statusLine) }
            Divider()
            if model.engine.isRunning { Button("Pause") { model.engine.pause() } }
            if model.engine.isPaused { Button("Resume") { model.engine.resume() } }
        } else {
            Text("Nothing sending")
        }
        Divider()
        Button("Open Huddle") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("Quit Huddle") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct RootView: View {
    @Environment(AppModel.self) var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selection) {
                Section {
                    Label("New Reminder", systemImage: "square.and.pencil").tag(SidebarItem.compose)
                    if model.engine.hasActive {
                        Label {
                            HStack {
                                Text(model.engine.isRunning ? "Sending" : (model.engine.campaign?.status == .scheduled ? "Scheduled" : "Current Send"))
                                Spacer()
                                Text("\(model.engine.counts.done)/\(model.engine.counts.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: model.engine.isRunning ? "paperplane.fill" : "paperplane")
                        }
                        .tag(SidebarItem.activity)
                    }
                    Label {
                        HStack {
                            Text("Fix Failed Texts")
                            Spacer()
                            if !model.failed.isEmpty {
                                Text("\(model.failed.count)").font(.caption.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 6).background(.red, in: Capsule())
                            }
                        }
                    } icon: { Image(systemName: "exclamationmark.arrow.circlepath") }
                    .tag(SidebarItem.fixFailed)
                    Label("History", systemImage: "clock.arrow.circlepath").tag(SidebarItem.history)
                    Label("Replies", systemImage: "bubble.left.and.bubble.right").tag(SidebarItem.replies)
                    Label("People", systemImage: "person.2").tag(SidebarItem.people)
                }
                Section {
                    Label("Settings & Setup", systemImage: "gearshape").tag(SidebarItem.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) { HealthFooter().padding(10) }
        } detail: {
            VStack(spacing: 0) {
                if let banner = model.banner {
                    BannerView(text: banner) { model.banner = nil }.padding([.horizontal, .top], 16)
                }
                switch model.selection ?? .compose {
                case .compose: ComposeView()
                case .activity: if let c = model.engine.campaign { ActivityView(campaignID: c.id) } else { ComposeView() }
                case .fixFailed: FixFailedView()
                case .history: HistoryView()
                case .people: PeopleView()
                case .settings: SettingsView()
                case .replies: RepliesInboxView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .sheet(isPresented: $model.showSetup) { SetupView(isSheet: true).environment(model).frame(width: 620, height: 640) }
        .alert(item: Binding(get: { model.engine.alert }, set: { model.engine.alert = $0 })) { a in
            Alert(title: Text(a.title), message: Text(a.message), dismissButton: .default(Text("OK")))
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

/// Small "is everything ready?" line at the bottom of the sidebar.
struct HealthFooter: View {
    @Environment(AppModel.self) var model

    var body: some View {
        let p = model.permissions
        let ready = p.messagesHistory && p.contacts
        Button { model.selection = .settings } label: {
            HStack(spacing: 6) {
                Image(systemName: ready ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ready ? .green : .orange)
                Text(ready ? "Ready to send" : "Finish setup").font(.caption)
                Spacer()
            }
        }
        .buttonStyle(.plain)
    }
}
