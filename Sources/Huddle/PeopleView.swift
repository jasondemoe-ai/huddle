import HuddleCore
import SwiftUI

struct PeopleView: View {
    @Environment(AppModel.self) var model
    @State private var listFilter: Int64? = nil
    @State private var search = ""
    @State private var selection = Set<Int64>()
    @State private var editing: Person?
    @State private var adding = false
    @State private var importing = false
    @State private var newListName = ""
    @State private var showNewList = false
    @State private var syncNote: String?
    @State private var syncing = false
    @State private var replyFilter = 0   // 0 all, 1 written back, 2 never
    @State private var confirmDelete = false
    @AppStorage("peopleRecent") private var recentOnly = false   // count only the last 12 months
    @AppStorage("peopleSort") private var sortBy = 0   // 0 name, 1 most texts back, 2 last texted, 3 last wrote back, 4/5 year served old/new

    private var showPicker: some View {
        Picker("Show", selection: $replyFilter) {
                    Text("All").tag(0)
                    Text("Written back").tag(1)
                    Text("Never").tag(2)
                    Text("Needs a look (\(needsLookCount))").tag(3)
                }
                .pickerStyle(.segmented).fixedSize()
                .help("Has this person texted you back one-on-one (in the time range next to it)?")
    }
    private var countPicker: some View {
        Picker("Count", selection: $recentOnly) {
                    Text("All time").tag(false)
                    Text("Last 12 months").tag(true)
                }
                .pickerStyle(.segmented).fixedSize()
                .help("Which of their texts count in “Written back” and the sort")
    }
    private var sortPicker: some View {
        Picker("Sort", selection: $sortBy) {
                    Text("Name").tag(0)
                    Text("Most texts from them").tag(1)
                    Text("Year served, oldest first").tag(4)
                    Text("Year served, newest first").tag(5)
                    Text("Wrote back most recently").tag(3)
                    Text("Got a reminder most recently").tag(2)
                }
                .fixedSize()
    }
    private var peopleCount: some View {
        Text(rows.count == 1 ? "1 person" : "\(rows.count) people").font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Row 1: which people, search, add.
            HStack(spacing: 10) {
                Picker("List", selection: $listFilter) {
                    Text("Everyone (\(model.people.count - model.personalOnly.count))").tag(Int64?.none)
                    Divider()
                    ForEach(model.lists) { l in Text("\(l.name) (\(l.memberIDs.count))\(l.personal ? " · personal" : "")").tag(Int64?.some(l.id)) }
                }
                .labelsHidden()
                .frame(minWidth: 220, maxWidth: 320)
                TextField("Search names or numbers", text: $search)
                    .textFieldStyle(.roundedBorder).frame(minWidth: 150, maxWidth: 240)
                Spacer(minLength: 8)
                Button { adding = true } label: { Label("Add Person", systemImage: "person.badge.plus") }.fixedSize()
                Menu {
                    Button("Import spreadsheet (CSV)…") { importing = true }
                    if LegacyImport.isAvailable { Button("Bring over from old iMessage Sender") { model.importLegacy() } }
                    Button("Find people I've texted this year…") { model.importTextedThisYear() }
                    Divider()
                    Button("New list…") { showNewList = true }
                    Button("Save who's written back as a list") {
                        let name = (model.lists.first { $0.id == listFilter }?.name).map { "\($0) — written back" } ?? "Written back"
                        let fullName = recentOnly ? "\(name) (last 12 months)" : name
                        if let id = model.saveRepliedList(from: rows.map(\.id), name: fullName, recent: recentOnly) { listFilter = id; replyFilter = 0 }
                    }
                } label: { Label("More", systemImage: "ellipsis.circle") }
                .fixedSize()
            }

            // Row 2: filter, time range, sort. Wraps onto two lines when the window is narrow.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { showPicker; countPicker; sortPicker; Spacer(); peopleCount }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) { showPicker; countPicker }
                    HStack(spacing: 16) { sortPicker; Spacer(); peopleCount }
                }
            }
            .controlSize(.small)

            if !selection.isEmpty {
                HStack(spacing: 8) {
                    Text("\(selection.count) selected").font(.callout.weight(.semibold))
                    Divider().frame(height: 16)
                    Menu("Add to list") {
                        ForEach(model.lists) { l in
                            Button(l.name) { try? model.store.addToList(listID: l.id, personIDs: Array(selection)); model.reload() }
                        }
                    }.fixedSize()
                    if let listFilter {
                        Button("Remove from this list") {
                            try? model.store.removeFromList(listID: listFilter, personIDs: Array(selection)); model.reload()
                        }
                    }
                    Button {
                        syncing = true
                        Task { syncNote = await model.syncAllToContacts(Array(selection)); syncing = false }
                    } label: { Label("Add to Contacts", systemImage: "person.crop.circle.badge.plus") }
                    .disabled(syncing)
                    Spacer()
                    Button { optOut(Array(selection)) } label: { Label("Don't text", systemImage: "hand.raised") }
                        .help("Keep them in Huddle but never text them again (best for wrong numbers)")
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete…", systemImage: "trash") }
                        .help("Remove from Huddle completely")
                    Button { selection = [] } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Clear selection")
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Clear selection")
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .confirmationDialog(selection.count == 1 ? "Delete \(model.person(selection.first!)?.displayName ?? "this person") from Huddle?" : "Delete \(selection.count) people from Huddle?",
                                    isPresented: $confirmDelete) {
                    Button("Don't text instead") { optOut(Array(selection)) }
                    Button("Delete", role: .destructive) {
                        for id in selection { try? model.store.deletePerson(id: id) }
                        selection = []; model.reload()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Deleting removes them from Huddle and every list. If they come back in a later import they'll be texted again. \"Don't text\" keeps them blocked for good. Your Contacts card isn't touched.")
                }
            }
            if let syncNote { Text(syncNote).font(.caption).foregroundStyle(.secondary) }

            if rows.isEmpty {
                EmptyHint(systemImage: "person.2.slash", title: "No one matches",
                          message: search.isEmpty ? "Nobody on this list fits the filter above." : "No name or number matches “\(search)”.")
            } else {
                Table(rows, selection: $selection) {
                    TableColumn("Name") { p in
                        HStack(spacing: 6) {
                            let unnamed = p.firstName.isEmpty && p.lastName.isEmpty
                            Text(unnamed ? "No name" : p.displayName).italic(unnamed)
                                .foregroundStyle(p.blocked || unnamed ? .secondary : .primary)
                            if p.contactID != nil { Image(systemName: "person.crop.circle.fill").font(.caption).foregroundStyle(.tertiary).help("In your Contacts").accessibilityLabel("In your Contacts") }
                            if p.blocked {
                                Text("Don't text").font(.caption2.weight(.semibold)).foregroundStyle(.red)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color.red.opacity(0.12), in: Capsule())
                                    .help(p.blockedReason.isEmpty ? "Opted out" : p.blockedReason)
                            }
                        }
                    }
                    .width(min: 180, ideal: 230)
                    TableColumn("Phone") { p in Text(Phone.pretty(p.phone)).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                        .width(min: 115, ideal: 125)
                    TableColumn("Bubble") { p in BubbleBadge(service: p.service) }.width(min: 70, ideal: 80)
                    TableColumn(recentOnly ? "Texts from them (12 mo)" : "Texts from them") { p in
                        if let r = reply(p) {
                            HStack(spacing: 6) {
                                Text("\(r.count)").font(.callout.monospacedDigit().weight(.medium)).frame(minWidth: 28, alignment: .trailing)
                                Text("last \(r.last.formatted(.dateTime.month(.abbreviated).year()))").font(.caption).foregroundStyle(.secondary)
                            }
                            .help("Has texted you \(r.count) time\(r.count == 1 ? "" : "s") one-on-one, most recently \(r.last.formatted(date: .abbreviated, time: .omitted))")
                        } else { Text("—").foregroundStyle(.tertiary).frame(minWidth: 28, alignment: .trailing) }
                    }
                    .width(min: 130, ideal: 160)
                    TableColumn(replyFilter == 3 ? "Why" : "Last reminder") { p in
                        if replyFilter == 3 {
                            Text(model.needsLook(p) ?? "").font(.caption).foregroundStyle(.orange).lineLimit(1).help(model.needsLook(p) ?? "")
                        } else {
                        Text(p.lastTextedAt?.formatted(date: .abbreviated, time: .omitted) ?? "—").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 90, ideal: replyFilter == 3 ? 220 : 100)
                    TableColumn("Notes") { p in
                        Text(p.notes).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(p.notes)
                    }
                    .width(min: 80, ideal: 150)
                }
            .contextMenu(forSelectionType: Int64.self) { ids in
                if let id = ids.first, let p = model.person(id) {
                    Button("Edit…") { editing = p }
                    Button(p.blocked ? "Allow texts again" : "Don't text") {
                        try? model.store.setBlocked(personID: id, !p.blocked, reason: p.blocked ? "" : "Marked by you")
                        model.reload()
                    }
                    Divider()
                    Button("Delete", role: .destructive) { try? model.store.deletePerson(id: id); model.reload() }
                }
            } primaryAction: { ids in
                if let id = ids.first { editing = model.person(id) }
            }
            }
        }
        .padding(24)
        .navigationTitle("People")
        .onAppear { model.refreshReplies() }
        .sheet(item: $editing) { p in PersonEditor(person: p).environment(model) }
        .sheet(isPresented: $adding) { AddPersonSheet(listID: listFilter).environment(model) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result {
                let access = url.startAccessingSecurityScopedResource()
                model.importCSV(url: url, listName: url.deletingPathExtension().lastPathComponent)
                if access { url.stopAccessingSecurityScopedResource() }
            }
        }
        .alert("New list", isPresented: $showNewList) {
            TextField("Name", text: $newListName)
            Button("Create") {
                if !newListName.isEmpty, let id = try? model.store.createList(name: newListName) {
                    if !selection.isEmpty { try? model.store.addToList(listID: id, personIDs: Array(selection)) }
                    model.reload(); listFilter = id
                }
                newListName = ""
            }
            Button("Cancel", role: .cancel) { newListName = "" }
        } message: { Text(selection.isEmpty ? "" : "The \(selection.count) selected people will be added.") }
    }

    func reply(_ p: Person) -> ReplyStat? { model.reply(for: p, recent: recentOnly) }

    var needsLookCount: Int {
        let pool: [Person]
        if let listFilter, let l = model.lists.first(where: { $0.id == listFilter }) { pool = model.people.filter { l.memberIDs.contains($0.id) } }
        else { pool = model.people.filter { !model.personalOnly.contains($0.id) } }
        return pool.filter { model.needsLook($0) != nil }.count
    }

    func optOut(_ ids: [Int64]) {
        for id in ids { try? model.store.setBlocked(personID: id, true, reason: "Marked by you") }
        model.reload()
    }

    var rows: [Person] {
        var all = model.people
        if let listFilter, let l = model.lists.first(where: { $0.id == listFilter }) { all = all.filter { l.memberIDs.contains($0.id) } }
        else { all = all.filter { !model.personalOnly.contains($0.id) } }   // friends & family show only in their own lists
        // People with no name yet go last.
        all = all.filter { !$0.firstName.isEmpty || !$0.lastName.isEmpty } + all.filter { $0.firstName.isEmpty && $0.lastName.isEmpty }
        if replyFilter == 1 { all = all.filter { reply($0) != nil } }
        if replyFilter == 2 { all = all.filter { reply($0) == nil } }
        if replyFilter == 3 { all = all.filter { model.needsLook($0) != nil } }
        all = sorted(all)
        guard !search.isEmpty else { return all }
        let q = search.lowercased()
        let digits = q.filter(\.isNumber)
        return all.filter { $0.displayName.lowercased().contains(q) || (!digits.isEmpty && Phone.key($0.phone).contains(digits)) }
    }

    /// Ties (and people with nothing to sort on) keep the name order.
    func sorted(_ people: [Person]) -> [Person] {
        func stable(_ key: (Person) -> Double) -> [Person] {
            people.enumerated().sorted { a, b in
                let ka = key(a.element), kb = key(b.element)
                return ka != kb ? ka > kb : a.offset < b.offset
            }.map(\.element)
        }
        switch sortBy {
        case 1: return stable { Double(reply($0)?.count ?? 0) }
        case 2: return stable { $0.lastTextedAt?.timeIntervalSince1970 ?? 0 }
        case 3: return stable { reply($0)?.last.timeIntervalSince1970 ?? 0 }
        // Year comes from their notes (e.g. "Past state officer 1998-1999"); people without one go last.
        case 4: return stable { $0.yearServed.map { -Double($0) } ?? -.infinity }
        case 5: return stable { $0.yearServed.map(Double.init) ?? -.infinity }
        default: return people
        }
    }
}

struct PersonEditor: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @State var person: Person

    var body: some View {
        Form {
            TextField("First name", text: $person.firstName)
            TextField("Last name", text: $person.lastName)
            TextField("Phone", text: $person.phone)
            TextField("Notes", text: $person.notes, axis: .vertical).lineLimit(2...4)
            Toggle("Don't text this person (opted out)", isOn: $person.blocked)
            if person.blocked { TextField("Why", text: $person.blockedReason) }
            LabeledContent("Bubble") { BubbleBadge(service: person.service) }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { model.save(person); dismiss() }.disabled(Phone.normalize(person.phone) == nil)
            }
        }
    }
}

struct AddPersonSheet: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let listID: Int64?
    @State private var first = ""
    @State private var last = ""
    @State private var phone = ""
    @State private var error: String?

    var body: some View {
        Form {
            TextField("First name", text: $first)
            TextField("Last name", text: $last)
            TextField("Mobile number", text: $phone)
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    error = model.addPerson(first: first, last: last, phone: phone, listID: listID)
                    if error == nil { dismiss() }
                }.disabled(first.isEmpty || phone.isEmpty)
            }
        }
    }
}
