import HuddleCore
import SwiftUI

/// Finds texts still showing "Not Delivered" in Messages (from Huddle, the old app, or sent by hand)
/// and resends them with automatic retries.
struct FixFailedView: View {
    @Environment(AppModel.self) var model
    @State private var selected = Set<Int64>()
    @State private var practice = false
    @State private var removing: Set<Int64> = []
    @State private var markingProbable = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Texts your Mac still shows as “Not Delivered.” People who replied, or whose text went through later, are left out.")
                    .foregroundStyle(.secondary).lineLimit(2)
                if !model.failed.isEmpty {
                Label("Your Mac is often wrong about green texts: your iPhone may show these as delivered. Check each one on your iPhone: press Delivered if it went, and only resend the ones that say Not Delivered there too.",
                      systemImage: "iphone")
                    .font(.callout).foregroundStyle(.orange).lineLimit(3)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            HStack {
                Picker("Look back", selection: $model.failedDays) {
                    Text("Today").tag(1)
                    Text("Today and yesterday").tag(2)
                    Text("Last 7 days").tag(7)
                }
                .frame(maxWidth: 300)
                .onChange(of: model.failedDays) { rescan() }
                Button { rescan() } label: { Label("Check again", systemImage: "arrow.clockwise") }
                if let at = model.failedScannedAt {
                    Text("Checked \(at.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if model.permissions.messagesHistory && !model.failed.isEmpty {
                let notSent = model.failed.filter { !$0.wasSent }
                let probably = model.failed.filter(\.wasSent)
                HStack(spacing: 12) {
                    if !notSent.isEmpty {
                        Label("\(notSent.count) didn't go out", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                        Button("Select these \(notSent.count)") { selected = Set(notSent.map(\.rowID)) }.controlSize(.small)
                    }
                    if !probably.isEmpty {
                        Label("\(probably.count) probably went", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                            .help("Messages marked these as sent, then lost the delivery receipt. Every one like this went through on Nov 24.")
                        Button("Mark these \(probably.count) as delivered") { markingProbable = true }.controlSize(.small)
                    }
                    Spacer()
                }
                .font(.callout.weight(.medium))
            }

            if !model.permissions.messagesHistory {
                Card(title: "Huddle needs to see Messages history", systemImage: "lock") {
                    Text("Turn on Full Disk Access for Huddle, then press Check again.").font(.callout)
                    Button("Open Full Disk Access settings") { model.openPrivacy("Privacy_AllFiles") }
                }
                Spacer()
            } else if model.failed.isEmpty {
                EmptyHint(systemImage: "checkmark.circle", title: "Nothing stuck",
                          message: model.confirmedCount > 0
                            ? "Nothing left to check. \(model.confirmedCount) you marked as delivered are hidden."
                            : "No texts are showing Not Delivered for this time range.",
                          actionTitle: model.confirmedCount > 0 ? "Show the ones I marked as delivered" : nil,
                          action: { model.unhideConfirmed() })
            } else {
                // A plain scrolling list: always fits the window (macOS's Table grew past it with two-line rows).
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Color.clear.frame(width: 20, height: 1)
                        Text("Name & number").frame(width: 170, alignment: .leading)
                        Text("Failed").frame(width: 150, alignment: .leading)
                        Text("Resend as").frame(width: 70, alignment: .leading)
                        Text("Text").frame(maxWidth: .infinity, alignment: .leading)
                        Text("").frame(width: 170, alignment: .trailing)
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.failed.enumerated()), id: \.element.rowID) { i, f in
                                FailedRow(failed: f, isOn: Binding(get: { selected.contains(f.rowID) },
                                                                   set: { if $0 { selected.insert(f.rowID) } else { selected.remove(f.rowID) } }))
                                    .background(i % 2 == 1 ? Color.primary.opacity(0.04) : .clear)
                            }
                        }
                    }
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.6)))
                .frame(maxHeight: .infinity)
                Text("Resent over RCS where possible, about 30–60 seconds apart. Anyone who replied after the failed text is left out — they got it.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 14) {
                    Button("Select all") { selected = Set(model.failed.map(\.rowID)) }.controlSize(.small)
                    Button("Select none") { selected = [] }.controlSize(.small)
                    Toggle("Practice run", isOn: $practice)
                    Spacer(minLength: 8)
                    Button(role: .destructive) { removing = selected } label: {
                        Label("Remove \(selected.count)", systemImage: "person.crop.circle.badge.xmark")
                    }
                    .disabled(selected.isEmpty)
                    .help("Never text these people again")
                    Button {
                        model.markDelivered(selected)
                        selected = []
                    } label: {
                        Label("Mark \(selected.count) as delivered", systemImage: "checkmark.circle")
                    }
                    .disabled(selected.isEmpty)
                    .help("Your iPhone shows these were delivered. They'll disappear from this list.")
                    Button {
                        model.resendFailed(selected, practice: practice)
                        selected = []
                    } label: {
                        Label(practice ? "Practice \(selected.count)" : "Resend to \(selected.count)", systemImage: "arrow.clockwise.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || busy)
                }
                if busy { Text("Another send is still going. Finish or stop it first.").font(.caption).foregroundStyle(.orange) }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Fix Failed Texts")
        .onAppear { rescan() }
        .confirmationDialog(removeTitle, isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } })) {
            Button("Remove — don't text again", role: .destructive) {
                model.removeFromTexting(removing, reason: "Removed: texts never went through (\(Date().formatted(date: .abbreviated, time: .omitted)))")
                selected.subtract(removing)
                removing = []
            }
            Button("Cancel", role: .cancel) { removing = [] }
        } message: {
            Text("They'll be skipped in every future send and won't come back with an import. You can undo it in People.")
        }
        .confirmationDialog("Mark \(model.failed.filter(\.wasSent).count) as delivered?", isPresented: $markingProbable) {
            Button("Mark as delivered") {
                let ids = Set(model.failed.filter(\.wasSent).map(\.rowID))
                model.markDelivered(ids)
                selected.subtract(ids)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Messages marked these as sent before flagging them. Tonight every one like this showed delivered on your iPhone. Spot-check one or two if you like.")
        }
        .environment(\.removeAction, { id in removing = [id] })
    }

    var removeTitle: String {
        let names = model.failed.filter { removing.contains($0.rowID) }.map { "\(model.name(forPhone: $0.phone)) \(Phone.pretty($0.phone))" }
        return names.count == 1 ? "Remove \(names[0])?" : "Remove \(names.count) people?"
    }

    var busy: Bool {
        guard let s = model.engine.campaign?.status else { return false }
        return s == .running || s == .paused || s == .scheduled
    }

    func rescan() {
        model.scanFailed()
        // Start with nothing ticked: the iPhone is the source of truth, so the person picks.
        selected = selected.intersection(Set(model.failed.map(\.rowID)))
    }
}

