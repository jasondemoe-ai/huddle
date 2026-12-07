import AppKit
import HuddleCore
import SwiftUI

/// Everyone who wrote back to any send in the last 30 days, newest first.
struct RepliesInboxView: View {
    @Environment(AppModel.self) var model
    @State private var items: [AppModel.InboxReply] = []
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Replies to your sends in the last 30 days, newest first.").foregroundStyle(.secondary)
                Spacer()
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Button { items = model.allReplies() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
            if !model.permissions.messagesHistory {
                EmptyHint(systemImage: "lock", title: "Huddle can't see Messages yet",
                          message: "Turn on Full Disk Access for Huddle in Settings & Setup to see replies here.")
            } else if shown.isEmpty {
                EmptyHint(systemImage: "bubble.left.and.bubble.right", title: items.isEmpty ? "No replies yet" : "No matches",
                          message: "When people write back to a reminder, their replies show up here.")
            } else {
                Table(shown) {
                    TableColumn("From") { i in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(i.reply.name).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(Phone.pretty(i.reply.phone)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 140, ideal: 160)
                    TableColumn("Reply") { i in
                        Text(i.reply.text).font(.callout).lineLimit(3).help(i.reply.text).textSelection(.enabled)
                    }
                    .width(min: 240, ideal: 320)
                    TableColumn("Reply to") { i in Text(i.campaign).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(i.campaign) }
                        .width(min: 90, ideal: 110, max: 160)
                    TableColumn("When") { i in
                        Text(i.reply.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .width(min: 90, ideal: 105)
                    TableColumn("") { i in
                        Button { openConversation(i.reply.phone) } label: { Label("Open in Messages", systemImage: "message") }
                            .buttonStyle(.link)
                            .accessibilityLabel("Open \(i.reply.name) in Messages")
                    }
                    .width(min: 140, ideal: 150)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Replies")
        .task {
            while !Task.isCancelled {
                items = model.allReplies()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    var shown: [AppModel.InboxReply] {
        guard !search.isEmpty else { return items }
        let q = search.lowercased()
        return items.filter { $0.reply.name.lowercased().contains(q) || $0.reply.text.lowercased().contains(q) || $0.campaign.lowercased().contains(q) }
    }

    func openConversation(_ phone: String) {
        if let url = URL(string: "sms:" + (Phone.normalize(phone) ?? phone)) { NSWorkspace.shared.open(url) }
    }
}
