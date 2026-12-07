import HuddleCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) var model
    @AppStorage("myPhone") private var myPhone = ""
    @AppStorage("contactsGroup") private var contactsGroup = "Men's Group"
    @AppStorage("startHour") private var startHour = 8
    @AppStorage("endHour") private var endHour = 20
    @AppStorage("defaultPacing") private var defaultPacing = "Normal"
    @State private var showSetup = false

    var allSet: Bool {
        let p = model.permissions
        return p.messagesHistory && p.contacts && p.accounts != nil && p.accountsError == nil && p.hasIMessage
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if allSet && !showSetup {
                    Card {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.seal.fill").font(.title2).foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Everything's set up").font(.headline)
                                Text("Huddle can send through Messages, see delivery and replies, and add people to Contacts.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Show details") { showSetup = true }.controlSize(.small)
                        }
                    }
                } else {
                    SetupView(isSheet: false)
                }
                IPhoneSendingCard()
                Card(title: "Preferences", systemImage: "slider.horizontal.3") {
                    Form {
                        TextField("My cell number (for test texts)", text: $myPhone)
                        TextField("Contacts group for people you text", text: $contactsGroup)
                        Picker("Don't send before", selection: $startHour) {
                            ForEach(6..<13, id: \.self) { Text(AppSettings.hourLabel($0)).tag($0) }
                        }
                        Picker("Don't send after", selection: $endHour) {
                            ForEach(17..<23, id: \.self) { Text(AppSettings.hourLabel($0)).tag($0) }
                        }
                        Picker("Default pace", selection: $defaultPacing) {
                            Text("Normal").tag("Normal")
                            Text("Gentle").tag("Gentle")
                        }
                    }
                    .formStyle(.columns)
                    .frame(maxWidth: 560, alignment: .leading)
                }
            }
            .padding(24)
        }
        .navigationTitle("Settings & Setup")
        .onAppear { if model.permissions.accounts == nil { Task { await model.checkMessagesAccounts() } } }
    }
}

/// The checklist that gets Huddle ready: three macOS permissions + bringing over old data.
struct SetupView: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let isSheet: Bool
    @State private var checkingAccounts = false

    var body: some View {
        let p = model.permissions
        VStack(alignment: .leading, spacing: 14) {
            if isSheet {
                Text("Welcome to Huddle").font(.largeTitle.weight(.semibold))
                Text("Texts go out from your own number through Messages. A few one-time permissions let Huddle send, watch for “Not Delivered,” and add people to your Contacts.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Card(title: "Setup checklist", systemImage: "checklist") {
                SetupRow(done: p.messagesHistory, title: "See Messages history (Full Disk Access)",
                         detail: "Lets Huddle notice “Not Delivered” and resend, choose blue vs green, and show replies. Click Open, find Huddle in the list (or press + and pick Huddle from Applications), turn it on, then come back and press Check.") {
                    Button("Open") { model.openPrivacy("Privacy_AllFiles") }
                    Button("Check") { model.checkPermissions() }
                }
                Divider()
                SetupRow(done: p.accounts != nil && p.accountsError == nil && p.hasIMessage,
                         title: "Control Messages", detail: accountsDetail(p)) {
                    Button(checkingAccounts ? "Checking…" : "Check") {
                        checkingAccounts = true
                        Task { await model.checkMessagesAccounts(); checkingAccounts = false }
                    }.disabled(checkingAccounts)
                    if p.accountsError != nil { Button("Open") { model.openPrivacy("Privacy_Automation") } }
                }
                Divider()
                SetupRow(done: p.contacts, title: "Contacts",
                         detail: p.contactsDenied ? "Turned off. Open Settings and allow Huddle under Contacts." :
                            "So people you text are added to your “\(AppSettings.contactsGroup)” group (syncs to your iPhone), and you can send to a Contacts group.") {
                    if p.contactsDenied { Button("Open") { model.openPrivacy("Privacy_Contacts") } }
                    else if !p.contacts { Button("Allow") { Task { await model.requestContacts() } } }
                }
                if LegacyImport.isAvailable {
                    Divider()
                    SetupRow(done: model.store.meta("legacy_imported_at") != nil, title: "Bring over your old app's data",
                             detail: "Copies your list, opt-outs, blue/green info and who got which reminder from the old iMessage Sender. The old app's files aren't changed.") {
                        Button(model.store.meta("legacy_imported_at") == nil ? "Import" : "Import again") { model.importLegacy() }
                    }
                }
            }
            Card(title: "For the most reliable green texts", systemImage: "iphone") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• iPhone: Settings → Apps → Messages → Text Message Forwarding → this Mac on.")
                    Text("• iPhone: Settings → Apps → Messages → RCS Messaging on (better delivery to Android).")
                    Text("• While sending: iPhone nearby or on the same Wi-Fi, not in Low Power Mode.")
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if isSheet {
                HStack {
                    Spacer()
                    Button("Done") { model.store.setMeta("setup_seen", "1"); dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(isSheet ? 28 : 0)
        .onAppear { model.checkPermissions() }
    }

    func accountsDetail(_ p: Permissions) -> String {
        if let e = p.accountsError { return e }
        guard p.accounts != nil else { return "Press Check. macOS will ask once whether Huddle may control Messages — choose OK." }
        var parts: [String] = []
        parts.append(p.hasIMessage ? "iMessage ✓" : "iMessage isn't signed in")
        parts.append(p.hasSMS ? "green texts through iPhone ✓" : "green texts OFF — turn on Text Message Forwarding on your iPhone")
        if p.hasRCS { parts.append("RCS ✓") }
        return parts.joined(separator: " · ")
    }
}

struct SetupRow<Buttons: View>: View {
    let done: Bool
    let title: String
    let detail: String
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(done ? .green : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack { buttons }.controlSize(.small)
        }
    }
}

/// Turns on sending green texts from the iPhone's Shortcuts app.
struct IPhoneSendingCard: View {
    @Environment(AppModel.self) var model
    @AppStorage("greenFromIPhone") private var greenFromIPhone = false
    @State private var working = false
    @State private var note: String?

    var body: some View {
        Card(title: "Send green texts from your iPhone", systemImage: "iphone.and.arrow.forward") {
            Text("Your iPhone sends green texts itself, as RCS where it can, instead of your Mac passing them along. In the Nov 25 test, both went RCS and showed Delivered within seconds. Blue texts still go from your Mac.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !IPhoneBatch.isAvailable {
                Label("iCloud Drive for Shortcuts isn't on this Mac. Turn on iCloud Drive in System Settings, then open Shortcuts once.",
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            HStack(spacing: 10) {
                Button {
                    working = true
                    Task {
                        let error = await model.installIPhoneShortcut()
                        note = error ?? "In Shortcuts on your Mac, click Add Shortcut. It syncs to your iPhone in a minute. If you already have an older “\(IPhoneBatch.shortcutName)”, delete it first so the new one keeps the name."
                        working = false
                    }
                } label: { Label("Add “\(IPhoneBatch.shortcutName)” to Shortcuts", systemImage: "plus.app") }
                .disabled(working || !IPhoneBatch.isAvailable)
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Toggle("Use it for new sends", isOn: $greenFromIPhone)
                    .onChange(of: greenFromIPhone) { model.draft.greenFromIPhone = greenFromIPhone }
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Text("When you send: tap Huddle Send on your iPhone, check the name and count, tap OK. Keep the phone unlocked with Shortcuts open until it says All done.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