struct FailedRow: View {
    @Environment(AppModel.self) var model
    @Environment(\.removeAction) var removeAction
    let failed: FailedText
    @Binding var isOn: Bool

    var body: some View {
        let f = failed
        let service = model.resendService[f.rowID] ?? .sms
        HStack(alignment: .top, spacing: 12) {
            Toggle("", isOn: $isOn).labelsHidden().frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.name(forPhone: f.phone)).lineLimit(1)
                // Same format your iPhone shows for people who aren't in Contacts.
                Text(Phone.pretty(f.phone)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .frame(width: 170, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(f.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                Text(f.failedCopies > 1 ? "\(f.failedCopies) tries · error \(f.error)" : "error \(f.error)")
                    .font(.caption2).foregroundStyle(.secondary)
                Text(f.wasSent ? "Probably went" : "Didn't go out")
                    .font(.caption2.weight(.semibold)).foregroundStyle(f.wasSent ? Color.secondary : Color.red)
            }
            .frame(width: 150, alignment: .leading)
            Text(service == .iMessage ? "iMessage" : service == .rcs ? "RCS" : "SMS").font(.caption.weight(.semibold))
                .foregroundStyle(service == .iMessage ? .blue : service == .rcs ? .green : .secondary)
                .help(service == .iMessage ? "They're on iMessage. If that fails, Huddle sends a plain text instead."
                      : service == .rcs ? "Their conversation is RCS now. Plain SMS into RCS conversations is what kept failing." : "Plain text message")
                .frame(width: 70, alignment: .leading)
            Text(f.text).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(f.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Button { model.markDelivered([f.rowID]) } label: { Label("Delivered", systemImage: "checkmark") }
                    .help("Your iPhone shows this one was delivered")
                Button(role: .destructive) { removeAction(f.rowID) } label: { Text("Remove").foregroundStyle(.red) }
                    .help("Remove — never text \(model.name(forPhone: f.phone)) again")
            }
            .controlSize(.small)
            .frame(width: 170, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

private struct RemoveActionKey: EnvironmentKey {
    static let defaultValue: (Int64) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Lets a row ask the Fix Failed screen to confirm removing someone.
    var removeAction: (Int64) -> Void {
        get { self[RemoveActionKey.self] }
        set { self[RemoveActionKey.self] = newValue }
    }
}
