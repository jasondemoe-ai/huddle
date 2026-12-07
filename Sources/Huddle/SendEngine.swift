import AppKit
import Contacts
import Foundation
import HuddleCore
import Observation
import UserNotifications

/// Runs one send at a time: paces texts, hands them to Messages, watches each one for
/// Delivered / Not Delivered, resends automatically, and backs off when the iPhone relay hiccups.
@MainActor @Observable
final class SendEngine {
    let store: Store
    let chat: MessagesDB
    let contacts: ContactsSync
    weak var model: AppModel?

    private(set) var campaign: Campaign?
    private(set) var items: [SendItem] = []
    private(set) var counts = Store.CampaignCounts()
    private(set) var statusLine = ""
    private(set) var nextSendAt: Date?
    private(set) var isHandingOff = false
    /// Why Huddle is deliberately waiting (hourly limit, quiet hours) and when it carries on.
    private(set) var hold: (reason: String, until: Date)?
    var alert: EngineAlert?

    private var relay = RelayHealth()
    private var pacer = Pacer(profile: .normal)
    private var loop: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var group: CNGroup?
    private var practiceFailFirst: Set<Int64> = []
    var iPhoneListCleared = false
    private var iPhoneReminders = 0

    struct EngineAlert: Identifiable { let id = UUID(); let title: String; let message: String }

    init(store: Store, chat: MessagesDB, contacts: ContactsSync) {
        self.store = store
        self.chat = chat
        self.contacts = contacts
    }

    var isRunning: Bool { campaign?.status == .running }
    var isPaused: Bool { campaign?.status == .paused }
    var hasActive: Bool { campaign != nil }

    private var deliverySettings: DeliverySettings {
        var s = DeliverySettings()
        if campaign?.practice == true { s.watchWindow = 20; s.notFoundGrace = 8 }
        return s
    }

    // MARK: lifecycle

    func startLoop() {
        guard loop == nil else { return }
        recoverAfterQuit()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Marker the install script leaves while it swaps in a new version.
    static var updateMarker: URL { Store.defaultFolder().appendingPathComponent(".updating") }
    static var isUpdating: Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: updateMarker.path),
              let made = attrs[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(made) < 600
    }

    /// If the app quit mid-send, pick up where it left off: paused, so nothing goes out unexpectedly —
    /// unless the quit was just an update being installed, in which case it carries on.
    private func recoverAfterQuit() {
        let updated = Self.isUpdating
        try? FileManager.default.removeItem(at: Self.updateMarker)
        guard let running = (try? store.campaigns())?.first(where: { $0.status == .running || $0.status == .paused }) else { return }
        var c = running
        for var item in (try? store.sends(campaignID: c.id)) ?? [] where item.status == .sending {
            item.status = item.lastSentAt == nil ? .queued : .checking
            try? store.saveSend(item)
        }
        if c.status == .running, updated {
            statusLine = "Huddle updated — carrying on with this send."
            attach(c)
            markStarted()
            return
        }
        if c.status == .running {
            c.status = .paused
            try? store.updateCampaign(c)
            statusLine = "Huddle was closed during this send. Press Resume to continue."
        }
        attach(c)
    }

    func attach(_ c: Campaign) {
        campaign = c
        iPhoneListCleared = false
        iPhoneReminders = 0
        pacer = Pacer(profile: PacingProfile.named(c.pacing))
        relay.reset()
        if c.practice {
            let ids = ((try? store.sends(campaignID: c.id)) ?? []).filter { $0.service.isRelayed }.map(\.id)
            practiceFailFirst = Set(ids.shuffled().prefix(max(1, ids.count / 4)))
        }
        refresh()
    }

    func begin(_ c: Campaign) {
        attach(c)
        if c.status == .running { markStarted() }
        requestNotifications()
    }

