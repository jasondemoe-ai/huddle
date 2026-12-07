import Foundation
import Testing
@testable import HuddleCore

@Suite struct PhoneTests {
    @Test func normalize() {
        #expect(Phone.normalize("(541) 555-0110") == "+15415550110")
        #expect(Phone.normalize("1-541-555-0110") == "+15415550110")
        #expect(Phone.normalize("+1 541 555 0110") == "+15415550110")
        #expect(Phone.normalize("+44 20 7946 0958") == "+442079460958")
        #expect(Phone.normalize("911") == nil)
        #expect(Phone.normalize("") == nil)
        #expect(Phone.pretty("+15415550110") == "(541) 555-0110")
        #expect(Phone.key("+15415550110") == "5415550110")
        #expect(Phone.variants("+15415550110").contains("5415550110"))
    }
}

@Suite struct SMSTextTests {
    // Today's real reminder, as the Mac auto-corrected it (curly apostrophe in "I’d").
    let curly = "Martin. No men\u{2019}s pizza lunch this week due to the holiday. Same for DEC. If you need a lunch buddy before JAN, reply to this text. I\u{2019}d be happy to meet w/ you! ~Leader J"

    @Test func curlyQuoteTriplesTheTexts() {
        let info = SMSText.analyze(curly)
        #expect(info.encoding == .ucs2)
        #expect(info.segments == 3)
        let fixed = SMSText.analyze(SMSText.straighten(curly))
        #expect(fixed.encoding == .gsm7)
        #expect(fixed.segments <= 2)
    }

    @Test func gsmLimits() {
        #expect(SMSText.analyze(String(repeating: "a", count: 160)).segments == 1)
        #expect(SMSText.analyze(String(repeating: "a", count: 161)).segments == 2)
        #expect(SMSText.analyze("Hi 😊").encoding == .ucs2)
        #expect(SMSText.analyze("Cost €5").units == 8) // € counts double
    }

    @Test func links() {
        #expect(SMSText.hasShortenedLink("see bit.ly/abc"))
        #expect(SMSText.links(in: "Map: https://maps.apple.com/x").count == 1)
    }
}

@Suite struct TemplateTests {
    @Test func render() {
        #expect(Template.render("Hi {first}!", first: "Ben") == "Hi Ben!")
        #expect(Template.render("{{firstName}}. Lunch today", first: "Ben") == "Ben. Lunch today")
        #expect(Template.unknownTokens("Hi {frist}") == ["{frist}"])
        #expect(Template.unknownTokens("Hi {first} {{firstName}}").isEmpty)
    }

