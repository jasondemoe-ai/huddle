import HuddleCore
import SwiftUI
import UniformTypeIdentifiers

struct ComposeView: View {
    @Environment(AppModel.self) var model
    let steps = ["Who", "Message", "Review & Send"]

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            StepHeader(steps: steps, current: model.draft.step) { model.draft.step = $0 }
                .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
            Divider()
            Group {
                switch model.draft.step {
                case 0: WhoStep()
                case 1: MessageStep()
                default: ReviewStep()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if model.draft.step > 0 {
                    Button("Back") { model.draft.step -= 1 }.keyboardShortcut(.cancelAction)
                }
                Spacer()
                footerSummary
                if model.draft.step < 2 {
                    Button("Next") { model.draft.step += 1 }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canAdvance)
                } else {
                    Button { model.startDraft() } label: {
                        Label(startLabel, systemImage: model.draft.practice ? "play.circle" : "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.draftRecipients.isEmpty || model.cleanVersions.isEmpty || otherSendActive)
                    .help(otherSendActive ? "Another send is still going. Finish or stop it first." : "")
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .navigationTitle("New Reminder")
    }

    var canAdvance: Bool {
        switch model.draft.step {
        case 0: return !model.draftRecipients.isEmpty && !model.draft.eventName.trimmingCharacters(in: .whitespaces).isEmpty
        case 1: return !model.cleanVersions.isEmpty
        default: return false
        }
    }

    @ViewBuilder var footerSummary: some View {
        let n = model.draftRecipients.count
        if model.draft.step == 2, otherSendActive {
            Text("Another send is still going. Finish or stop it first.").font(.callout).foregroundStyle(.orange)
        } else if model.draft.step == 0, model.draft.eventName.trimmingCharacters(in: .whitespaces).isEmpty {
            Text("Name this reminder to continue (e.g. Thanksgiving 2026)").foregroundStyle(.orange).font(.callout)
        } else if model.draft.step == 1, model.cleanVersions.isEmpty {
            Text("Write your message to continue").foregroundStyle(.secondary).font(.callout)
        } else if model.draft.step == 2, model.cleanVersions.isEmpty {
            Text("Go back to Message and write your text to send").foregroundStyle(.secondary).font(.callout)
        } else if model.draft.step == 2, n == 0 {
            Text("Go back to Who and pick at least one person").foregroundStyle(.secondary).font(.callout)
        } else if model.draft.step < 2 {
            Text(n == 1 ? "1 person" : "\(n) people").foregroundStyle(.secondary).font(.callout)
        }
    }

    var otherSendActive: Bool {
        guard model.engine.hasActive, let s = model.engine.campaign?.status else { return false }
        return !(s == .done || s == .stopped)
    }

    var startLabel: String {
        let n = model.draftRecipients.count
        if model.draft.practice { return "Start practice run" }
        if model.draft.scheduleLater { return "Schedule \(n) texts" }
        return n == 1 ? "Send to 1 person" : "Send to \(n) people"
    }
}

struct StepHeader: View {
    let steps: [String]
    let current: Int
    let onTap: (Int) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, title in
                Button { if i <= current { onTap(i) } } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle().fill(i <= current ? Color.accentColor : Color.secondary.opacity(0.2)).frame(width: 24, height: 24)
                            if i < current { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) }
                            else { Text("\(i + 1)").font(.caption.bold()).foregroundStyle(i == current ? .white : .secondary) }
                        }
                        Text(title).font(.callout.weight(i == current ? .semibold : .regular))
                            .foregroundStyle(i == current ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(i + 1) of \(steps.count): \(title)" + (i < current ? ", done" : i == current ? ", current step" : ""))
                .accessibilityAddTraits(i == current ? .isSelected : [])
                if i < steps.count - 1 { Rectangle().fill(.separator).frame(height: 1).frame(maxWidth: 60) }
            }
            Spacer()
        }
    }
}

// MARK: - Step 1: who

