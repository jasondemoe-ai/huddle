import HuddleCore
import SwiftUI

/// Live view of the current send, or a past one from History.
struct ActivityView: View {
    @Environment(AppModel.self) var model
    let campaignID: Int64
    var embedded = false   // shown inside History, which keeps its own title
    @State private var tab = 0
    @State private var show: Show = .all

    enum Show: Hashable { case all, sent, next, iPhone, problems }
    @State private var confirmStop = false
    @State private var pastItems: [SendItem] = []
    @State private var replies: [AppModel.Reply] = []
    @State private var recheckNote: String?

    var isLive: Bool { model.engine.campaign?.id == campaignID }
    var campaign: Campaign? { isLive ? model.engine.campaign : model.campaigns.first { $0.id == campaignID } }
    var items: [SendItem] { isLive ? model.engine.items : pastItems }
    var counts: Store.CampaignCounts {
        if isLive { return model.engine.counts }
        return (try? model.store.counts(campaignID: campaignID)) ?? Store.CampaignCounts()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(24)
            Divider()
            HStack(spacing: 16) {
                Picker("", selection: $tab) {
                    Text("Texts").tag(0)
                    Text(replies.isEmpty ? "Replies" : "Replies (\(replies.count))").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if tab == 0 {
                    Picker("Show", selection: $show) {
                        Text("All \(items.count)").tag(Show.all)
                        Text("Sent \(count(.sent))").tag(Show.sent)
                        Text("Up next \(count(.next))").tag(Show.next)
                        if count(.iPhone) > 0 { Text("On iPhone \(count(.iPhone))").tag(Show.iPhone) }
                        if count(.problems) > 0 { Text("Problems \(count(.problems))").tag(Show.problems) }
                    }
                    .pickerStyle(.segmented).fixedSize()
                }
                Spacer()
            }
            .padding(.horizontal, 24).padding(.vertical, 10)
            if tab == 0 { textsTable } else { repliesList }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(embedded ? "History" : (campaign?.name ?? "Send"))
        .task(id: campaignID) {
            if !isLive { pastItems = (try? model.store.sends(campaignID: campaignID)) ?? [] }
            while !Task.isCancelled {
                replies = model.replies(campaignID: campaignID)
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .confirmationDialog("Stop sending?", isPresented: $confirmStop) {
            Button("Stop — don't send the rest", role: .destructive) { model.engine.stop() }
        } message: { Text("Texts already sent stay sent. The ones still waiting won't go out.") }
    }

    // MARK: header

    var header: some View {
        let c = counts
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(campaign?.name ?? "").font(.title2.weight(.semibold))
                        if campaign?.practice == true {
                            Text("PRACTICE — nothing is really sent").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.purple.opacity(0.15), in: Capsule()).foregroundStyle(.purple)
                        }
                    }
                    if let started = campaign?.startedAt ?? campaign?.createdAt {
                        Text(started.formatted(date: .complete, time: .shortened)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                controls
            }
            ProgressView(value: Double(c.done), total: Double(max(c.total, 1)))
                .tint(c.needsAttention > 0 ? .orange : .accentColor)
            HStack(spacing: 22) {
                StatTile(value: c.delivered, label: "Delivered", color: .green)
                StatTile(value: c.sent, label: "Sent (no receipt)", color: .green)
                if isLive || c.retrying > 0 { StatTile(value: c.retrying, label: "Retrying", color: .orange) }
                if isLive || c.needsAttention > 0 { StatTile(value: c.needsAttention, label: "Need you", color: .red) }
                if c.checkPhone > 0 { StatTile(value: c.checkPhone, label: "Check iPhone", color: .orange) }
                if isLive || c.waiting > 0 { StatTile(value: c.waiting, label: "Waiting / watching", color: .secondary) }
                if c.skipped > 0 { StatTile(value: c.skipped, label: "Skipped", color: .secondary) }
                Spacer()
            }
            if isLive, let eta = liveETA {
                Label(eta, systemImage: "clock").font(.callout.weight(.medium))
            }
            if isLive, campaign?.status == .running, let hold = model.engine.hold, hold.until > Date() {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "pause.circle.fill").font(.title2).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Taking a break — next text at \(hold.until.formatted(date: Calendar.current.isDateInToday(hold.until) ? .omitted : .abbreviated, time: .shortened))")
                            .font(.headline)
                        Text(hold.reason + " Nothing's wrong; it carries on by itself.").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Text(hold.until, style: .timer).font(.title3.monospacedDigit()).foregroundStyle(.orange)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            if isLive, !model.engine.statusLine.isEmpty {
                Label(model.engine.statusLine, systemImage: model.engine.isRunning ? "dot.radiowaves.left.and.right" : "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let recheckNote { Text(recheckNote).font(.callout).foregroundStyle(.secondary) }
            if isLive, case let waiting = items.filter({ $0.status == .onIPhone }).count, waiting > 0 {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "iphone.and.arrow.forward").font(.title2).foregroundStyle(.purple)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(waiting) green text\(waiting == 1 ? " is" : "s are") waiting on your iPhone").font(.headline)
                        Text("Open Shortcuts on your iPhone and tap “\(IPhoneBatch.shortcutName).” Check the name and count it shows, then tap OK. Keep the phone unlocked with Shortcuts open. Each text shows up here as your iPhone sends it.")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer()
                    Button("Send list to iPhone again") { model.resendListToIPhone(campaignID: campaignID) }
                        .controlSize(.small)
                        .help("If the Shortcut stopped partway, this puts just the ones still waiting back on your iPhone")
                }
                .padding(12)
                .background(Color.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    /// "8 left · last text around 7:12 PM · all checked by about 7:24 PM"
    var liveETA: String? {
        guard let c = campaign, c.status == .running || c.status == .paused else { return nil }
        let left = items.filter { $0.status == .queued || $0.status == .retrying }
        guard !left.isEmpty else {
            let watching = items.filter { $0.status == .checking }.compactMap(\.lastSentAt).max()
            return watching.map { "All sent · checking until about \(AppModel.clock($0.addingTimeInterval(12 * 60)))" }
        }
        let blue = left.filter { !$0.service.isRelayed }.count
        let start = max(model.engine.nextSendAt ?? Date(), Date())
        // The next text is already scheduled at `start`; count gaps after it.
        let eta = model.eta(blue: blue, green: left.count - blue, pacing: c.pacing, start: start)
        let done = eta.finish.addingTimeInterval(12 * 60)
        var text = "\(left.count) left · last text around \(AppModel.clock(eta.finish)) · all checked by about \(AppModel.clock(done))"
        if c.status == .paused { text = "Paused · " + text + " once resumed" }
        return text
    }

    @ViewBuilder var controls: some View {
        HStack(spacing: 8) {
            if isLive {
                switch campaign?.status {
                case .running:
                    Button { model.engine.pause() } label: { Label("Pause", systemImage: "pause.fill") }
                    Button(role: .destructive) { confirmStop = true } label: { Label("Stop", systemImage: "stop.fill") }
                case .paused:
                    Button { model.engine.resume() } label: { Label("Resume", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                    Button(role: .destructive) { confirmStop = true } label: { Label("Stop", systemImage: "stop.fill") }
                case .scheduled:
                    Button { model.engine.resume() } label: { Label("Start now", systemImage: "play.fill") }
                    Button(role: .destructive) { confirmStop = true } label: { Label("Cancel", systemImage: "xmark") }
                case .done, .stopped:
                    Button("Recheck for late failures") {
                        let n = model.engine.recheck(campaignID: campaignID)
                        recheckNote = n == 0 ? "Checked again — nothing new failed." : "\(n) turned into Not Delivered later. Use Retry on them."
                    }
                    Button { model.engine.close(); model.selection = .history } label: { Label("Done", systemImage: "checkmark") }
                        .buttonStyle(.borderedProminent)
                case nil: EmptyView()
                }
            } else {
                Button("Recheck for late failures") {
                    let n = model.engine.recheck(campaignID: campaignID)
                    pastItems = (try? model.store.sends(campaignID: campaignID)) ?? []
                    recheckNote = n == 0 ? "Checked again — nothing new failed." : "\(n) turned into Not Delivered later."
                }
            }
        }
    }

    // MARK: tables

    func matches(_ s: SendItem, _ f: Show) -> Bool {
        switch f {
        case .all: return true
        case .sent: return s.status.isSuccess || s.status == .checking
        case .next: return s.status == .queued || s.status == .sending || s.status == .retrying
        case .iPhone: return s.status == .onIPhone
        case .problems: return s.status == .needsAttention || s.status == .checkPhone
        }
    }
    func count(_ f: Show) -> Int { items.filter { matches($0, f) }.count }

    /// Problems first, then what's going out now, then the newest sent at the top, then the line in send order.
    var sortedItems: [SendItem] {
        let order: [SendStatus: Int] = [.needsAttention: 0, .checkPhone: 0, .retrying: 1, .sending: 2, .checking: 3,
                                        .delivered: 3, .sent: 3, .onIPhone: 4, .queued: 5, .skipped: 6, .cancelled: 7]
        let shown = items.filter { matches($0, show) }
        return shown.sorted { a, b in
            let oa = order[a.status] ?? 9, ob = order[b.status] ?? 9
            if oa != ob { return oa < ob }
            if oa == 3 { return (a.lastSentAt ?? .distantPast) > (b.lastSentAt ?? .distantPast) }   // newest sent first
            return a.id < b.id   // the order Huddle sends them in
        }
    }

    /// Where each waiting text is in line: 1 = next.
    var linePosition: [Int64: Int] {
        let line = items.filter { $0.status == .queued }.sorted { $0.id < $1.id }
        return Dictionary(uniqueKeysWithValues: line.enumerated().map { ($1.id, $0 + 1) })
    }

    var textsTable: some View {
        Table(sortedItems) {
            TableColumn("Name & number") { s in
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.person(s.personID)?.displayName ?? s.firstName).lineLimit(1)
                    Text(Phone.pretty(s.phone)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .width(min: 140, ideal: 170)
            TableColumn("Status") { s in StatusChip(status: s.status) }.width(min: 100, ideal: 120)
            TableColumn("Via") { s in BubbleBadge(service: s.service) }.width(min: 60, ideal: 70)
            TableColumn("Details") { s in
                Text(detail(s)).font(.caption).foregroundStyle(s.status == .needsAttention ? .red : .secondary)
                    .lineLimit(2).help(s.body)
            }
            TableColumn("") { s in actions(s) }.width(min: isLive ? 150 : 0, ideal: isLive ? 170 : 0, max: isLive ? 220 : 0)
        }
        .frame(minHeight: 160, maxHeight: .infinity)
    }

    func detail(_ s: SendItem) -> String {
        var parts: [String] = []
        if !s.lastError.isEmpty { parts.append(s.lastError) }
        if !s.note.isEmpty { parts.append(s.note) }
        if s.status == .retrying, let at = s.nextActionAt {
            let secs = at.timeIntervalSinceNow
            parts.append(secs > 0 ? "next try in \(SendEngine.duration(secs))" : "trying again shortly")
        }
        if s.totalTries > 1 { parts.append("\(s.totalTries) tries") }
        if s.status == .queued, isLive, let n = linePosition[s.id] { parts.append(n == 1 ? "Next up" : "#\(n) in line") }
        if let at = s.lastSentAt ?? s.firstSentAt, s.status.isSuccess || s.status == .checking {
            parts.insert("Sent \(at.formatted(date: .omitted, time: .shortened))", at: 0)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder func actions(_ s: SendItem) -> some View {
        if isLive {
            HStack(spacing: 6) {
                switch s.status {
                case .checkPhone:
                    Button("Retry") { model.engine.retryNow(s.id) }.controlSize(.small)
                        .help("Only if your iPhone also shows Not Delivered for this text")
                    Button("It went") { model.engine.markWent(s.id) }.controlSize(.small)
                        .help("Your iPhone shows it was delivered")
                case .needsAttention:
                    Button("Retry") { model.engine.retryNow(s.id) }.controlSize(.small)
                    if s.service != .sms { Button("Send as text") { model.engine.sendAsText(s.id) }.controlSize(.small) }
                case .retrying:
                    Button("Now") { model.engine.retryNow(s.id) }.controlSize(.small)
                    Button("Skip") { model.engine.skip(s.id) }.controlSize(.small)
                case .queued:
                    Button("Skip") { model.engine.skip(s.id) }.controlSize(.small)
                case .onIPhone:
                    Button("It went") { model.engine.markWent(s.id) }.controlSize(.small)
                        .help("Your iPhone shows it was sent")
                    Button("Skip") { model.engine.skip(s.id) }.controlSize(.small)
                default: EmptyView()
                }
            }
        }
    }

    var repliesList: some View {
        Group {
            if replies.isEmpty {
                EmptyHint(systemImage: "bubble.left.and.bubble.right", title: "No replies yet",
                          message: model.permissions.messagesHistory ? "Replies to this reminder show up here." :
                            "Turn on Full Disk Access for Huddle (Settings & Setup) to see replies here.")
            } else {
                List(replies) { r in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(Phone.pretty(r.phone)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        .frame(width: 180, alignment: .leading)
                        Text(r.text).font(.callout).textSelection(.enabled)
                        Spacer()
                        Text(r.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) var model
    @State private var selected: Int64?

    var body: some View {
        HSplitView {
            List(model.campaigns, selection: $selected) { c in
                let n = (try? model.store.counts(campaignID: c.id)) ?? Store.CampaignCounts()
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(c.name).font(.callout.weight(.semibold)).lineLimit(2).help(c.name)
                        if c.practice { Text("practice").font(.caption2).foregroundStyle(.purple) }
                    }
                    Text((c.startedAt ?? c.createdAt).formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Image(systemName: n.needsAttention > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(n.needsAttention > 0 ? .red : .green).font(.caption).accessibilityHidden(true)
                        Text("\(n.succeeded) of \(n.total) went through").font(.caption)
                        if n.needsAttention > 0 { Text("· \(n.needsAttention) failed").font(.caption).foregroundStyle(.red) }
                    }
                }
                .padding(.vertical, 4)
                .tag(c.id)
                .contextMenu {
                    if model.engine.campaign?.id != c.id {
                        Button("Delete from history", role: .destructive) {
                            try? model.store.deleteCampaign(id: c.id)
                            model.reload()
                        }
                    }
                }
            }
            .frame(minWidth: 220, idealWidth: 240, maxWidth: 280)

            Group {
                if let selected {
                    ActivityView(campaignID: selected, embedded: true).id(selected)
                } else {
                    EmptyHint(systemImage: "clock.arrow.circlepath", title: model.campaigns.isEmpty ? "Nothing sent yet" : "Pick a send",
                              message: "Every reminder you send shows up here with who got it and who replied.")
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("History")
        .onAppear { if selected == nil { selected = model.campaigns.first?.id } }
    }
}
