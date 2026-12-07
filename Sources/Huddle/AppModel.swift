import AppKit
import Contacts
import Foundation
import HuddleCore
import Observation

enum AppSettings {
    static let d = UserDefaults.standard
    static var myPhone: String { d.string(forKey: "myPhone") ?? "" }
    static var contactsGroup: String { (d.string(forKey: "contactsGroup")).flatMap { $0.isEmpty ? nil : $0 } ?? "Men's Group" }
    static var startHour: Int { d.object(forKey: "startHour") as? Int ?? 8 }
    static var endHour: Int { d.object(forKey: "endHour") as? Int ?? 20 }
    static var defaultPacing: String { d.string(forKey: "defaultPacing") ?? "Normal" }
    /// Green texts go out from the iPhone's "Huddle Send" Shortcut instead of being relayed by the Mac.
    static var greenFromIPhone: Bool { d.bool(forKey: "greenFromIPhone") }

    static func isWithinSendingHours(_ date: Date) -> Bool {
        let h = Calendar.current.component(.hour, from: date)
        return h >= startHour && h < endHour
    }

    static func hourLabel(_ h: Int) -> String {
        var c = DateComponents(); c.hour = h; c.minute = 0
        return (Calendar.current.date(from: c) ?? Date()).formatted(date: .omitted, time: .shortened)
    }
    static var sendingStartLabel: String { hourLabel(startHour) }
}

enum SidebarItem: Hashable {
    case compose, activity, fixFailed, history, replies, people, settings
}

/// A reminder being written. Kept on the model so switching screens doesn't lose it.
struct Draft {
    enum Source: Hashable { case everyone, list(Int64), contactsGroup(String) }
    var step = 0
    var source: Source = .everyone
    var selected: Set<Int64> = []
    var eventName = ""
    var versions: [String] = [""]
    var includeAlreadySent = false
    var includeTextedRecently = false
    var scheduleLater = false
    var scheduledAt = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date().addingTimeInterval(86400)) ?? Date()
    var pacing = AppSettings.defaultPacing
    var practice = false
    var addToContacts = true
    var greenFromIPhone = AppSettings.greenFromIPhone
}

struct Permissions: Equatable {
    var messagesHistory = false
    var contacts = false
    var contactsDenied = false
    var accounts: [MessagesAccount]? = nil
    var accountsError: String? = nil

    var hasIMessage: Bool { accounts?.contains { $0.service == "iMessage" && $0.enabled } ?? false }
    var hasSMS: Bool { accounts?.contains { $0.service == "SMS" && $0.enabled } ?? false }
    var hasRCS: Bool { accounts?.contains { $0.service == "RCS" && $0.enabled } ?? false }
}

@MainActor @Observable
final class AppModel {
    let store: Store
    let chat = MessagesDB()
    let contacts = ContactsSync()
    let engine: SendEngine

    var selection: SidebarItem? = .compose
    var people: [Person] = []
    var lists: [PersonList] = []
    var campaigns: [Campaign] = []
    var draft = Draft()
    var permissions = Permissions()
    var banner: String?
    var showSetup = false
    var errorMessage: String?
    var contactGroups: [CNGroup] = []

    private var stopScanTask: Task<Void, Never>?