struct WhoStep: View {
    @Environment(AppModel.self) var model
    @State private var search = ""
    @State private var importing = false
    @AppStorage("whoYearSort") private var yearSort = 0   // 0 A–Z, 1 year served oldest first, 2 newest first

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("What's it for?").font(.callout.weight(.semibold))
                TextField("e.g. End of year - Batch #1", text: Binding(
                    get: { model.draft.eventName },
                    set: { model.draft.eventName = $0; model.dropSkippedFromSelection() }))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 340)
                if !model.draft.eventName.isEmpty, alreadyCount > 0 {
                    Toggle("Include the \(alreadyCount) who already got it", isOn: Binding(
                        get: { model.draft.includeAlreadySent },
                        set: { model.draft.includeAlreadySent = $0; model.dropSkippedFromSelection() }))
                        .font(.caption).fixedSize()
                } else if recentCount > 0 {
                    Toggle("Include the \(recentCount) already texted yesterday or today", isOn: Binding(
                        get: { model.draft.includeTextedRecently },
                        set: { model.draft.includeTextedRecently = $0; model.dropSkippedFromSelection() }))
                        .font(.callout).fixedSize()
                } else {
                    Text("Anyone who got a reminder with this name in the last 2 weeks is skipped.")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            HStack(spacing: 12) {
                Picker("Send to", selection: Binding(get: { model.draft.source }, set: { model.setSource($0) })) {
                    Text("Everyone (\(model.people.count - model.personalOnly.count))").tag(Draft.Source.everyone)
                    if !model.lists.isEmpty {
                        Divider()
                        ForEach(model.lists) { l in Text("\(l.name) (\(l.memberIDs.count))\(l.personal ? " · personal" : "")").tag(Draft.Source.list(l.id)) }
                    }
                    if !model.contactGroups.isEmpty {
                        Divider()
                        ForEach(model.contactGroups, id: \.identifier) { g in
                            Text("Contacts: \(g.name)").tag(Draft.Source.contactsGroup(g.identifier))
                        }
                    }
                }
                .frame(minWidth: 280, maxWidth: 440)
                TextField("Search names or numbers", text: $search).textFieldStyle(.roundedBorder).frame(minWidth: 160, maxWidth: 240)
                Spacer()
                Button { importing = true } label: { Label("Import spreadsheet…", systemImage: "square.and.arrow.down") }
            }
            if model.people.isEmpty {
                EmptyHint(systemImage: "person.3", title: "No one here yet",
                          message: "Bring over your list from the old app in Settings & Setup, import a spreadsheet (CSV), or pick a Contacts group above.")
            } else {
                selectionBar
                Table(rows) {
                    TableColumn("") { p in
                        Toggle("", isOn: Binding(
                            get: { model.draft.selected.contains(p.id) && model.skipReason(for: p) == nil },
                            set: { on in if on { model.draft.selected.insert(p.id) } else { model.draft.selected.remove(p.id) } }))
                        .labelsHidden()
                        .accessibilityLabel("Send to \(p.displayName)")
                        .disabled(model.skipReason(for: p) != nil)
                    }
                    .width(28)
                    TableColumn("Name") { p in
                        HStack(spacing: 8) {
                            Text(p.displayName).lineLimit(1).foregroundStyle(model.skipReason(for: p) == nil ? .primary : .secondary)
                            if let year = p.yearServedLabel {
                                Text(year).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .fixedSize()
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12), in: Capsule())
                                    .help("Year served")
                                    .accessibilityLabel("Served \(year)")
                            }
                        }
                    }
                        .width(min: 180, ideal: 240)
                    TableColumn("Phone") { p in Text(Phone.pretty(p.phone)).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                        .width(min: 120, ideal: 130)
                    TableColumn("Bubble") { p in BubbleBadge(service: p.service) }.width(min: 70, ideal: 80)
                    TableColumn("Texts from them (all time)") { p in
                        if let r = model.reply(for: p) {
                            Text("\(r.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                .help("Has texted you \(r.count) time\(r.count == 1 ? "" : "s") one-on-one, most recently \(r.last.formatted(date: .abbreviated, time: .omitted))")
                        } else { Text("—").foregroundStyle(.tertiary) }
                    }
                    .width(min: 175, ideal: 180)
                    TableColumn("") { p in
                        if let reason = model.skipReason(for: p) { Text(reason).font(.caption).foregroundStyle(.orange).lineLimit(1).help(reason) }
                    }
                    .width(min: 160, ideal: 220)
                }
            }
        }
        .padding(24)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result {
                let access = url.startAccessingSecurityScopedResource()
                model.importCSV(url: url, listName: url.deletingPathExtension().lastPathComponent)
                if access { url.stopAccessingSecurityScopedResource() }
            }
        }
        .onAppear {
            if model.draft.selected.isEmpty { model.setSource(model.draft.source) }
        }
    }

    var recentCount: Int { model.draftPeople.filter { model.textedRecently().contains(Phone.key($0.phone)) }.count }

    var alreadyCount: Int { model.draftPeople.filter { model.alreadyGot().contains(Phone.key($0.phone)) }.count }

    /// True when this list has people with a year in their notes (e.g. Past State Officers).
    var hasYears: Bool { model.draftPeople.contains { $0.yearServed != nil } }

    var rows: [Person] {
        var all = model.draftPeople
        if hasYears, yearSort != 0 {
            // Stable: same-year people keep A–Z order; no year goes last.
            all = all.enumerated().sorted { a, b in
                let ya = a.element.yearServed, yb = b.element.yearServed
                if ya == yb { return a.offset < b.offset }
                guard let ya else { return false }
                guard let yb else { return true }
                return yearSort == 1 ? ya < yb : ya > yb
            }.map(\.element)
        }
        guard !search.isEmpty else { return all }
        let q = search.lowercased()
        return all.filter { $0.displayName.lowercased().contains(q) || Phone.key($0.phone).contains(q.filter(\.isNumber)) && !q.filter(\.isNumber).isEmpty }
    }

    func pick(_ n: Int, random: Bool) {
        let available = rows.filter { model.skipReason(for: $0) == nil }
        let chosen = random ? Array(available.shuffled().prefix(n)) : Array(available.prefix(n))
        model.draft.selected = Set(chosen.map(\.id))
    }

    var selectionBar: some View {
        let recipients = model.draftRecipients
        let blue = recipients.filter { $0.service == .iMessage }.count
        let green = recipients.filter { $0.service?.isRelayed == true }.count
        let unknown = recipients.count - blue - green
        let skipped = model.draftPeople.filter { model.skipReason(for: $0) != nil }.count
        return HStack(spacing: 14) {
            Text("\(recipients.count) selected").font(.callout.weight(.semibold))
            HStack(spacing: 4) { BubbleBadge(service: .iMessage, compact: true); Text("\(blue) blue") }.font(.caption)
            HStack(spacing: 4) { BubbleBadge(service: .sms, compact: true); Text("\(green) green") }.font(.caption)
            if unknown > 0 { HStack(spacing: 4) { BubbleBadge(service: nil, compact: true); Text("\(unknown) not sure") }.font(.caption) }
            if skipped > 0 { Text("· \(skipped) skipped").font(.caption).foregroundStyle(.orange) }
            Spacer()
            if hasYears {
                Picker("Sort", selection: $yearSort) {
                    Text("A–Z").tag(0)
                    Text("Year served, oldest first").tag(1)
                    Text("Year served, newest first").tag(2)
                }
                .controlSize(.small).fixedSize()
            }
            Menu("Pick") {
                ForEach([5, 10, 20, 40], id: \.self) { n in
                    Button("\(n) at random") { pick(n, random: true) }
                }
                Divider()
                ForEach([10, 20], id: \.self) { n in
                    Button("First \(n) (A–Z)") { pick(n, random: false) }
                }
                Divider()
                Button("Everyone who's written back to me") {
                    model.draft.selected = Set(rows.filter { model.skipReason(for: $0) == nil && model.reply(for: $0) != nil }.map(\.id))
                }
                Button("Only those who never have") {
                    model.draft.selected = Set(rows.filter { model.skipReason(for: $0) == nil && model.reply(for: $0) == nil }.map(\.id))
                }
            }
            .controlSize(.small).fixedSize()
            .help("Choose only some of the people who haven't got it yet")
            Button("Select all") { model.draft.selected = Set(rows.filter { model.skipReason(for: $0) == nil }.map(\.id)) }.controlSize(.small)
            Button("Select none") { model.draft.selected.subtract(rows.map(\.id)) }.controlSize(.small)
        }
    }
}

