import Foundation

/// Brings in people you've texted with (both ways) outside your main lists, for things like a Thanksgiving text.
/// They go on personal lists, so they're never part of "Everyone" or added to the men's Contacts group.
public enum FriendFinder {
    public static let namedListName = "Friends & family (texted this year)"
    public static let unnamedListName = "Texted this year — not in Contacts"

    public struct Result: Equatable {
        public var named = 0
        public var unnamed = 0
        public var alreadyInHuddle = 0
    }

    public static func importTexted(since: Date, store: Store, chat: MessagesDB,
                                    names: [String: (first: String, last: String)], skipping skipKeys: Set<String>) throws -> Result {
        let known = Set(try store.people().map { Phone.key($0.phone) })
        let named = try store.createList(name: namedListName, personal: true)
        let unnamed = try store.createList(name: unnamedListName, personal: true)
        var r = Result()
        var toNamed: [Int64] = [], toUnnamed: [Int64] = []
        for (key, c) in try chat.twoWayContacts(since: since) where !skipKeys.contains(key) {
            if known.contains(key) { r.alreadyInHuddle += 1; continue }
            let n = names[key]
            let pid = try store.upsertPerson(first: n?.first ?? "", last: n?.last ?? "", phone: c.handle)
            if n != nil { toNamed.append(pid); r.named += 1 } else { toUnnamed.append(pid); r.unnamed += 1 }
        }
        try store.addToList(listID: named, personIDs: toNamed)
        try store.addToList(listID: unnamed, personIDs: toUnnamed)
        return r
    }

    public static let groupNamedListName = "Group chats (this year)"
    public static let groupUnnamedListName = "Group chats — not in Contacts"

    /// People you've been in group chats with this year but who aren't in Huddle yet.
    public static func importGroupChats(since: Date, store: Store, chat: MessagesDB,
                                        names: [String: (first: String, last: String)], skipping skipKeys: Set<String>) throws -> Result {
        let known = Set(try store.people().map { Phone.key($0.phone) })
        let named = try store.createList(name: groupNamedListName, personal: true)
        let unnamed = try store.createList(name: groupUnnamedListName, personal: true)
        var r = Result()
        var toNamed: [Int64] = [], toUnnamed: [Int64] = []
        for (key, phone) in try chat.groupChatPeople(since: since) where !skipKeys.contains(key) {
            if known.contains(key) { r.alreadyInHuddle += 1; continue }
            let n = names[key]
            let pid = try store.upsertPerson(first: n?.first ?? "", last: n?.last ?? "", phone: phone)
            if n != nil { toNamed.append(pid); r.named += 1 } else { toUnnamed.append(pid); r.unnamed += 1 }
        }
        try store.addToList(listID: named, personIDs: toNamed)
        try store.addToList(listID: unnamed, personIDs: toUnnamed)
        return r
    }
}
