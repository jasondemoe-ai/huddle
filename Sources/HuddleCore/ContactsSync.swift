import Contacts
import Foundation

public struct ContactPerson: Hashable {
    public let identifier: String
    public let firstName: String
    public let lastName: String
    public let phones: [String]
}

/// Adds the people you text to your Contacts (which syncs to your iPhone through iCloud)
/// and puts them in a group, without making duplicates.
public final class ContactsSync {
    let store = CNContactStore()
    static let keys: [CNKeyDescriptor] = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey,
                                          CNContactPhoneNumbersKey].map { $0 as CNKeyDescriptor }

    public init() {}

    public static var isAuthorized: Bool {
        let s = CNContactStore.authorizationStatus(for: .contacts)
        return s == .authorized
    }

    public static var wasDenied: Bool {
        let s = CNContactStore.authorizationStatus(for: .contacts)
        return s == .denied || s == .restricted
    }

    public func requestAccess() async -> Bool {
        (try? await store.requestAccess(for: .contacts)) ?? false
    }

    /// Every phone number in your Contacts (by its last 10 digits) → the card it's on.
    public func cardsByPhoneKey() throws -> [String: String] {
        var map: [String: String] = [:]
        let req = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey, CNContactPhoneNumbersKey].map { $0 as CNKeyDescriptor })
        req.unifyResults = true
        try store.enumerateContacts(with: req) { c, _ in
            for n in c.phoneNumbers {
                let k = Phone.key(n.value.stringValue)
                if k.count == 10, map[k] == nil { map[k] = c.identifier }
            }
        }
        return map
    }

    /// Phone key → (first, last) from your Contacts, for naming people you've texted.
    public func namesByPhoneKey() throws -> [String: (first: String, last: String)] {
        var map: [String: (first: String, last: String)] = [:]
        let keys = [CNContactPhoneNumbersKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey]
        let req = CNContactFetchRequest(keysToFetch: keys.map { $0 as CNKeyDescriptor })
        req.unifyResults = true
        try store.enumerateContacts(with: req) { c, _ in
            var first = c.givenName, last = c.familyName
            if first.isEmpty && last.isEmpty { first = c.organizationName }
            guard !first.isEmpty || !last.isEmpty else { return }
            for n in c.phoneNumbers {
                let k = Phone.key(n.value.stringValue)
                if k.count == 10, map[k] == nil { map[k] = (first, last) }
            }
        }
        return map
    }

    public func groups() throws -> [CNGroup] {
        try store.groups(matching: nil).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func members(ofGroup id: String) throws -> [ContactPerson] {
        let predicate = CNContact.predicateForContactsInGroup(withIdentifier: id)
        return try store.unifiedContacts(matching: predicate, keysToFetch: Self.keys).map(Self.person)
    }

    static func person(_ c: CNContact) -> ContactPerson {
        ContactPerson(identifier: c.identifier, firstName: c.givenName, lastName: c.familyName,
                      phones: c.phoneNumbers.map { $0.value.stringValue })
    }

    public func ensureGroup(named name: String) throws -> CNGroup {
        if let g = try store.groups(matching: nil).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return g }
        let group = CNMutableGroup()
        group.name = name
        let req = CNSaveRequest()
        req.add(group, toContainerWithIdentifier: nil)
        try store.execute(req)
        guard let created = try store.groups(matching: nil).first(where: { $0.name == name }) else {
            throw NSError(domain: "Huddle", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't create the Contacts group \(name)."])
        }
        return created
    }

    public enum Outcome: Equatable { case created, addedToGroup, alreadyThere }

    /// Finds the person by phone number; creates them if missing; makes sure they're in the group.
    public func upsert(first: String, last: String, phone: String, group: CNGroup) throws -> (identifier: String, outcome: Outcome) {
        let key = Phone.key(phone)
        let matches = try store.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone)),
                                                keysToFetch: Self.keys)
            .filter { c in c.phoneNumbers.contains { Phone.key($0.value.stringValue) == key } }
        let memberIDs = Set(try store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: group.identifier),
                                                      keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]).map(\.identifier))
        if let existing = matches.first {
            if memberIDs.contains(existing.identifier) || matches.contains(where: { memberIDs.contains($0.identifier) }) {
                return (existing.identifier, .alreadyThere)
            }
            let req = CNSaveRequest()
            req.addMember(existing, to: group)
            try store.execute(req)
            return (existing.identifier, .addedToGroup)
        }
        let contact = CNMutableContact()
        contact.givenName = first
        contact.familyName = last
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: Phone.pretty(phone)))]
        let req = CNSaveRequest()
        req.add(contact, toContainerWithIdentifier: nil)
        req.addMember(contact, to: group)
        try store.execute(req)
        return (contact.identifier, .created)
    }

    public enum NameFix: Equatable {
        case created, namesFilled(from: String), addedToGroup, alreadyGood, differentName(String)
    }

    /// Makes sure this number has a Contacts card named "First Last" in the group.
    /// Fills in a missing first or last name, but never renames a card you named differently: those are reported.
    public func ensureNamed(first: String, last: String, phone: String, group: CNGroup, apply: Bool) throws -> NameFix {
        let key = Phone.key(phone)
        let fetchKeys = Self.keys + [CNContactOrganizationNameKey as CNKeyDescriptor, CNContactNicknameKey as CNKeyDescriptor]
        let matches = try store.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone)),
                                                keysToFetch: fetchKeys)
            .filter { c in c.phoneNumbers.contains { Phone.key($0.value.stringValue) == key } }
        guard let existing = matches.first(where: { !$0.givenName.isEmpty || !$0.familyName.isEmpty }) ?? matches.first else {
            if apply { _ = try upsert(first: first, last: last, phone: phone, group: group) }
            return .created
        }
        let memberIDs = Set(try store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: group.identifier),
                                                      keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]).map(\.identifier))
        let inGroup = matches.contains { memberIDs.contains($0.identifier) }
        let g = existing.givenName.trimmingCharacters(in: .whitespaces), f = existing.familyName.trimmingCharacters(in: .whitespaces)
        let same: (String, String) -> Bool = { $0.compare($1, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        // A first name that matches, or is the start of the other (e.g. "Dan" / "Daniel").
        let firstOK = g.isEmpty || same(g, first) || first.lowercased().hasPrefix(g.lowercased()) || g.lowercased().hasPrefix(first.lowercased())
        let lastOK = f.isEmpty || same(f, last)
        guard firstOK && lastOK else {
            if apply && !inGroup { let r = CNSaveRequest(); r.addMember(existing, to: group); try store.execute(r) }
            return .differentName([g, f].filter { !$0.isEmpty }.joined(separator: " "))
        }
        let needsNames = g.isEmpty || (f.isEmpty && !last.isEmpty)
        if needsNames {
            if apply {
                let m = existing.mutableCopy() as! CNMutableContact
                if g.isEmpty { m.givenName = first }
                if f.isEmpty { m.familyName = last }
                let r = CNSaveRequest()
                r.update(m)
                if !inGroup { r.addMember(existing, to: group) }
                try store.execute(r)
            }
            return .namesFilled(from: [g, f].filter { !$0.isEmpty }.joined(separator: " "))
        }
        if !inGroup {
            if apply { let r = CNSaveRequest(); r.addMember(existing, to: group); try store.execute(r) }
            return .addedToGroup
        }
        return .alreadyGood
    }
}
