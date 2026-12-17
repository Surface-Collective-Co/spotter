import Foundation

/// One answer from a HyperDeck: a three-digit code, some words, and maybe named values.
public struct HyperDeckReply: Equatable, Sendable {
    public var code: Int
    public var text: String
    public var values: [String: String] = [:]
    public var worked: Bool { (200...299).contains(code) }
    /// News it sends by itself, not an answer.
    public var isNews: Bool { (500...599).contains(code) }

    /// How a HyperDeck writes it.
    public func lines(_ order: [String]) -> String {
        guard !order.isEmpty else { return "\(code) \(text)\r\n" }
        return "\(code) \(text):\r\n" + order.map { "\($0): \(values[$0] ?? "")\r\n" }.joined() + "\r\n"
    }
}

/// Puts answers together from whatever pieces the network delivers.
public struct HyperDeckReader: Sendable {
    private static let mostBytes = 262_144
    private var pending: [UInt8] = []
    private var open: HyperDeckReply?

    public init() {}

    public mutating func take(_ data: Data) -> [HyperDeckReply] {
        var out: [HyperDeckReply] = []
        pending += data
        while let end = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            pending.removeSubrange(...end)
            if var reply = open {
                if line.isEmpty {
                    out.append(reply)
                    open = nil
                } else if let colon = line.firstIndex(of: ":") {
                    reply.values[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    open = reply
                }
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 1)
            guard let code = parts.first.flatMap({ Int($0) }), (100...599).contains(code) else { continue }
            let text = parts.count > 1 ? String(parts[1]) : ""
            if text.hasSuffix(":") { open = HyperDeckReply(code: code, text: String(text.dropLast())) } else { out.append(HyperDeckReply(code: code, text: text)) }
        }
        // Not a HyperDeck, if a line never ends.
        if pending.count > Self.mostBytes { pending.removeAll() }
        return out
    }
}

/// What one answer about a slot says.
struct HyperDeckSlot: Equatable, Sendable {
    var number: String?
    var status: String
    var secondsLeft: Int?
    var blocked: Bool

    init?(_ r: HyperDeckReply) {
        guard r.code == 202, let status = r.values["status"] else { return nil }
        number = r.values["slot id"]
        self.status = status.lowercased()
        secondsLeft = r.values["recording time"].flatMap { Int($0) }
        blocked = r.values["blocked"]?.lowercased() == "true"
    }

    var canBeUsed: Bool { status == "mounted" && !blocked }
}

extension RecorderReport {
    /// Fills in the disks. A HyperDeck carries on to its next disk when one is full, so they add up,
    /// unless that's turned off or it records to a disk outside its numbered slots.
    mutating func set(_ numbered: [HyperDeckSlot], active: HyperDeckSlot? = nil, carriesOn: Bool = true) {
        var slots = numbered
        if let active, active.canBeUsed, !carriesOn || !numbered.contains(where: { $0.number == active.number && $0.canBeUsed }) { slots = [active] }
        let usable = slots.filter(\.canBeUsed)
        let times = usable.compactMap(\.secondsLeft)
        secondsLeft = !usable.isEmpty && times.count == usable.count ? times.reduce(0, +) : nil
        if usable.isEmpty {
            // Still starting up a disk: nothing to say yet.
            if isRecording || slots.contains(where: { $0.status == "mounting" }) { fault = nil }
            else { fault = slots.contains { $0.status == "error" } ? .diskError : .noDisk }
        } else {
            fault = secondsLeft == 0 ? .diskFull : nil
        }
    }
}