    private func markStarted() {
        guard var c = campaign else { return }
        if c.startedAt == nil { c.startedAt = Date() }
        c.status = .running
        campaign = c
        try? store.updateCampaign(c)
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Sending texts")
        }
        nextSendAt = nil
    }

    func pause() {
        hold = nil
        guard var c = campaign, c.status == .running else { return }
        c.status = .paused
        campaign = c
        try? store.updateCampaign(c)
        statusLine = "Paused. Texts already sent are still being watched."
    }

    func resume() {
        guard let c = campaign, c.status == .paused || c.status == .scheduled else { return }
        relay.reset()
        markStarted()
        statusLine = "Resuming…"
        _ = c
    }

    func stop() {
        guard var c = campaign else { return }
        if items.contains(where: { $0.status == .onIPhone }) { try? IPhoneBatch.clear() }
        for var item in items where item.status == .queued || item.status == .retrying || item.status == .onIPhone {
            item.status = .cancelled
            item.note = "Stopped before sending"
            try? store.saveSend(item)
        }
        c.status = .stopped
        c.finishedAt = Date()
        try? store.updateCampaign(c)
        finish(c, stopped: true)
    }

    func close() {
        guard let c = campaign, c.status == .done || c.status == .stopped else { return }
        _ = c
        campaign = nil
        items = []
        model?.reload()
    }

    // MARK: per-item actions from the UI

    func retryNow(_ id: Int64) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        if item.service == .iMessage, item.status == .needsAttention { item.service = .sms }
        item.tries = 0
        item.status = .retrying
        item.nextActionAt = Date()
        item.lastError = ""
        try? store.saveSend(item)
        reopenIfFinished()
        nextSendAt = nil
        refresh()
    }

    func sendAsText(_ id: Int64) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        item.service = .sms
        item.tries = 0
        item.status = .retrying
        item.nextActionAt = Date()
        try? store.saveSend(item)
        reopenIfFinished()
        nextSendAt = nil
        refresh()
    }

    /// You checked your iPhone and it shows Delivered.
    func markWent(_ id: Int64) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        item.status = .sent
        item.lastError = ""
        item.note = "Confirmed on your iPhone"
        try? store.saveSend(item)
        succeeded(item)
        refresh()
    }

    func skip(_ id: Int64) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        item.status = .skipped
        item.note = "Skipped by you"
        try? store.saveSend(item)
        refresh()
    }

    private func reopenIfFinished() {
        guard var c = campaign, c.status == .done || c.status == .stopped else { return }
        c.status = .running
        c.finishedAt = nil
        campaign = c
        try? store.updateCampaign(c)
        markStarted()
    }

    /// Looks again at every text in a finished run for a very late "Not Delivered".
    func recheck(campaignID: Int64) -> Int {
        var found = 0
        for var item in (try? store.sends(campaignID: campaignID)) ?? [] where item.status.isSuccess {
            guard let rowID = item.chatRowID, let row = try? chat.message(rowID: rowID), row.error != 0 else { continue }
            item.status = .needsAttention
            item.lastError = "Turned into Not Delivered later (error \(row.error))"
            try? store.saveSend(item)
            found += 1
        }
        refresh()
        return found
    }

    // MARK: the loop

    private func refresh() {
        guard let c = campaign else { return }
        items = (try? store.sends(campaignID: c.id)) ?? []
        counts = (try? store.counts(campaignID: c.id)) ?? Store.CampaignCounts()
    }

    private func tick() async {
        if campaign == nil { startScheduledIfDue() }
        guard let c = campaign else { return }
        if c.status == .scheduled {
            if let at = c.scheduledAt, at <= Date() { markStarted() }
            else if let at = c.scheduledAt { statusLine = "Scheduled for \(at.formatted(date: .abbreviated, time: .shortened)). Keep Huddle open." }
            return
        }
        refresh()
        watchIPhoneTexts()
        watchSentTexts()
        if campaign?.status == .running, !isHandingOff { await sendNextIfDue() }
        refresh()
        finishIfDone()
    }

    private func startScheduledIfDue() {
        guard let next = (try? store.campaigns())?.first(where: { $0.status == .scheduled }) else { return }
        attach(next)
    }

    // MARK: watching

    private func watchSentTexts() {
        guard let c = campaign else { return }
        let watching = items.filter { $0.status == .checking }
        guard !watching.isEmpty else { return }
        let now = Date()
        // Without Messages history Huddle can't tell Delivered from Not Delivered. Never guess and resend —
        // that's how people get doubles. Mark as sent (unverified) instead.
        if !c.practice, !chat.canRead() {
            for var item in watching {
                item.status = .sent
                item.note = "Not verified — Huddle can't see Messages history (Full Disk Access)"
                try? store.saveSend(item)
                succeeded(item)
            }
            return
        }
        let known = c.practice ? [:] : ((try? chat.messages(rowIDs: watching.compactMap(\.chatRowID))) ?? [:])

        for var item in watching {
            guard let sentAt = item.lastSentAt else { item.status = .queued; try? store.saveSend(item); continue }
            var row: ChatMessage?
            if c.practice {
                row = simulatedRow(item, now: now)
            } else if let id = item.chatRowID {
                row = known[id]
                if row == nil { continue }   // couldn't read this time; look again next tick
            } else {
                guard let rows = try? chat.outgoing(to: item.phone, since: sentAt.addingTimeInterval(-10)) else { continue }
                // Prefer an exact text match; otherwise any text to this person right after we sent
                // (each person gets one text per send, so it's ours even if Messages stored it oddly).
                row = rows.first { TextMatch.matches(sent: item.body, stored: $0.text) }
                    ?? rows.first { $0.date <= sentAt.addingTimeInterval(90) }
                if let row { item.chatRowID = row.rowID }
            }
            let decision = DeliveryPolicy.decide(service: item.service, tries: item.tries, lastSentAt: sentAt,
                                                 row: row, now: now, settings: deliverySettings)
            apply(decision, to: &item, now: now)
            try? store.saveSend(item)
        }
    }

    static let fromIPhoneNote = "Sent from your iPhone"

    /// Finds green texts the iPhone's Huddle Send Shortcut has sent (they sync into Messages on this Mac)
    /// and starts watching them for Delivered like any other text.
    private func watchIPhoneTexts() {
        guard let c = campaign, !c.practice, chat.canRead() else { return }
        let waiting = items.filter { $0.status == .onIPhone }
        guard !waiting.isEmpty else { return }
        let since = (c.startedAt ?? c.createdAt).addingTimeInterval(-120)
        var foundAny = false
        for var item in waiting {
            guard let rows = try? chat.outgoing(to: item.phone, since: since),
                  let row = rows.last(where: { TextMatch.matches(sent: item.body, stored: $0.text) }) else { continue }
            item.chatRowID = row.rowID
            item.firstSentAt = item.firstSentAt ?? row.date
            item.lastSentAt = row.date
            item.tries = 1
            item.totalTries += 1
            if let s = row.service { item.service = s }
            item.status = .checking
            item.note = Self.fromIPhoneNote
            try? store.saveSend(item)
            foundAny = true
        }
        // Nothing from the iPhone yet? Remind at 10 and 30 minutes — on Nov 25 the green texts sat for an hour unnoticed.
        if !foundAny, !iPhoneListCleared, let started = c.startedAt {
            let waited = Date().timeIntervalSince(started)
            let due = [600.0, 1800.0]
            if iPhoneReminders < due.count, waited >= due[iPhoneReminders] {
                iPhoneReminders += 1
                notify(title: "\(waiting.count) green texts are waiting on your iPhone",
                       body: "Open Shortcuts on your iPhone and tap \(IPhoneBatch.shortcutName).")
                model?.banner = "Reminder: \(waiting.count) green texts are still waiting on your iPhone. Open Shortcuts there and tap “\(IPhoneBatch.shortcutName).”"
            }
        }
        // The iPhone has started on this list: blank it so running the Shortcut again can't send doubles.
        if foundAny, !iPhoneListCleared {
            try? IPhoneBatch.clear()
            iPhoneListCleared = true
        }
    }

    private func apply(_ decision: DeliveryDecision, to item: inout SendItem, now: Date) {
        // Never resend from the Mac what the iPhone sent — that's the relay that failed. Ask instead.
        if item.note == Self.fromIPhoneNote, case .retry(_, _, let reason) = decision {
            item.status = .checkPhone
            item.lastError = "Your iPhone sent it, but Messages shows a problem (\(reason)). Check your iPhone."
            item.nextActionAt = nil
            return
        }
        switch decision {
        case .keepWatching:
            break
        case .delivered, .sentOK:
            item.status = decision == .delivered ? .delivered : .sent
            item.lastError = ""
            item.nextActionAt = nil
            if item.service.isRelayed { relay.recordSuccess() }
            succeeded(item)
        case .retry(let delay, let service, let reason):
            if item.service.isRelayed { noteRelayFailure(now: now) }
            if service != item.service {
                if item.service == .iMessage { item.note = "Not on iMessage — sent as a text" }
                item.service = service
                item.tries = 0
            }
            item.status = .retrying
            item.lastError = reason
            item.nextActionAt = now.addingTimeInterval(campaign?.practice == true ? min(delay, 4) : delay)
        case .checkPhone(let reason):
            item.status = .checkPhone
            item.lastError = reason
            item.nextActionAt = nil
            if item.service.isRelayed { noteRelayFailure(now: now) }
        case .giveUp(let reason):
            if item.service.isRelayed { noteRelayFailure(now: now) }
            item.status = .needsAttention
            item.lastError = reason
            item.nextActionAt = nil
            notify(title: "\(item.firstName)'s text didn't go through", body: "Huddle tried \(item.tries) times. Open Huddle to try again.")
        }
    }

    private func noteRelayFailure(now: Date) {
        if let length = relay.recordFailure(at: now, scale: campaign?.practice == true ? 0.05 : 1) {
            let minutes = max(1, Int(length / 60))
            statusLine = "Green texts hiccuped twice in a row — pausing them \(minutes) min so your iPhone can catch up. Blue texts keep going."
        }
        if relay.shouldPauseEverything, campaign?.practice != true {
            pause()
            relay.reset()
            alert = EngineAlert(title: "Your iPhone isn't passing texts along",
                                message: "Green-bubble texts keep failing. Check that your iPhone is unlocked, on Wi-Fi, and that Settings → Apps → Messages → Text Message Forwarding is on for this Mac. Then press Resume.")
            notify(title: "Huddle paused", body: "Green texts keep failing — check your iPhone, then press Resume.")
        }
    }

    private func simulatedRow(_ item: SendItem, now: Date) -> ChatMessage? {
        guard let sentAt = item.lastSentAt, now.timeIntervalSince(sentAt) > 2 else { return nil }
        let fail = practiceFailFirst.contains(item.id) && item.totalTries == 1
        return ChatMessage(rowID: -item.id, text: item.body, date: sentAt, isFromMe: true, serviceRaw: item.service.rawValue,
                           error: fail ? 4 : 0, isDelivered: !item.service.isRelayed || item.service == .rcs,
                           isSent: true, handle: item.phone)
    }

    private func succeeded(_ item: SendItem) {
        guard let c = campaign else { return }
        if c.practice { return }
        // Don't turn a known iPhone (blue) person green because of a one-off hiccup; only when Messages
        // itself said they're not on iMessage.
        let saved = (try? store.person(id: item.personID))?.service
        if !(saved == .iMessage && item.service.isRelayed && !item.note.hasPrefix("Not on iMessage")) {
            try? store.setService(personID: item.personID, item.service)
        }
        try? store.markTexted(personID: item.personID, at: item.firstSentAt ?? Date())
        try? store.recordEvent(c.name, phone: item.phone)
        if c.addToContacts { addToContacts(personID: item.personID) }
    }

    private func addToContacts(personID: Int64) {
        guard ContactsSync.isAuthorized, let person = try? store.person(id: personID) else { return }
        // Friends and family on personal lists don't belong in the men's group.
        if model?.personalOnly.contains(personID) == true { return }
        do {
            if group == nil { group = try contacts.ensureGroup(named: AppSettings.contactsGroup) }
            guard let group else { return }
            let result = try contacts.upsert(first: person.firstName, last: person.lastName, phone: person.phone, group: group)
            try? store.setContactID(personID: personID, result.identifier)
        } catch {
            // Keep it on screen: e.g. one person's existing card made Contacts fail (Cocoa error 134092).
            let name = person.displayName
            model?.banner = "Couldn't add \(name) to your “\(AppSettings.contactsGroup)” group — Contacts had trouble with their existing card. "
                + "Open Contacts, find \(name), make any small edit and save (that usually repairs it), then drag them into “\(AppSettings.contactsGroup)”."
        }
    }

    // MARK: sending

    private func sendNextIfDue() async {
        guard let c = campaign else { return }
        let now = Date()
        if let next = nextSendAt, next > now {
            if !relay.isCoolingDown(at: now) { statusLine = "Next text in \(Self.duration(next.timeIntervalSince(now)))" }
            return
        }
        if !c.practice, !AppSettings.isWithinSendingHours(now) {
            statusLine = "Quiet hours — Huddle will continue at \(AppSettings.sendingStartLabel)."
            var start = Calendar.current.date(bySettingHour: AppSettings.startHour, minute: 0, second: 0, of: now) ?? now
            if start <= now { start = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start }
            hold = ("Quiet hours — no texts after \(AppSettings.hourLabel(AppSettings.endHour)).", start)
            return
        }
        let profile = PacingProfile.named(c.pacing)
        if !c.practice, let recent = try? store.attemptsSince(now.addingTimeInterval(-3600)), recent >= profile.maxPerHour {
            statusLine = "Reached \(profile.maxPerHour) texts this hour — taking a short break to stay under the radar."
            let frees = (try? store.oldestAttemptSince(now.addingTimeInterval(-3600)))?.addingTimeInterval(3600 + 3)
            let resume = max(frees ?? now.addingTimeInterval(120), now.addingTimeInterval(5))
            nextSendAt = resume
            hold = ("Hourly limit: \(c.pacing) pace sends up to \(profile.maxPerHour) texts an hour so your number isn't flagged.", resume)
            return
        }
        hold = nil
        let coolingDown = relay.isCoolingDown(at: now)
        func allowed(_ s: SendItem) -> Bool { !(s.service.isRelayed && coolingDown) }
        let candidate = items.first { $0.status == .retrying && ($0.nextActionAt ?? .distantPast) <= now && allowed($0) }
            ?? items.first { $0.status == .queued && allowed($0) }
        guard var item = candidate else {
            if coolingDown, let until = relay.cooldownUntil {
                statusLine = "Green texts resume in \(Self.duration(until.timeIntervalSince(now))) (giving your iPhone a moment)."
            } else if items.contains(where: { $0.status == .retrying }) {
                statusLine = "Waiting to resend the ones that didn't go through…"
            } else if case let n = items.filter({ $0.status == .onIPhone }).count, n > 0 {
                statusLine = "\(n) green text\(n == 1 ? " is" : "s are") waiting on your iPhone — open Shortcuts there and tap “\(IPhoneBatch.shortcutName).”"
            } else if items.contains(where: { $0.status == .checking }) {
                statusLine = "All handed off. Watching the last few for any late \"Not Delivered\"…"
            }
            return
        }

        // Last-moment checks.
        if let person = try? store.person(id: item.personID), person.blocked {
            item.status = .skipped
            item.note = "Opted out"
            try? store.saveSend(item)
            return
        }
        if item.status == .retrying, !c.practice, resolvedByHand(&item) {
            try? store.saveSend(item)
            return
        }

        item.status = .sending
        try? store.saveSend(item)
        refresh()
        isHandingOff = true
        statusLine = "Sending to \(item.firstName)…"
        defer { isHandingOff = false }

        do {
            if c.practice {
                try await Task.sleep(for: .milliseconds(400))
            } else {
                await ensureMessagesOpen()
                try await MessagesSender.send(item.body, to: item.phone, via: item.service)
            }
            let sentAt = Date()
            item.tries += 1
            item.totalTries += 1
            item.firstSentAt = item.firstSentAt ?? sentAt
            item.lastSentAt = sentAt
            item.chatRowID = nil
            item.status = .checking
            item.nextActionAt = nil
        } catch let error as SendError {
            handle(error, item: &item)
        } catch {
            handle(.failed(error.localizedDescription), item: &item)
        }
        try? store.saveSend(item)

        var gap = pacer.gap(after: item.service)
        if c.practice { gap.seconds = max(1, gap.seconds / 12) }
        nextSendAt = Date().addingTimeInterval(gap.seconds)
        if gap.isBreak, !c.practice { statusLine = "Taking a short natural break (\(Self.duration(gap.seconds)))." }
    }

    /// Opens Messages (in the background) and gives it a moment, so the first send of a run doesn't hit
    /// a half-started Messages — that's what sent someone green on Nov 24 2026.
    private func ensureMessagesOpen() async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MobileSMS").isEmpty else { return }
        statusLine = "Opening Messages…"
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") {
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
        try? await Task.sleep(for: .seconds(6))
    }

    /// Before resending, make sure it didn't go through after all (e.g. you pressed Try Again in Messages).
    private func resolvedByHand(_ item: inout SendItem) -> Bool {
        guard let since = item.firstSentAt else { return false }
        if (try? chat.repliedSince(item.phone, since: since)) == true {
            item.status = .delivered
            item.lastError = ""
            item.note = "They replied, so they got it — no resend needed"
            succeeded(item)
            return true
        }
        guard let rows = try? chat.outgoing(to: item.phone, since: since.addingTimeInterval(-10)) else { return false }
        if let ok = rows.first(where: { TextMatch.matches(sent: item.body, stored: $0.text) && $0.error == 0 }) {
            item.chatRowID = ok.rowID
            item.status = ok.isDelivered ? .delivered : .checking
            item.lastSentAt = max(item.lastSentAt ?? since, ok.date)
            item.note = "Went through on its own — no resend needed"
            if item.status == .delivered { succeeded(item) }
            return true
        }
        return false
    }

    private func handle(_ error: SendError, item: inout SendItem) {
        switch error {
        case .automationDenied:
            item.status = .queued
            pause()
            alert = EngineAlert(title: "Huddle needs permission to use Messages", message: error.localizedDescription)
        case .noAccount(.rcs):
            item.service = .sms
            item.tries = 0
            item.status = .retrying
            item.nextActionAt = Date()
            item.note = "RCS isn't available on this Mac — sent as a plain text"
            // Remember it, and stop planning RCS for everyone else in this send.
            store.setMeta("rcs_unavailable", "1")
            for var other in items where other.id != item.id && other.status == .queued && other.service == .rcs {
                other.service = .sms
                try? store.saveSend(other)
            }
        case .noAccount(.iMessage):
            // Can happen for a moment while Messages starts up. Try iMessage once more before going green.
            item.tries += 1
            if item.tries >= 2 {
                item.service = .sms
                item.tries = 0
                item.note = "iMessage wasn't available on this Mac — sent as a text"
            }
            item.status = .retrying
            item.nextActionAt = Date().addingTimeInterval(20)
        case .noAccount(.sms):
            item.status = .queued
            pause()
            alert = EngineAlert(title: "This Mac can't send green-bubble texts", message: error.localizedDescription)
        case .messagesNotReady, .timedOut, .failed:
            // Messages didn't take the text, so nothing was sent and a retry can't double up.
            item.tries += 1
            item.lastError = error.localizedDescription
            if item.service == .iMessage, item.tries >= 2 {
                item.service = .sms
                item.tries = 0
                item.status = .retrying
                item.nextActionAt = Date().addingTimeInterval(20)
                item.note = "iMessage kept failing on this Mac — sent as a text"
            } else if item.tries >= DeliverySettings().maxTriesPerService {
                item.status = .needsAttention
            } else {
                item.status = .retrying
                item.nextActionAt = Date().addingTimeInterval(30)
            }
        }
    }

    // MARK: finishing

    private func finishIfDone() {
        guard var c = campaign, c.status == .running else { return }
        let open: Set<SendStatus> = [.queued, .sending, .checking, .retrying, .onIPhone]
        guard !items.isEmpty, !items.contains(where: { open.contains($0.status) }) else { return }
        c.status = .done
        c.finishedAt = Date()
        try? store.updateCampaign(c)
        finish(c, stopped: false)
    }

    private func finish(_ c: Campaign, stopped: Bool) {
        campaign = c
        refresh()
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        nextSendAt = nil
        let n = counts
        statusLine = stopped ? "Stopped." : "Done — \(n.succeeded) of \(n.total) went through" + (n.needsAttention > 0 ? ", \(n.needsAttention) need you" : "")
            + (n.checkPhone > 0 ? ", \(n.checkPhone) to check on your iPhone." : ".")
        notify(title: stopped ? "Huddle stopped" : "\"\(c.name)\" is done",
               body: "\(n.succeeded) went through" + (n.needsAttention > 0 ? ", \(n.needsAttention) need a look." : "."))
        model?.reload()
    }

    // MARK: notifications

    private func requestNotifications() {
        guard ProcessInfo.processInfo.environment["HUDDLE_AUTOTEST"] == nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        guard campaign?.practice != true else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s)s" }
        return "\(s / 60)m \(String(format: "%02d", s % 60))s"
    }
}