    @Test func versionsNeverRepeatBackToBack() {
        let a = Template.assignVersions(count: 60, versions: 3, seed: 7)
        #expect(a.count == 60)
        for i in 1..<a.count { #expect(a[i] != a[i - 1]) }
        #expect(Set(a) == [0, 1, 2])
    }
}

@Suite struct PacingTests {
    @Test func gapsInRangeWithBreaks() {
        var pacer = Pacer(profile: .normal, rng: SeededRandom(seed: 1))
        var breaks = 0
        for _ in 0..<100 {
            let (s, isBreak) = pacer.gap(after: .sms)
            if isBreak { breaks += 1; #expect(PacingProfile.normal.breakLength.contains(s)) }
            else { #expect(s >= 30 && s <= 60 + 45) }
        }
        #expect(breaks >= 4)
    }
}

@Suite struct ETATests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c }
    func at(_ h: Int, _ m: Int, day: Int = 24) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))! }

    @Test func finishesSameEvening() {
        let r = SendingWindow.finish(start: at(18, 30), workSeconds: 45 * 60, startHour: 8, endHour: 20, calendar: cal)
        #expect(r.finish == at(19, 15))
        #expect(!r.crossesNight)
    }

    @Test func pausesAtEightAndFinishesNextMorning() {
        let r = SendingWindow.finish(start: at(19, 30), workSeconds: 90 * 60, startHour: 8, endHour: 20, calendar: cal)
        #expect(r.finish == at(9, 0, day: 25))   // 30 min tonight, 60 min from 8am
        #expect(r.crossesNight)
    }

    @Test func scheduledBeforeWindowStartsAtEight() {
        let r = SendingWindow.finish(start: at(6, 0, day: 25), workSeconds: 30 * 60, startHour: 8, endHour: 20, calendar: cal)
        #expect(r.finish == at(8, 30, day: 25))
    }

    @Test func learnedGapsAreUsed() {
        let learned = LearnedPace(blue: 30, green: 120, samples: 9)
        // 1 + 4 blue... first text free: 5 blue * 30 + (5-1) green * 120
        #expect(PacingProfile.gentle.estimateSeconds(blue: 5, green: 5, learned: learned) == 5 * 30 + 4 * 120)
        #expect(PacingProfile.normal.estimateSeconds(blue: 0, green: 0) == 0)
    }

    @Test func learnsFromRealSends() throws {
        let store = try Store(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var people: [Person] = []
        for i in 0..<8 { let id = try store.upsertPerson(first: "P\(i)", last: "", phone: "54155500\(10 + i)"); people.append(try #require(try store.person(id: id))) }
        let cid = try store.createCampaign(name: "T", versions: ["x"], sends: people.enumerated().map { .init(person: $1, body: "x", service: $0 % 2 == 0 ? .sms : .iMessage) },
                                           scheduledAt: nil, practice: false, addToContacts: false, pacing: "Gentle")
        var t = 1_800_000_000.0
        for var s in try store.sends(campaignID: cid) {
            s.firstSentAt = Date(timeIntervalSince1970: t)
            try store.saveSend(s)
            t += s.service.isRelayed ? 120 : 40
        }
        let learned = store.learnedPace("Gentle")
        #expect(learned.green == 120)
        #expect(learned.blue == 40)
    }
}

@Suite struct DeliveryPolicyTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func row(error: Int = 0, delivered: Bool = false, service: String = "SMS") -> ChatMessage {
        ChatMessage(rowID: 1, text: "x", date: t0, isFromMe: true, serviceRaw: service, error: error,
                    isDelivered: delivered, isSent: true, handle: "+15415551234")
    }
    let fixed: (ClosedRange<Double>) -> Double = { $0.lowerBound }

    @Test func relayedError4IsNotResentAutomatically() {
        // Nov 24 2026: the Mac said error 4 but the iPhone showed these delivered. Never auto-resend them.
        for service in [Service.sms, .rcs] {
            let d = DeliveryPolicy.decide(service: service, tries: 1, lastSentAt: t0, row: row(error: 4, service: service.rawValue), now: t0 + 240, random: fixed)
            guard case .checkPhone = d else { Issue.record("expected checkPhone for \(service), got \(d)"); return }
        }
    }

    @Test func neverReachedMessagesIsRetriedThenGivenUp() {
        let d1 = DeliveryPolicy.decide(service: .sms, tries: 1, lastSentAt: t0, row: nil, now: t0 + 200, random: fixed)
        guard case .retry(let delay, .sms, _) = d1 else { Issue.record("expected retry"); return }
        #expect(delay == 60)
        let d3 = DeliveryPolicy.decide(service: .sms, tries: 3, lastSentAt: t0, row: nil, now: t0 + 200, random: fixed)
        guard case .giveUp = d3 else { Issue.record("expected give up, got \(d3)"); return }
    }

    @Test func iMessageFailureFallsBackToSMS() {
        let d = DeliveryPolicy.decide(service: .iMessage, tries: 1, lastSentAt: t0, row: row(error: 22, service: "iMessage"), now: t0 + 5, random: fixed)
        guard case .retry(_, let s, _) = d else { Issue.record("expected retry"); return }
        #expect(s == .sms)
    }

    @Test func keepsWatchingGreenTextsForMinutes() {
        #expect(DeliveryPolicy.decide(service: .sms, tries: 1, lastSentAt: t0, row: row(), now: t0 + 60) == .keepWatching)
        #expect(DeliveryPolicy.decide(service: .sms, tries: 1, lastSentAt: t0, row: row(), now: t0 + 600) == .keepWatching)
        #expect(DeliveryPolicy.decide(service: .sms, tries: 1, lastSentAt: t0, row: row(), now: t0 + 13 * 60) == .sentOK)
        #expect(DeliveryPolicy.decide(service: .iMessage, tries: 1, lastSentAt: t0, row: row(delivered: true), now: t0 + 3) == .delivered)
    }

    @Test func missingRow() {
        #expect(DeliveryPolicy.decide(service: .sms, tries: 1, lastSentAt: t0, row: nil, now: t0 + 30) == .keepWatching)
        guard case .retry = DeliveryPolicy.decide(service: .sms, tries: 1, lastSentAt: t0, row: nil, now: t0 + 200, random: fixed) else {
            Issue.record("expected retry"); return
        }
    }

    @Test func relayCooldown() {
        var r = RelayHealth()
        #expect(r.recordFailure(at: t0) == nil)
        #expect(r.recordFailure(at: t0) == 240)
        #expect(r.isCoolingDown(at: t0 + 100))
        #expect(!r.isCoolingDown(at: t0 + 300))
        r.recordSuccess()
        #expect(!r.shouldPauseEverything)
        for _ in 0..<6 { r.recordFailure(at: t0) }
        #expect(r.shouldPauseEverything)
    }
}

@Suite struct FailedTextTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func m(_ id: Int64, _ handle: String, _ text: String, error: Int, at offset: Double) -> ChatMessage {
        ChatMessage(rowID: id, text: text, date: t0 + offset, isFromMe: true, serviceRaw: "SMS", error: error,
                    isDelivered: false, isSent: true, handle: handle)
    }

    @Test func findsOnlyStillFailedPeople() {
        let lunch = "Alan. No men's pizza lunch this week due to the holiday."
        let rows = [   // newest first
            m(9, "+15415550111", lunch, error: 4, at: 90),           // Alan: tried again, failed again
            m(8, "+15415550112", "Neil. No men's pizza lunch this week due to the holiday.", error: 0, at: 80), // Neil: retry worked
            m(7, "+15415550111", lunch, error: 4, at: 70),
            m(6, "+15415550112", "Neil. No men's pizza lunch this week due to the holiday.", error: 4, at: 60),
            m(5, "+15415550113", "Carl. No lunch this week.", error: 4, at: 50),   // Carl: failed, then...
            m(4, "+15415550113", "Carl. No lunch this week.", error: 0, at: 40),   // ...an earlier copy had gone through
            m(3, "+15415550114", "Owen. No lunch this week.", error: 4, at: 30),      // Owen: failed once
            m(2, "88888", "Your code is 1234", error: 4, at: 20),                     // short code: ignore
        ]
        let failed = MessagesDB.findFailures(in: rows)
        #expect(failed.map(\.phone) == ["+15415550111", "+15415550114"])
        #expect(failed.first?.failedCopies == 2)
    }

    @Test func replyMeansTheyGotIt() {
        // Erik: SMS marked Not Delivered, but he replied (over RCS) afterwards.
        let reply = ChatMessage(rowID: 11, text: "Thanks. Great idea.", date: t0 + 100, isFromMe: false,
                                serviceRaw: "RCS", error: 0, isDelivered: false, isSent: false, handle: "+15415550115")
        let rows = [reply, m(10, "+15415550115", "Erik. No men's pizza lunch this week.", error: 4, at: 50)]
        #expect(MessagesDB.findFailures(in: rows).isEmpty)
    }
}