// MARK: - Step 2: message

struct MessageStep: View {
    @Environment(AppModel.self) var model
    @State private var previewID: Int64?
    @State private var savingTemplate = false
    @State private var templateName = ""
    @State private var templates = MessageTemplates.load()

    var body: some View {
        @Bindable var model = model
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Menu {
                            if templates.isEmpty { Text("No saved messages yet") }
                            ForEach(templates.keys.sorted(), id: \.self) { name in
                                Button(name) { model.draft.versions = templates[name] ?? [""] }
                            }
                            if !templates.isEmpty {
                                Divider()
                                Menu("Delete a saved message") {
                                    ForEach(templates.keys.sorted(), id: \.self) { name in
                                        Button(name, role: .destructive) { templates[name] = nil; MessageTemplates.save(templates) }
                                    }
                                }
                            }
                        } label: { Label("Saved messages", systemImage: "text.badge.star") }
                        .fixedSize()
                        Button { templateName = model.draft.eventName; savingTemplate = true } label: {
                            Label("Save this message", systemImage: "square.and.arrow.down")
                        }
                        .disabled(model.cleanVersions.isEmpty)
                        Spacer()
                    }
                    .controlSize(.small)
                    .alert("Save this message", isPresented: $savingTemplate) {
                        TextField("Name, e.g. Thanksgiving", text: $templateName)
                        Button("Save") {
                            let n = templateName.trimmingCharacters(in: .whitespaces)
                            if !n.isEmpty { templates[n] = model.cleanVersions; MessageTemplates.save(templates) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text("Pick it from Saved messages next time. {first} stays as each person's first name.") }
                    ForEach(model.draft.versions.indices, id: \.self) { i in
                        VersionEditor(index: i, count: model.draft.versions.count, text: $model.draft.versions[i]) {
                            model.draft.versions.remove(at: i)
                        }
                    }
                    if model.draft.versions.count < 4 {
                        Button { model.draft.versions.append("") } label: { Label("Add another wording (optional)", systemImage: "plus") }
                            .buttonStyle(.link)
                        Text("Huddle rotates wordings so people next to each other in the list don't get word-for-word the same text.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Warnings()
                }
                .padding(24)
            }
            .frame(minWidth: 440)

            PreviewPane(previewID: $previewID)
                .frame(minWidth: 300, idealWidth: 340)
        }
    }
}