    init() {
        let env = ProcessInfo.processInfo.environment
        let folder = env["HUDDLE_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Store.defaultFolder()
        do { store = try Store(folder: folder) } catch { fatalError("Huddle couldn't open its data: \(error.localizedDescription)") }
        engine = SendEngine(store: store, chat: chat, contacts: contacts)
        engine.model = self
        try? store.dailyBackup()
        reload()
        checkPermissions()
        linkContacts()
        refreshReplies()
        if store.meta("setup_seen") == nil, env["HUDDLE_AUTOTEST"] == nil { showSetup = true }
        engine.startLoop()
        if env["HUDDLE_AUTOTEST"] == "practice" { runPracticeAutotest() }
        // Developer hook: run People actions once at launch, e.g. HUDDLE_ACTIONS=save-replied,import-friends
        for action in (env["HUDDLE_ACTIONS"] ?? "").split(separator: ",") {
            switch action {
            case "save-replied": saveRepliedList(from: people.filter { !personalOnly.contains($0.id) }.map(\.id), name: "Written back")
            case "import-friends": importTextedThisYear()
            case "import-groups":
                let names = ContactsSync.isAuthorized ? ((try? contacts.namesByPhoneKey()) ?? [:]) : [:]
                var skip: Set<String> = []
                if !AppSettings.myPhone.isEmpty { skip.insert(Phone.key(AppSettings.myPhone)) }
                if let g = try? FriendFinder.importGroupChats(since: Date().addingTimeInterval(-365 * 86400), store: store, chat: chat,
                                                              names: names, skipping: skip) {
                    reload(); banner = "Added \(g.named) group-chat people from your Contacts, and \(g.unnamed) with no card."
                }
            default: break
            }
        }
        if engine.hasActive { selection = .activity }
        startStopScanner()
        scanFailed()
        // Already allowed before → confirm silently (no prompt) so the checklist shows it.
        if store.meta("automation_ok") != nil { Task { await checkMessagesAccounts() } }
    }

    /// Phone key → how often they've written to you one-on-one (from Messages).
    var replies: [String: ReplyStat] = [:]
    /// People only on personal lists (friends, family): not in "Everyone", never added to the men's Contacts group.
    var personalOnly: Set<Int64> = []

    var recentReplies: [String: ReplyStat] = [:]   // last 12 months
    func refreshReplies() {
        replies = (try? chat.replyStats()) ?? replies
        recentReplies = (try? chat.replyStats(since: Date().addingTimeInterval(-365 * 86400))) ?? recentReplies
    }
    func reply(for p: Person, recent: Bool = false) -> ReplyStat? { (recent ? recentReplies : replies)[Phone.key(p.phone)] }

    func reload() {
        people = (try? store.people()) ?? []
        lists = (try? store.lists()) ?? []
        personalOnly = (try? store.personalOnlyIDs()) ?? []
        campaigns = (try? store.campaigns()) ?? []
        if contactGroups.isEmpty, ContactsSync.isAuthorized { contactGroups = (try? contacts.groups()) ?? [] }
    }

    func person(_ id: Int64) -> Person? { people.first { $0.id == id } }

    /// Finds people you've texted with both ways this past year who aren't in Huddle yet, and puts them on personal lists.
    func importTextedThisYear() {
        guard permissions.messagesHistory else { errorMessage = "Huddle needs Full Disk Access to read your Messages history."; return }
        let names = ContactsSync.isAuthorized ? ((try? contacts.namesByPhoneKey()) ?? [:]) : [:]
        var skip: Set<String> = []
        if !AppSettings.myPhone.isEmpty { skip.insert(Phone.key(AppSettings.myPhone)) }
        do {
            let r = try FriendFinder.importTexted(since: Date().addingTimeInterval(-365 * 86400), store: store, chat: chat,
                                                 names: names, skipping: skip)
            let g = try FriendFinder.importGroupChats(since: Date().addingTimeInterval(-365 * 86400), store: store, chat: chat,
                                                      names: names, skipping: skip)
            reload()
            banner = "Added \(r.named + g.named) people from your Contacts (\(r.named) you text one-on-one, \(g.named) from group chats)"
                + (r.unnamed + g.unnamed > 0 ? ", plus \(r.unnamed + g.unnamed) numbers with no Contacts card on their own lists — look those over before texting." : ".")
        } catch { errorMessage = error.localizedDescription }
    }

    /// Saves everyone on `ids` who has ever written back as a list.
    @discardableResult
    func saveRepliedList(from ids: [Int64], name: String, recent: Bool = false) -> Int64? {
        let replied = people.filter { ids.contains($0.id) && reply(for: $0, recent: recent) != nil && !$0.blocked }.map(\.id)
        guard let id = try? store.createList(name: name) else { return nil }
        try? store.addToList(listID: id, personIDs: replied)
        reload()
        banner = "Saved \(replied.count) people who've written back as “\(name)”."
        return id
    }

    /// Notices people who already have a Contacts card (added by hand, on your iPhone, or by an earlier run),
    /// so the People list shows the Contacts icon for everyone who really has a card.
    /// Names on your Contacts cards, by phone key — to spot people whose name in Huddle doesn't match.
    var contactNames: [String: (first: String, last: String)] = [:]

    /// Why someone needs a look (missing names, a name that differs from their Contacts card, no card), or nil.
    func needsLook(_ p: Person) -> String? {
        if p.blocked { return nil }
        let first = p.firstName.trimmingCharacters(in: .whitespaces), last = p.lastName.trimmingCharacters(in: .whitespaces)
        if first.isEmpty && last.isEmpty { return "No name" }
        if first.isEmpty { return "No first name — {first} texts skip them" }
        if let card = contactNames[Phone.key(p.phone)] {
            let same = card.first.caseInsensitiveCompare(first) == .orderedSame && card.last.caseInsensitiveCompare(last) == .orderedSame
            if !same, !(card.last.isEmpty && card.first.caseInsensitiveCompare(first) == .orderedSame) {
                return "Contacts says “\([card.first, card.last].filter { !$0.isEmpty }.joined(separator: " "))”"
            }
        }
        if last.isEmpty { return "No last name" }
        if p.contactID == nil, !personalOnly.contains(p.id), ContactsSync.isAuthorized { return "Not in your Contacts" }
        return nil
    }

    func linkContacts() {
        if ContactsSync.isAuthorized { contactNames = (try? contacts.namesByPhoneKey()) ?? [:] }
        guard ContactsSync.isAuthorized, let cards = try? contacts.cardsByPhoneKey() else { return }
        var changed = false
        for p in people where p.contactID == nil {
            if let id = cards[Phone.key(p.phone)] { try? store.setContactID(personID: p.id, id); changed = true }
        }
        if changed { people = (try? store.people()) ?? people }
    }

    // MARK: permissions

    func checkPermissions() {
        permissions.messagesHistory = chat.canRead()
        permissions.contacts = ContactsSync.isAuthorized
        permissions.contactsDenied = ContactsSync.wasDenied
        if permissions.contacts { contactGroups = (try? contacts.groups()) ?? [] }
    }

    func checkMessagesAccounts() async {
        do {
            permissions.accounts = try await MessagesSender.accounts()
            permissions.accountsError = nil
            store.setMeta("automation_ok", "1")
            if permissions.hasRCS { store.setMeta("rcs_unavailable", nil) } else { store.setMeta("rcs_unavailable", "1") }
        } catch {
            permissions.accountsError = error.localizedDescription
        }
    }

    func requestContacts() async {
        _ = await contacts.requestAccess()
        checkPermissions()
    }

    func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    // MARK: people

    func importLegacy() {
        do {
            let s = try LegacyImport.run(into: store)
            reload()
            banner = "Brought over \(s.people) people (\(s.lists.joined(separator: ", "))), \(s.blocked) opted-out numbers, and \(s.history) past sends."
        } catch { errorMessage = error.localizedDescription }
    }

    func importCSV(url: URL, listName: String?) {
        guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
            errorMessage = "Couldn't read that file."
            return
        }
        let parsed = PeopleCSV.read(text)
        do {
            var ids: [Int64] = []
            for p in parsed.people { ids.append(try store.upsertPerson(first: p.firstName, last: p.lastName, phone: p.phone)) }
            if let listName, !listName.isEmpty {
                let lid = try store.createList(name: listName)
                try store.addToList(listID: lid, personIDs: ids)
            }
            reload()
            var msg = "Imported \(parsed.people.count) people."
            if !parsed.badRows.isEmpty { msg += " Skipped \(parsed.badRows.count) rows without a usable phone number." }
            banner = msg
        } catch { errorMessage = error.localizedDescription }
    }