@Suite struct SendErrorTests {
    @Test func hiccupIsNotAMissingAccount() {
        // A bare "can't get" (-1728) while Messages wakes up must not be read as "no iMessage on this Mac".
        let hiccup = MessagesSender.classify("execution error: Messages got an error: Can’t get participant \"+15415550116\". (-1728)", service: .iMessage)
        #expect(hiccup != .noAccount(.iMessage))
        let missing = MessagesSender.classify("execution error: Messages got an error: Can’t get account 1 whose service type = RCS. (-1728)", service: .rcs)
        #expect(missing == .noAccount(.rcs))
        #expect(MessagesSender.classify("Not authorized to send Apple events to Messages. (-1743)", service: .sms) == .automationDenied)
    }
}

@Suite struct StopTests {
    @Test(arguments: ["STOP", "Stop.", "please stop", "Unsubscribe", "Remove me from the list", "stop texting me!"])
    func optOut(_ text: String) { #expect(StopDetector.isOptOut(text)) }

    @Test(arguments: ["I'm in!", "Cancel me for this week, sorry", "end of the month works", "Can't stop thinking about pizza",
                      "Reply STOP to opt out of marketing messages from our store, msg & data rates may apply"])
    func notOptOut(_ text: String) { #expect(!StopDetector.isOptOut(text)) }
}

@Suite struct CSVTests {
    @Test func peopleCSV() {
        let text = "First Name,Last Name,Phone Number,Email\nMartin,Sample,+15415550117,b@x.com\n\"Smith, Jr\",,(541) 555-1234,\nBad,Row,123,\nDup,Dup,541-555-0117,\n"
        let r = PeopleCSV.read(text)
        #expect(r.people.count == 2)
        #expect(r.people[1].firstName == "Smith, Jr")
        #expect(r.badRows.count == 1)
    }
}

@Suite struct StoreTests {
    @Test func personalListsStayOutOfEveryone() throws {
        let store = try Store(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let man = try store.upsertPerson(first: "Ben", last: "Sample", phone: "541-555-0118")
        let mom = try store.upsertPerson(first: "Mom", last: "", phone: "541-555-0100")
        let both = try store.upsertPerson(first: "Gary", last: "P", phone: "541-555-0101")
        let men = try store.createList(name: "Men")
        let fam = try store.createList(name: "Family", personal: true)
        try store.addToList(listID: men, personIDs: [man, both])
        try store.addToList(listID: fam, personIDs: [mom, both])
        #expect(try store.personalOnlyIDs() == [mom])   // Gary is also in the men's list, so he stays in Everyone
        #expect(try store.lists().first { $0.id == fam }?.personal == true)
    }

    @Test func storeRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try Store(folder: dir)
        let id = try store.upsertPerson(first: "Ben", last: "", phone: "541-555-0118")
        #expect(try store.upsertPerson(first: "Benjamin", last: "K", phone: "+15415550118") == id)
        let p = try #require(try store.person(id: id))
        #expect(p.firstName == "Ben")   // keeps the existing name
        #expect(p.lastName == "K")      // fills a blank one
        let list = try store.createList(name: "Men")
        try store.addToList(listID: list, personIDs: [id])
        #expect(try store.lists().first?.memberIDs == [id])
        try store.recordEvent("Men's Lunch – Dec 4", phone: p.phone)
        #expect(try store.alreadyGot(event: "men's lunch - dec 4") == ["5415550118"])
        #expect(try store.textedSince(Date().addingTimeInterval(-60)) == ["5415550118"])
        #expect(try store.textedSince(Date().addingTimeInterval(60)).isEmpty)
        #expect(Person.firstYear(in: "Past state officer 1998-1999") == 1998)
        #expect(Person.firstYear(in: "State officer 2025–2026 · lunch") == 2025)
        #expect(Person.firstYear(in: "Call after 5415551234") == nil)
        #expect(Person.firstYear(in: "") == nil)
        let cid = try store.createCampaign(name: "Lunch", versions: ["Hi {first}"], sends: [.init(person: p, body: "Hi Ben", service: .sms)],
                                           scheduledAt: nil, practice: true, addToContacts: false, pacing: "Normal")
        var s = try #require(try store.sends(campaignID: cid).first)
        s.status = .delivered
        try store.saveSend(s)
        #expect(try store.counts(campaignID: cid).delivered == 1)
    }

    @Test func confirmedTextsAreRemembered() throws {
        let store = try Store(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try store.confirmDelivered([(rowID: 185001, phone: "+15415550111"), (rowID: 185002, phone: "+15415550112")])
        try store.confirmDelivered([(rowID: 185001, phone: "+15415550111")])   // twice is fine
        #expect(try store.confirmedRowIDs() == [185001, 185002])
        try store.clearConfirmed()
        #expect(try store.confirmedRowIDs().isEmpty)
    }

    @Test func attributedBodyParsing() {
        // Minimal typedstream fragment shaped like Messages' attributedBody.
        var bytes: [UInt8] = Array("streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84] + Array("NSString".utf8)
        bytes += [0x01, 0x94, 0x84, 0x01, 0x2B]
        let text = "Hi Ben, lunch is at noon."
        bytes += [UInt8(text.utf8.count)] + Array(text.utf8) + [0x86, 0x84]
        #expect(MessagesDB.textFromAttributedBody(Data(bytes)) == text)
    }

    @Test func legacyImportFromCopy() throws {
        // Uses a copy of the old app's folder so the real files are never touched.
        let src = LegacyImport.folder
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        for name in ["groups.json", "groups", "do_not_send.csv", "contact_services.db", "campaigns.json", "Men-Members_Reg_Attenders.csv"] {
            let from = src.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: from.path) { try FileManager.default.copyItem(at: from, to: tmp.appendingPathComponent(name)) }
        }
        let store = try Store(folder: tmp.appendingPathComponent("store"))
        let summary = try LegacyImport.run(into: store, from: tmp)
        print("legacy import:", summary.people, "people,", summary.lists, "blocked:", summary.blocked, "services:", summary.services, "history:", summary.history)
        #expect(summary.people > 50)
    }
}

@Suite struct IPhoneBatchTests {
    @Test func waitsAreUnevenAndNoneAfterLast() {
        let w = IPhoneBatch.waits(count: 5, pacing: "Normal")
        #expect(w.count == 5 && w.last == 0)
        #expect(w.dropLast().allSatisfy { (30...60).contains($0) })
        #expect(IPhoneBatch.waits(count: 3, pacing: "Gentle", random: { 1 }).first == 100)
    }

    @Test func listRoundTripsAndClears() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("huddle-batch-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try IPhoneBatch.write(name: "Thanksgiving", texts: [.init(phone: "+15415550119", message: "Hey Sam!"),
                                                            .init(phone: "+15415550120", message: "Hey Pat!")], pacing: "Normal", to: url)
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let texts = obj["texts"] as! [[String: Any]]
        #expect(texts.count == 2 && texts[0]["phone"] as? String == "+15415550119" && texts[1]["wait"] as? Int == 0)
        #expect((obj["title"] as! String).contains("Thanksgiving"))
        try IPhoneBatch.clear(to: url)
        let cleared = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect((cleared["texts"] as! [Any]).isEmpty)
    }

    @Test func shortcutSendsWithoutComposeSheet() throws {
        let plist = try PropertyListSerialization.propertyList(from: IPhoneBatch.shortcutPlist(), format: nil) as! [String: Any]
        let actions = plist["WFWorkflowActions"] as! [[String: Any]]
        let send = actions.first { ($0["WFWorkflowActionIdentifier"] as? String) == "is.workflow.actions.sendmessage" }!
        let params = send["WFWorkflowActionParameters"] as! [String: Any]
        #expect(params["ShowWhenRun"] as? Bool == false)
        #expect(actions.contains { ($0["WFWorkflowActionIdentifier"] as? String) == "is.workflow.actions.alert" })
    }
}

@Suite struct BackupTests {
    @Test func dailyBackupOncePerDayAndPrunes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("huddle-bk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try Store(folder: dir)
        let day: TimeInterval = 86400
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try store.dailyBackup(keep: 3, now: start) != nil)
        #expect(try store.dailyBackup(keep: 3, now: start) == nil)   // same day: skipped
        for i in 1...4 { _ = try store.dailyBackup(keep: 3, now: start.addingTimeInterval(Double(i) * day)) }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Backups").path)
        #expect(files.count == 3)
    }
}

@Suite struct HourlyLimitETATests {
    @Test func rollingWindowLikeNov25() {
        // 113 blue at Normal (60/hour): the 61st can't go until the 1st is an hour old.
        let secs = PacingProfile.normal.estimateSeconds(blue: 113, green: 0, learned: LearnedPace(blue: 39, green: nil, samples: 50))
        #expect(secs > 3600 + 50 * 30 && secs < 3600 + 52 * 45)
        // Under the limit, just the gaps.
        #expect(PacingProfile.normal.estimateSeconds(blue: 30, green: 0, learned: LearnedPace(blue: 39, green: nil, samples: 50)) == 29 * 39)
    }
}