struct VersionEditor: View {
    let index: Int
    let count: Int
    @Binding var text: String
    var onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(count > 1 ? "Wording \(index + 1)" : "Message").font(.headline)
                Spacer()
                Button { text = insert(text) } label: { Label("Insert first name", systemImage: "person.text.rectangle") }
                    .controlSize(.small)
                if count > 1 { Button(role: .destructive, action: onRemove) { Image(systemName: "trash") }.controlSize(.small).buttonStyle(.borderless)
                    .help("Remove this wording").accessibilityLabel("Remove this wording") }
            }
            TextEditor(text: $text)
                .font(.system(size: 14))
                .frame(minHeight: 96)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .autocorrectionDisabled(false)
            SegmentMeter(text: Template.render(text, first: "Christopher")) { text = SMSText.straighten(text) }
        }
    }

    func insert(_ s: String) -> String {
        s.isEmpty ? "\(Template.firstNameToken), " : s + " \(Template.firstNameToken)"
    }
}

struct Warnings: View {
    @Environment(AppModel.self) var model

    var body: some View {
        let versions = model.cleanVersions
        let all = versions.joined(separator: "\n")
        let warnings = build(versions: versions, all: all)
        if !warnings.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(warnings, id: \.self) { w in
                    Label(w, systemImage: "lightbulb").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(Color.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    func build(versions: [String], all: String) -> [String] {
        var out: [String] = []
        if !versions.isEmpty, versions.contains(where: { !Template.usesFirstName($0) }) {
            out.append("Start with their name (Insert first name). Personal texts read warmer and are far less likely to be filtered.")
        }
        let unknown = Set(versions.flatMap(Template.unknownTokens))
        if !unknown.isEmpty { out.append("Huddle doesn't recognise \(unknown.sorted().joined(separator: ", ")). Use {first} for the first name.") }
        if SMSText.hasShortenedLink(all) { out.append("Short links (bit.ly etc.) are the #1 thing carriers block. Paste the full link, or leave it out.") }
        else if !SMSText.links(in: all).isEmpty { out.append("Links make green texts more likely to be filtered. If it's not needed, leave it out.") }
        if versions.contains(where: { SMSText.analyze(SMSText.straighten(Template.render($0, first: "Christopher"))).segments > 1 }) {
            out.append("Over one text long. Android phones get it in pieces, and long texts fail more often through your iPhone. Trim it if you can.")
        }
        return out
    }
}

struct PreviewPane: View {
    @Environment(AppModel.self) var model
    @Binding var previewID: Int64?

    var body: some View {
        let recipients = model.draftRecipients
        let person = recipients.first { $0.id == previewID } ?? recipients.first
        VStack(alignment: .leading, spacing: 14) {
            Text("Preview").font(.headline)
            if !recipients.isEmpty {
                Picker("As", selection: Binding(get: { person?.id ?? 0 }, set: { previewID = $0 })) {
                    ForEach(recipients) { p in Text(p.displayName).tag(p.id) }
                }
                .labelsHidden()
            }
            ScrollView {
                VStack(alignment: .trailing, spacing: 10) {
                    ForEach(Array(model.cleanVersions.enumerated()), id: \.offset) { i, v in
                        VStack(alignment: .trailing, spacing: 3) {
                            Bubble(text: Template.render(v, first: person?.firstName ?? "Ben", last: person?.lastName ?? ""),
                                   blue: (person.map(model.plannedService) ?? .iMessage) == .iMessage)
                            if model.cleanVersions.count > 1 { Text("Wording \(i + 1)").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    if model.cleanVersions.isEmpty {
                        Text("Your message will show here.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .center).padding(.top, 40)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let person {
                HStack { BubbleBadge(service: model.plannedService(for: person)); Spacer() }
            }
        }
        .padding(20)
        .background(.background.secondary)
    }
}

// MARK: - Step 3: review

struct ReviewStep: View {
    @Environment(AppModel.self) var model
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var model = model
        let recipients = model.draftRecipients
        let blue = recipients.filter { model.plannedService(for: $0) == .iMessage }.count
        let green = recipients.count - blue
        let viaIPhone = model.draft.greenFromIPhone && !model.draft.practice && !model.draft.scheduleLater && green > 0
        let macGreen = viaIPhone ? 0 : green

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    Card(title: "Who", systemImage: "person.2") {
                        Text("\(recipients.count) people").font(.title2.weight(.semibold))
                        HStack(spacing: 14) {
                            HStack(spacing: 4) { BubbleBadge(service: .iMessage, compact: true); Text("\(blue) blue") }
                            HStack(spacing: 4) { BubbleBadge(service: .sms, compact: true); Text(viaIPhone ? "\(green) green (sent by your iPhone)" : "\(green) green (relayed through your iPhone)") }
                        }.font(.callout)
                        let unsure = recipients.filter { $0.service == nil }.count
                        if unsure > 0 {
                            Text("Includes the \(unsure) marked “not sure”: Huddle picks blue or green for each from your Messages history, and tries blue if it can’t tell.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Card(title: "Message", systemImage: "text.bubble") {
                        HStack(alignment: .firstTextBaseline) {
                            Text(model.draft.eventName.isEmpty ? "Untitled reminder" : model.draft.eventName).font(.title3.weight(.semibold))
                            if model.cleanVersions.count > 1 {
                                Text("\(model.cleanVersions.count) wordings, rotated").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        if let first = model.cleanVersions.first, let p = recipients.first {
                            HStack { Spacer(minLength: 0); Bubble(text: Template.render(first, first: p.firstName, last: p.lastName), blue: model.plannedService(for: p) == .iMessage) }
                            Text("As \(p.firstName.isEmpty ? p.displayName : p.firstName) will see it").font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            Text("No message yet — go back to Message.").font(.callout).foregroundStyle(.orange)
                        }
                    }
                }

                Card(title: "When & how fast", systemImage: "clock") {
                    Picker("", selection: $model.draft.scheduleLater) {
                        Text("Start now").tag(false)
                        Text("Schedule").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
                    if model.draft.scheduleLater {
                        DatePicker("Start at", selection: $model.draft.scheduledAt, in: Date()...)
                            .frame(maxWidth: 320)
                        Text("Keep your Mac on and Huddle open (it can sit in the menu bar).").font(.caption).foregroundStyle(.secondary)
                    }
                    let start = model.draft.scheduleLater ? model.draft.scheduledAt : Date()
                    HStack(spacing: 12) {
                        ForEach(["Normal", "Gentle"], id: \.self) { pace in
                            PaceOption(name: pace, subtitle: pace == "Normal" ? "Up to 60 an hour" : "Slower, safest — up to 35 an hour",
                                       eta: model.eta(blue: blue, green: macGreen, pacing: pace, start: start),
                                       selected: model.draft.pacing == pace) { model.draft.pacing = pace }
                        }
                    }
                    let current = model.eta(blue: blue, green: macGreen, pacing: model.draft.pacing, start: start)
                    if viaIPhone {
                        let minutes = IPhoneBatch.estimatedMinutes(waits: IPhoneBatch.waits(count: green, pacing: model.draft.pacing, random: { 0.5 }))
                        Label("Times above are for the \(blue) blue texts from your Mac. Your iPhone sends the \(green) green ones at the same time — \(AppModel.duration(Double(minutes * 60))) once you tap Huddle Send.",
                              systemImage: "iphone").font(.callout)
                    }
                    Text((current.learned ? "Based on how long your past sends took. " : "A first guess; it gets more accurate after a few sends. ")
                         + "Gaps are uneven like a person's, with a few short breaks; green texts take longer because they go through your iPhone. Huddle keeps checking for about 12 minutes after the last text. Only sends between \(AppSettings.hourLabel(AppSettings.startHour)) and \(AppSettings.hourLabel(AppSettings.endHour)).")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                Card(title: "Delivery safety net", systemImage: "checkmark.shield") {
                    DisclosureGroup("Huddle watches every text and handles most problems by itself") {
                    VStack(alignment: .leading, spacing: 6) {
                        if model.canSendRCS {
                            bullet("Sends RCS to Android friends whose conversation is RCS, with plain SMS as the backup.")
                        } else {
                            bullet("Android friends get plain texts (your Mac can't send RCS); your iPhone delivers them.")
                        }
                        bullet("Watches every text for 12 minutes. If your Mac marks a green text Not Delivered, it's flagged “Check iPhone” instead of being resent, so nobody gets doubles.")
                        bullet("If an iMessage doesn't go through, it switches to a text by itself.")
                        bullet("If two green texts fail in a row, it gives your iPhone a few minutes while blue texts continue.")
                        bullet("Keep your iPhone unlocked or nearby, on Wi-Fi, and not in Low Power Mode while sending.")
                    }
                    .padding(.top, 6)
                    }
                    .font(.callout)
                    if !model.permissions.messagesHistory {
                        Label("Huddle can't see Messages' history yet, so it can't watch for Not Delivered. Turn on Full Disk Access in Settings & Setup.",
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                    }
                }

                Card(title: "Options", systemImage: "slider.horizontal.3") {
                    Toggle("Add everyone to my Contacts in the “\(AppSettings.contactsGroup)” group", isOn: $model.draft.addToContacts)
                        .disabled(model.draft.practice)
                    if model.draft.addToContacts, !model.permissions.contacts, !model.draft.practice {
                        Button("Allow Huddle to use Contacts") { Task { await model.requestContacts() } }.controlSize(.small)
                    }
                    Toggle("Send green texts from my iPhone (tap “\(IPhoneBatch.shortcutName)” in Shortcuts when it's time)", isOn: $model.draft.greenFromIPhone)
                        .disabled(model.draft.practice || model.draft.scheduleLater)
                        .help("Your iPhone sends them itself, as RCS where it can — no Mac-to-iPhone relay. Set it up in Settings & Setup.")
                    if model.draft.greenFromIPhone, model.draft.scheduleLater {
                        Text("Scheduled sends relay green texts through your Mac.").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Practice run — go through the motions without sending anything", isOn: $model.draft.practice)
                    HStack {
                        Button {
                            testing = true
                            Task { testResult = await model.sendTestToMe(); testing = false }
                        } label: { Label("Text me a test first", systemImage: "iphone") }
                            .disabled(testing)
                        if testing { ProgressView().controlSize(.small) }
                        if let testResult { Text(testResult).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .padding(24)
        }
    }

    func bullet(_ s: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.green).padding(.top, 2)
            Text(s).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func minutes(_ s: Double) -> String {
        let m = Int((s / 60).rounded())
        if m < 2 { return "a minute" }
        if m < 60 { return "\(m) minutes" }
        return "\(m / 60) hr \(m % 60) min"
    }
}

/// One pace choice with its finish time, e.g. "Normal · about 48 min · done around 7:22 PM".
struct PaceOption: View {
    let name: String
    let subtitle: String
    let eta: AppModel.ETA
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    Text(name).font(.headline)
                    Spacer()
                    Text(AppModel.duration(eta.seconds)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                if eta.crossesNight {
                    Text("Pauses at \(AppSettings.hourLabel(AppSettings.endHour)), last text \(AppModel.clock(eta.finish))")
                        .font(.callout.weight(.medium)).foregroundStyle(.orange)
                } else {
                    Text("Last text around \(AppModel.clock(eta.finish))").font(.callout.weight(.medium))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Messages you've saved to reuse (Thanksgiving, Men's breakfast, Sound check…), kept in UserDefaults.
enum MessageTemplates {
    static let key = "messageTemplates"
    static func load() -> [String: [String]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let t = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return t
    }
    static func save(_ t: [String: [String]]) {
        if let data = try? JSONEncoder().encode(t) { UserDefaults.standard.set(data, forKey: key) }
    }
}