    /// Pulls a Contacts group into Huddle so it can be used as a send list.
    func loadContactsGroup(_ id: String) -> [Int64] {
        guard let members = try? contacts.members(ofGroup: id) else { return [] }
        var ids: [Int64] = []
        for m in members {
            guard let phone = m.phones.lazy.compactMap(Phone.normalize).first else { continue }
            if let pid = try? store.upsertPerson(first: m.firstName, last: m.lastName, phone: phone) {
                try? store.setContactID(personID: pid, m.identifier)
                ids.append(pid)
            }
        }
        reload()
        return ids
    }

    func addPerson(first: String, last: String, phone: String, listID: Int64?) -> String? {
        guard Phone.normalize(phone) != nil else { return "That doesn't look like a phone number." }
        do {
            let id = try store.upsertPerson(first: first, last: last, phone: phone)
            if let listID { try store.addToList(listID: listID, personIDs: [id]) }
            reload()
            return nil
        } catch { return error.localizedDescription }
    }

    func save(_ p: Person) {
        do { try store.savePerson(p); reload() } catch { errorMessage = error.localizedDescription }
    }

    func syncAllToContacts(_ ids: [Int64]) async -> String {
        if !ContactsSync.isAuthorized { await requestContacts() }
        guard ContactsSync.isAuthorized else { return "Huddle doesn't have access to Contacts yet." }
        do {
            let group = try contacts.ensureGroup(named: AppSettings.contactsGroup)
            var created = 0, added = 0
            for id in ids {
                guard let p = person(id), !p.blocked else { continue }
                let r = try contacts.upsert(first: p.firstName, last: p.lastName, phone: p.phone, group: group)
                try? store.setContactID(personID: id, r.identifier)
                if r.outcome == .created { created += 1 } else if r.outcome == .addedToGroup { added += 1 }
            }
            reload()
            contactGroups = (try? contacts.groups()) ?? []
            return "Contacts updated: \(created) new, \(added) added to “\(AppSettings.contactsGroup)”, the rest were already there."
        } catch { return "Contacts error: \(error.localizedDescription)" }
    }

