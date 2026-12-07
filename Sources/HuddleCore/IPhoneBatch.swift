import Foundation

/// Green texts handed to the iPhone. Huddle writes a small list into the Shortcuts folder of iCloud Drive;
/// the "Huddle Send" Shortcut on the iPhone reads it and sends each text itself (as RCS or SMS), so nothing
/// depends on the Mac → iPhone relay. Tested Nov 25 2026: two Android phones, RCS, delivered in seconds.
public enum IPhoneBatch {
    public static let fileName = "huddle-batch.json"
    public static let shortcutName = "Huddle Send"

    /// iCloud Drive › Shortcuts (the folder "Get File from Folder" reads from by default).
    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/iCloud~is~workflow~my~workflows/Documents", isDirectory: true)
    }
    public static var fileURL: URL { folder.appendingPathComponent(fileName) }
    /// Tapping this on the iPhone opens Shortcuts and runs Huddle Send.
    public static var runLink: String {
        "shortcuts://run-shortcut?name=" + (shortcutName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? shortcutName)
    }
    public static var isAvailable: Bool { FileManager.default.fileExists(atPath: folder.path) }

    public struct Text: Equatable {
        public let phone: String
        public let message: String
        public init(phone: String, message: String) { self.phone = phone; self.message = message }
    }

    /// Seconds to wait after each text: uneven, like a person. No wait after the last one.
    public static func waits(count: Int, pacing: String, random: () -> Double = { Double.random(in: 0...1) }) -> [Int] {
        let (lo, hi): (Double, Double) = pacing == "Gentle" ? (60, 100) : (30, 60)
        return (0..<count).map { i in i == count - 1 ? 0 : Int((lo + (hi - lo) * random()).rounded()) }
    }

    /// The JSON the Shortcut reads. `title` and `prompt` are shown in a confirm alert before anything is sent,
    /// so an old list can never go out by surprise.
    public static func json(title: String, prompt: String, texts: [Text], waits: [Int]) throws -> Data {
        let items: [[String: Any]] = texts.enumerated().map { i, t in
            ["phone": t.phone, "message": t.message, "wait": i < waits.count ? waits[i] : 0]
        }
        let root: [String: Any] = ["title": title, "prompt": prompt, "count": texts.count, "texts": items]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    public static func estimatedMinutes(waits: [Int]) -> Int { max(1, Int((Double(waits.reduce(0, +) + waits.count * 3) / 60).rounded())) }

    /// Writes the list for a send. Returns how long the iPhone will take, in minutes.
    @discardableResult
    public static func write(name: String, texts: [Text], pacing: String, at date: Date = Date(), to url: URL? = nil) throws -> Int {
        let w = waits(count: texts.count, pacing: pacing)
        let minutes = estimatedMinutes(waits: w)
        let when = date.formatted(date: .abbreviated, time: .shortened)
        let title = "Send “\(name)”?"
        let prompt = "\(texts.count) text\(texts.count == 1 ? "" : "s") from Huddle (made \(when)). Takes about \(minutes) min. Keep your iPhone unlocked with Shortcuts open."
        try save(json(title: title, prompt: prompt, texts: texts, waits: w), to: url)
        return minutes
    }

    /// Leaves a harmless empty list, so running the Shortcut again can't resend anything.
    public static func clear(to url: URL? = nil) throws {
        try save(json(title: "Nothing to send", prompt: "Huddle has no texts waiting for your iPhone. Start a send in Huddle on your Mac first.",
                      texts: [], waits: []), to: url)
    }

    private static func save(_ data: Data, to url: URL?) throws {
        let target = url ?? fileURL
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
    }

    // MARK: the Shortcut

    /// The "Huddle Send" Shortcut as an unsigned workflow plist: read the list → confirm → for each text:
    /// Send Message (no compose sheet) → wait → done notification. Sign it with `shortcuts sign` before importing.
    public static func shortcutPlist(fileName: String = fileName, confirm: Bool = true) throws -> Data {
        let u = { UUID().uuidString }
        let (file, dict, title, prompt, texts, phone, message, wait, send) = (u(), u(), u(), u(), u(), u(), u(), u(), u())
        let group = u()
        func out(_ name: String, _ id: String) -> [String: Any] {
            ["Value": ["OutputName": name, "OutputUUID": id, "Type": "ActionOutput"], "WFSerializationType": "WFTextTokenAttachment"]
        }
        func token(_ name: String, _ id: String) -> [String: Any] {
            ["Value": ["string": "\u{FFFC}", "attachmentsByRange": ["{0, 1}": ["OutputName": name, "OutputUUID": id, "Type": "ActionOutput"]]],
             "WFSerializationType": "WFTextTokenString"]
        }
        let item: [String: Any] = ["Value": ["Type": "Variable", "VariableName": "Repeat Item"], "WFSerializationType": "WFTextTokenAttachment"]
        func act(_ id: String, _ p: [String: Any]) -> [String: Any] {
            ["WFWorkflowActionIdentifier": "is.workflow.actions." + id, "WFWorkflowActionParameters": p]
        }
        func value(_ uuid: String, key: String, from input: [String: Any], named: String) -> [String: Any] {
            act("getvalueforkey", ["UUID": uuid, "WFDictionaryKey": key, "WFInput": input, "CustomOutputName": named])
        }
        var actions: [[String: Any]] = [
            act("documentpicker.open", ["UUID": file, "WFGetFilePath": fileName, "WFShowFilePicker": false]),
            act("detect.dictionary", ["UUID": dict, "WFInput": out("File", file)]),
        ]
        if confirm {
            actions += [
                value(title, key: "title", from: out("Dictionary", dict), named: "Title"),
                value(prompt, key: "prompt", from: out("Dictionary", dict), named: "Prompt"),
                act("alert", ["WFAlertActionTitle": token("Title", title), "WFAlertActionMessage": token("Prompt", prompt),
                              "WFAlertActionCancelButtonShown": true]),
            ]
        }
        actions += [
            value(texts, key: "texts", from: out("Dictionary", dict), named: "Texts"),
            act("repeat.each", ["GroupingIdentifier": group, "WFControlFlowMode": 0, "WFInput": out("Texts", texts)]),
            value(phone, key: "phone", from: item, named: "Phone"),
            value(message, key: "message", from: item, named: "Message"),
            value(wait, key: "wait", from: item, named: "Wait"),
            act("sendmessage", ["UUID": send, "ShowWhenRun": false, "WFSendMessageContent": token("Message", message),
                                "WFSendMessageActionRecipients": out("Phone", phone)]),
            act("delay", ["WFDelayTime": out("Wait", wait)]),
            act("repeat.each", ["GroupingIdentifier": group, "WFControlFlowMode": 2]),
            act("notification", ["WFNotificationActionTitle": "Huddle", "WFNotificationActionBody": "All done. Huddle on your Mac is checking delivery."]),
        ]
        let workflow: [String: Any] = [
            "WFWorkflowActions": actions, "WFWorkflowClientVersion": "3000",
            "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowIcon": ["WFWorkflowIconStartColor": 4282601983, "WFWorkflowIconGlyphNumber": 61440],
            "WFWorkflowImportQuestions": [], "WFWorkflowInputContentItemClasses": [], "WFWorkflowTypes": [],
            "WFWorkflowOutputContentItemClasses": [], "WFWorkflowHasShortcutInputVariables": false,
        ]
        return try PropertyListSerialization.data(fromPropertyList: workflow, format: .binary, options: 0)
    }
}