    // MARK: composing

    var draftPeople: [Person] {
        switch draft.source {
        case .everyone: return people.filter { !personalOnly.contains($0.id) }
        case .list(let id):
            let members = lists.first { $0.id == id }?.memberIDs ?? []
            return people.filter { members.contains($0.id) }
        case .contactsGroup:
            return people.filter { draft.selected.contains($0.id) || draftSourceIDs.contains($0.id) }
        }
    }
    var draftSourceIDs: Set<Int64> = []

    func setSource(_ source: Draft.Source) {
        draft.source = source
        switch source {
        case .contactsGroup(let gid):
            draftSourceIDs = Set(loadContactsGroup(gid))
        default:
            draftSourceIDs = []
        }
        draft.selected = Set(draftPeople.filter { skipReason(for: $0) == nil }.map(\.id))
    }

    private var alreadyGotCache: (key: String, phones: Set<String>) = ("", [])

    func alreadyGot() -> Set<String> {
        let key = Store.eventKey(draft.eventName)
        if alreadyGotCache.key != key { alreadyGotCache = (key, (try? store.alreadyGot(event: draft.eventName)) ?? []) }
        return alreadyGotCache.phones
    }

    /// Anyone who got any reminder yesterday or today (start of yesterday, local time).
    func textedRecently() -> Set<String> {
        let since = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86400)
        if textedRecentlyCache.since != since || Date().timeIntervalSince(textedRecentlyCache.at) > 60 {
            textedRecentlyCache = (since, Date(), (try? store.textedSince(since)) ?? [])
        }
        return textedRecentlyCache.phones
    }
    @ObservationIgnored private var textedRecentlyCache: (since: Date, at: Date, phones: Set<String>) = (.distantPast, .distantPast, [])

    func skipReason(for p: Person) -> String? {
        if p.blocked { return p.blockedReason.isEmpty ? "Opted out" : "Opted out — \(p.blockedReason)" }
        if !draft.includeAlreadySent, !draft.eventName.isEmpty, alreadyGot().contains(Phone.key(p.phone)) {
            return "Already got “\(draft.eventName)”"
        }
        if !draft.includeTextedRecently, textedRecently().contains(Phone.key(p.phone)) {
            return "Already texted yesterday or today"
        }
        if p.firstName.trimmingCharacters(in: .whitespaces).isEmpty,
           draft.versions.contains(where: { $0.contains("{first}") || $0.contains("{{firstName}}") }) {
            return "No first name — add one in People"
        }
        return nil
    }

    /// After the reminder name changes, untick anyone who's now skipped (e.g. already got it).
    func dropSkippedFromSelection() {
        let skipped = Set(draftPeople.filter { skipReason(for: $0) != nil }.map(\.id))
        draft.selected.subtract(skipped)
    }

    var draftRecipients: [Person] {
        draftPeople.filter { draft.selected.contains($0.id) && skipReason(for: $0) == nil }
    }

    /// False once Messages has told us this Mac has no RCS account (then green texts go as plain SMS).
    /// Re-enabled if the Setup check later finds an RCS account.
    var canSendRCS: Bool { store.meta("rcs_unavailable") == nil }

    func plannedService(for p: Person) -> Service {
        // Android friends whose conversation macOS has switched to RCS: send RCS. Plain SMS into those
        // conversations caused nearly all the "Not Delivered (error 4)" failures (15 of 19 in Nov 2026).
        // But never override someone known to be on iMessage: macOS can mark an iPhone friend's conversation RCS,
        // and on Nov 24 2026 four iPhone users got green texts that never left the iPhone because of it.
        if p.service == .iMessage { return .iMessage }
        if canSendRCS, let convo = try? chat.conversationService(for: p.phone), convo == .rcs { return .rcs }
        if let s = p.service { return s }
        if let s = try? chat.lastWorkingService(for: p.phone) { return s }
        return .iMessage
    }

    // MARK: ETA

    struct ETA {
        var seconds: Double
        var finish: Date
        var crossesNight: Bool
        var learned: Bool
    }

    /// When the last text will go out, honouring the 8am–8pm window and learning from past sends.
    func eta(blue: Int, green: Int, pacing: String, start: Date) -> ETA {
        let learned = store.learnedPace(pacing)
        let useLearned = learned.blue != nil || learned.green != nil
        let seconds = PacingProfile.named(pacing).estimateSeconds(blue: blue, green: green, learned: useLearned ? learned : nil)
        let r = SendingWindow.finish(start: start, workSeconds: seconds, startHour: AppSettings.startHour, endHour: AppSettings.endHour)
        return ETA(seconds: seconds, finish: r.finish, crossesNight: r.crossesNight, learned: useLearned)
    }

    static func clock(_ d: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(d) { return time }
        if Calendar.current.isDateInTomorrow(d) { return "tomorrow \(time)" }
        return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    static func duration(_ s: Double) -> String {
        let m = Int((s / 60).rounded())
        if m < 2 { return "about a minute" }
        if m < 60 { return "about \(m) min" }
        return "about \(m / 60) hr \(m % 60) min"
    }

    var cleanVersions: [String] { draft.versions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }

    func startDraft() {
        let recipients = draftRecipients
        let versions = cleanVersions
        guard !recipients.isEmpty, !versions.isEmpty else { return }
        let order = recipients.shuffled()   // a natural order, not alphabetical
        let assignment = Template.assignVersions(count: order.count, versions: versions.count)
        var sends: [Store.NewSend] = []
        for (i, p) in order.enumerated() {
            let service = plannedService(for: p)
            if p.service == nil { try? store.setService(personID: p.id, service) }
            // Curly quotes/dashes the Mac auto-inserts would cut an SMS from 160 to 70 characters; send plain ones.
            let body = SMSText.straighten(Template.render(versions[assignment[i]], first: p.firstName, last: p.lastName))
            sends.append(.init(person: p, body: body, service: service))
        }
        let name = draft.eventName.trimmingCharacters(in: .whitespaces).isEmpty
            ? "Reminder \(Date().formatted(date: .abbreviated, time: .omitted))" : draft.eventName.trimmingCharacters(in: .whitespaces)
        do {
            let id = try store.createCampaign(name: name, versions: versions, sends: sends,
                                              scheduledAt: draft.scheduleLater ? draft.scheduledAt : nil,
                                              practice: draft.practice, addToContacts: draft.addToContacts && !draft.practice,
                                              pacing: draft.pacing)
            if draft.greenFromIPhone, !draft.practice, !draft.scheduleLater { handGreenToIPhone(campaignID: id, name: name) }
            if let c = try store.campaign(id: id) { engine.begin(c) }
            let keep = draft
            draft = Draft()
            draft.source = keep.source
            draft.pacing = keep.pacing
            reload()
            selection = .activity
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: green texts from the iPhone

    /// Marks this send's green texts "On iPhone" and writes the list the Huddle Send Shortcut reads.
    func handGreenToIPhone(campaignID: Int64, name: String) {
        guard let sends = try? store.sends(campaignID: campaignID) else { return }
        var handed: [SendItem] = []
        for var s in sends where s.service.isRelayed && (s.status == .queued || s.status == .onIPhone) {
            s.status = .onIPhone
            s.note = ""
            try? store.saveSend(s)
            handed.append(s)
        }
        writeIPhoneList(handed, name: name, pacing: draft.pacing)
    }

    /// Puts the texts still waiting on the iPhone back into the list (e.g. the Shortcut was stopped partway).
    func resendListToIPhone(campaignID: Int64) {
        guard let c = campaigns.first(where: { $0.id == campaignID }) ?? (try? store.campaign(id: campaignID)) ?? nil else { return }
        let waiting = ((try? store.sends(campaignID: campaignID)) ?? []).filter { $0.status == .onIPhone }
        writeIPhoneList(waiting, name: c.name, pacing: c.pacing)
        engine.iPhoneListCleared = false
    }

    private func writeIPhoneList(_ items: [SendItem], name: String, pacing: String) {
        guard !items.isEmpty else { return }
        do {
            let minutes = try IPhoneBatch.write(name: name, texts: items.map { .init(phone: $0.phone, message: $0.body) },
                                                pacing: pacing)
            nudgeIPhone(count: items.count, name: name)
            banner = "\(items.count) green text\(items.count == 1 ? " is" : "s are") ready for your iPhone. In about a minute, open Shortcuts on your iPhone and tap “\(IPhoneBatch.shortcutName).” It takes about \(minutes) min — keep the phone unlocked with Shortcuts open."
        } catch {
            errorMessage = "Couldn't save the list for your iPhone: \(error.localizedDescription)"
        }
    }

    /// Texts you a link that runs Huddle Send, so starting the iPhone part is one tap.
    func nudgeIPhone(count: Int, name: String) {
        let me = AppSettings.myPhone
        guard Phone.normalize(me) != nil else { return }
        let body = "Huddle: \(count) green text\(count == 1 ? "" : "s") for “\(name)” are ready. Wait a minute, then tap to send them from your iPhone: \(IPhoneBatch.runLink)"
        Task { try? await MessagesSender.send(body, to: me, via: .iMessage) }
    }

    /// Builds the Huddle Send Shortcut, signs it, and opens it in Shortcuts so you can press Add Shortcut.
    func installIPhoneShortcut() async -> String? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("huddle-shortcut", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let unsigned = dir.appendingPathComponent("unsigned.shortcut")
        let signed = dir.appendingPathComponent("\(IPhoneBatch.shortcutName).shortcut")
        do {
            try IPhoneBatch.shortcutPlist().write(to: unsigned)
            try? FileManager.default.removeItem(at: signed)
            if !FileManager.default.fileExists(atPath: IPhoneBatch.fileURL.path) { try IPhoneBatch.clear() }
            let ok = await Task.detached { () -> Bool in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                p.arguments = ["sign", "--mode", "anyone", "--input", unsigned.path, "--output", signed.path]
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
            }.value
            guard ok, FileManager.default.fileExists(atPath: signed.path) else { return "Couldn't sign the Shortcut. Make sure you're signed in to iCloud." }
            NSWorkspace.shared.open(signed)
            UserDefaults.standard.set(true, forKey: "greenFromIPhone")
            draft.greenFromIPhone = true
            return nil
        } catch { return error.localizedDescription }
    }

    func sendTestToMe() async -> String {
        let me = AppSettings.myPhone
        guard Phone.normalize(me) != nil else { return "Add your own number in Settings first." }
        guard let version = cleanVersions.first else { return "Write the message first." }
        let sample = draftRecipients.first
        let body = SMSText.straighten(Template.render(version, first: sample?.firstName ?? "Friend", last: sample?.lastName ?? ""))
        do {
            try await MessagesSender.send(body, to: me, via: .iMessage)
            return "Test sent to you."
        } catch { return error.localizedDescription }
    }

    /// Developer check: import the old list into a throwaway data folder and run a practice send on 12 people.
    private func runPracticeAutotest() {
        importLegacy()
        guard let list = lists.first else { return }
        setSource(.list(list.id))
        draft.selected = Set(draftRecipients.prefix(12).map(\.id))
        draft.eventName = "Autotest practice"
        draft.versions = ["{first}, this is a practice run.", "Hi {first} - practice run, nothing is sent."]
        draft.practice = true
        startDraft()
    }

    // MARK: fix failed texts

    var failed: [FailedText] = []
    /// How each failed text will be resent (RCS if the conversation is RCS now).
    var resendService: [Int64: Service] = [:]
    var failedDays = 2
    var failedScannedAt: Date?

    func scanFailed() {
        permissions.messagesHistory = chat.canRead()
        guard permissions.messagesHistory else { failed = []; return }
        let since = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-Double(failedDays - 1) * 86400)
        let all = (try? chat.failedOutgoing(since: since)) ?? []
        // Leave out opted-out people and anyone Huddle is already handling in the current send.
        let busy = Set(engine.items.filter { !$0.status.isFinished }.map { Phone.key($0.phone) })
        let confirmed = (try? store.confirmedRowIDs()) ?? []
        confirmedCount = all.filter { confirmed.contains($0.rowID) }.count
        failed = all.filter { f in
            let key = Phone.key(f.phone)
            if confirmed.contains(f.rowID) { return false }   // you checked your iPhone: it went
            if busy.contains(key) { return false }
            if let p = people.first(where: { Phone.key($0.phone) == key }), p.blocked { return false }
            return true
        }
        // The ones that never left your iPhone go first; "probably went" ones after.
        failed = failed.filter { !$0.wasSent } + failed.filter(\.wasSent)
        resendService = Dictionary(uniqueKeysWithValues: failed.map { f in
            let person = people.first(where: { Phone.key($0.phone) == Phone.key(f.phone) })
            if person?.service == .iMessage { return (f.rowID, Service.iMessage) }   // falls back to a text if iMessage fails
            return (f.rowID, canSendRCS && (try? chat.conversationService(for: f.phone)) == .rcs ? Service.rcs : Service.sms)
        })
        failedScannedAt = Date()
    }

    /// How many in this time range you've marked as delivered (hidden from the list).
    var confirmedCount = 0

    /// You checked these on your iPhone and they were delivered: hide them for good.
    func markDelivered(_ ids: Set<Int64>) {
        let chosen = failed.filter { ids.contains($0.rowID) }
        do {
            try store.confirmDelivered(chosen.map { ($0.rowID, $0.phone) })
            for f in chosen {
                if let p = people.first(where: { Phone.key($0.phone) == Phone.key(f.phone) }) {
                    try? store.markTexted(personID: p.id, at: f.date)
                }
            }
            scanFailed()
            reload()
            banner = chosen.count == 1 ? "Marked as delivered." : "Marked \(chosen.count) as delivered."
        } catch { errorMessage = error.localizedDescription }
    }

    /// Stop texting these people: they're kept on file as opted out so no list or import brings them back.
    func removeFromTexting(_ ids: Set<Int64>, reason: String) {
        let chosen = failed.filter { ids.contains($0.rowID) }
        var names: [String] = []
        for f in chosen {
            let key = Phone.key(f.phone)
            let known = people.first { Phone.key($0.phone) == key }
            guard let pid = known?.id ?? (try? store.upsertPerson(first: "", last: "", phone: f.phone)) else { continue }
            try? store.setBlocked(personID: pid, true, reason: reason)
            names.append(known?.displayName ?? Phone.pretty(f.phone))
        }
        reload()
        scanFailed()
        if !names.isEmpty {
            banner = "\(names.joined(separator: ", ")) won't be texted again. To undo: People → right-click → Allow texts again."
        }
    }

    func unhideConfirmed() {
        try? store.clearConfirmed()
        scanFailed()
    }

    func name(forPhone phone: String) -> String {
        let key = Phone.key(phone)
        return people.first { Phone.key($0.phone) == key }?.displayName ?? Phone.pretty(phone)
    }

    /// Resends the exact text that failed, with Huddle's automatic retries.
    func resendFailed(_ ids: Set<Int64>, practice: Bool) {
        let chosen = failed.filter { ids.contains($0.rowID) && !$0.text.isEmpty }
        guard !chosen.isEmpty else { return }
        var sends: [Store.NewSend] = []
        for f in chosen {
            let key = Phone.key(f.phone)
            let known = people.first { Phone.key($0.phone) == key }
            guard let pid = try? store.upsertPerson(first: known?.firstName ?? "", last: known?.lastName ?? "", phone: f.phone),
                  let person = try? store.person(id: pid) else { continue }
            // Same choice the list shows: iMessage for iPhone friends, RCS if the conversation is RCS, else SMS.
            sends.append(.init(person: person, body: SMSText.straighten(f.text), service: resendService[f.rowID] ?? .sms))
        }
        let name = "Resend Not Delivered – \(Date().formatted(date: .abbreviated, time: .shortened))"
        do {
            let id = try store.createCampaign(name: name, versions: [], sends: sends.shuffled(), scheduledAt: nil,
                                              practice: practice, addToContacts: !practice, pacing: "Normal")
            if let c = try store.campaign(id: id) { engine.begin(c) }
            reload()
            failed.removeAll { ids.contains($0.rowID) }
            selection = .activity
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: STOP replies

    private func startStopScanner() {
        stopScanTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.scanForStops()
                try? await Task.sleep(for: .seconds(45))
            }
        }
    }

    func scanForStops() {
        guard permissions.messagesHistory || chat.canRead() else { return }
        permissions.messagesHistory = true
        guard let last = store.meta("stop_scan_rowid").flatMap(Int64.init) else {
            if let max = try? chat.maxRowID() { store.setMeta("stop_scan_rowid", String(max)) }
            return
        }
        guard let incoming = try? chat.incoming(afterRowID: last) else { return }
        var newest = last
        var stopped: [String] = []
        for m in incoming {
            newest = max(newest, m.rowID)
            guard StopDetector.isOptOut(m.text), let p = try? store.person(phone: m.handle), !p.blocked else { continue }
            try? store.setBlocked(personID: p.id, true, reason: "Replied “\(m.text.prefix(30))” on \(m.date.formatted(date: .abbreviated, time: .omitted))")
            stopped.append(p.firstName.isEmpty ? Phone.pretty(p.phone) : p.firstName)
        }
        store.setMeta("stop_scan_rowid", String(newest))
        if !stopped.isEmpty {
            reload()
            banner = "\(stopped.joined(separator: ", ")) replied STOP — Huddle won't text them again. (You can undo this in People.)"
        }
    }

    // MARK: replies

    struct Reply: Identifiable { let id: Int64; let name: String; let phone: String; let text: String; let date: Date }

    /// Android/RCS reactions arrive as text like `Loved “Hey, Rick…”` — not real replies.
    static func isTextReaction(_ t: String) -> Bool {
        let verbs = ["Loved", "Liked", "Disliked", "Laughed at", "Emphasized", "Questioned", "Reacted"]
        return verbs.contains { t.hasPrefix($0 + " “") || t.hasPrefix($0 + " \"") || t.hasPrefix($0 + " ") && t.contains("“") && t.hasSuffix("”") }
    }

    struct InboxReply: Identifiable { let reply: Reply; let campaign: String; var id: Int64 { reply.id } }

    /// Replies to every real send in the last `days` days, newest first.
    func allReplies(days: Int = 30) -> [InboxReply] {
        let since = Date().addingTimeInterval(-Double(days) * 86400)
        var seen = Set<Int64>(), out: [InboxReply] = []
        for c in campaigns where !c.practice && (c.startedAt ?? c.createdAt) >= since {
            for r in replies(campaignID: c.id) where seen.insert(r.id).inserted { out.append(.init(reply: r, campaign: c.name)) }
        }
        return out.sorted { $0.reply.date > $1.reply.date }
    }

    func replies(campaignID: Int64) -> [Reply] {
        guard let sends = try? store.sends(campaignID: campaignID) else { return [] }
        var out: [Reply] = []
        for s in sends {
            guard let since = s.firstSentAt, let msgs = try? chat.incoming(from: s.phone, since: since, limit: 10) else { continue }
            out += msgs.filter { !$0.text.isEmpty && !Self.isTextReaction($0.text) }.map { Reply(id: $0.rowID, name: person(s.personID)?.displayName ?? s.firstName, phone: s.phone, text: $0.text, date: $0.date) }
        }
        return out.sorted { $0.date > $1.date }
    }
}
