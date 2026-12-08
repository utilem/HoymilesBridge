import Foundation

/// HAP status codes reported per characteristic in a 207 Multi-Status response.
public enum HAPStatusCode: Int, Sendable, Encodable {
    case success = 0
    case insufficientPrivileges = -70401
    case serviceCommunicationFailure = -70402
    case resourceBusy = -70403
    case readOnly = -70404
    case writeOnly = -70405
    case notificationNotSupported = -70406
    case outOfResources = -70407
    case timedOut = -70408
    case resourceDoesNotExist = -70409
    case invalidValue = -70410
    case insufficientAuthorization = -70411
}

extension HAPCharacteristic {
    /// Checks a written value against format and range; returns it normalized (e.g. `1` → `true`) or `nil`.
    func validated(_ value: HAPValue) -> HAPValue? {
        func integer(_ i: Int, _ range: ClosedRange<Int>) -> HAPValue? {
            guard range.contains(i), inBounds(Double(i)) else { return nil }
            return .int(i)
        }
        switch (format, value) {
        case (.bool, .bool): return value
        case (.bool, .int(let i)) where i == 0 || i == 1: return .bool(i == 1)
        case (.uint8, .int(let i)): return integer(i, 0...Int(UInt8.max))
        case (.uint16, .int(let i)): return integer(i, 0...Int(UInt16.max))
        case (.uint32, .int(let i)): return integer(i, 0...Int(UInt32.max))
        case (.uint64, .int(let i)): return integer(i, 0...Int.max)
        case (.int, .int(let i)): return integer(i, Int(Int32.min)...Int(Int32.max))
        case (.float, .int(let i)): return inBounds(Double(i)) ? .float(Double(i)) : nil
        case (.float, .float(let d)): return inBounds(d) ? value : nil
        case (.string, .string), (.tlv8, .string), (.data, .string): return value
        default: return nil
        }
    }

    private func inBounds(_ number: Double) -> Bool {
        number >= (minValue ?? -.infinity) && number <= (maxValue ?? .infinity)
    }
}

/// `GET` and `PUT /characteristics` (HAP spec 6.7.4 and 6.8), pure like the rest of the HTTP layer.
/// Event subscriptions belong to a single connection, so the caller passes them in.
public enum HAPCharacteristicsEndpoint {
    /// One entry of a read or write response; `nil` fields are left out of the JSON.
    struct Entry: Encodable {
        var aid: Int
        var iid: Int
        var value: HAPValue?
        var type: String?
        var format: HAPFormat?
        var perms: [HAPPermission]?
        var unit: HAPUnit?
        var minValue: Double?
        var maxValue: Double?
        var ev: Bool?
        var status: HAPStatusCode?
    }

    struct Body<Item> {
        var characteristics: [Item]
    }

    struct WriteRequest: Decodable {
        var aid: Int
        var iid: Int
        var value: HAPValue?
        var ev: Bool?
    }

    /// Handles `GET /characteristics?id=1.11,1.2&meta=1&perms=1&type=1&ev=1`.
    public static func read(
        _ request: HTTPRequest, database: HAPAccessoryDatabase, subscriptions: Set<HAPCharacteristicID>
    ) -> HTTPResponse {
        guard let ids = parseIDs(request.query["id"]) else { return HTTPResponse(status: .badRequest) }
        let flag = { (name: String) in request.query[name] == "1" }

        var anyFailed = false
        var entries: [Entry] = []
        for id in ids {
            var entry = Entry(aid: id.aid, iid: id.iid)
            if let characteristic = database.characteristic(id) {
                if characteristic.perms.contains(.read) {
                    entry.value = characteristic.value
                } else {
                    entry.status = .writeOnly
                }
                if flag("type") { entry.type = characteristic.type }
                if flag("perms") { entry.perms = characteristic.perms }
                if flag("ev") { entry.ev = subscriptions.contains(id) }
                if flag("meta") {
                    entry.format = characteristic.format
                    entry.unit = characteristic.unit
                    entry.minValue = characteristic.minValue
                    entry.maxValue = characteristic.maxValue
                }
            } else {
                entry.status = .resourceDoesNotExist
            }
            anyFailed = anyFailed || entry.status != nil
            entries.append(entry)
        }
        // With any failure, every entry must carry a status (0 for the successful ones).
        if anyFailed {
            entries = entries.map { var entry = $0; entry.status = entry.status ?? .success; return entry }
        }
        return HTTPResponse(status: anyFailed ? .multiStatus : .ok, contentType: HTTPResponse.hapJSON, body: encode(entries))
    }

    /// Handles `PUT /characteristics` with `{"characteristics":[{"aid":1,"iid":2,"value":true}, …]}`.
    /// Answers 204 if everything succeeded, otherwise 207 with a status for each entry.
    public static func write(
        _ request: HTTPRequest, database: inout HAPAccessoryDatabase, subscriptions: inout Set<HAPCharacteristicID>
    ) -> HTTPResponse {
        guard let body = try? JSONDecoder().decode(Body<WriteRequest>.self, from: Data(request.body)) else {
            return HTTPResponse(status: .badRequest)
        }

        var anyFailed = false
        var entries: [Entry] = []
        for write in body.characteristics {
            let id = HAPCharacteristicID(aid: write.aid, iid: write.iid)
            let status = apply(write, to: id, database: &database, subscriptions: &subscriptions)
            anyFailed = anyFailed || status != .success
            entries.append(Entry(aid: id.aid, iid: id.iid, status: status))
        }
        guard anyFailed else { return HTTPResponse(status: .noContent) }
        return HTTPResponse(status: .multiStatus, contentType: HTTPResponse.hapJSON, body: encode(entries))
    }

    /// Builds an `EVENT/1.0` notification with `{"characteristics":[{"aid":1,"iid":11,"value":…}]}`,
    /// sorted by ID so the output is deterministic.
    public static func event(_ changes: [HAPCharacteristicID: HAPValue]) -> HTTPResponse {
        let entries = changes
            .sorted { ($0.key.aid, $0.key.iid) < ($1.key.aid, $1.key.iid) }
            .map { Entry(aid: $0.key.aid, iid: $0.key.iid, value: $0.value) }
        return HTTPResponse(status: .ok, contentType: HTTPResponse.hapJSON, body: encode(entries), isEvent: true)
    }

    // MARK: - Helpers

    private static func apply(
        _ write: WriteRequest, to id: HAPCharacteristicID,
        database: inout HAPAccessoryDatabase, subscriptions: inout Set<HAPCharacteristicID>
    ) -> HAPStatusCode {
        guard let characteristic = database.characteristic(id) else { return .resourceDoesNotExist }
        if let ev = write.ev {
            guard characteristic.perms.contains(.events) else { return .notificationNotSupported }
            if ev { subscriptions.insert(id) } else { subscriptions.remove(id) }
        }
        if let value = write.value {
            guard characteristic.perms.contains(.write) else { return .readOnly }
            guard let valid = characteristic.validated(value) else { return .invalidValue }
            // Write-only characteristics such as Identify are triggers and must not hold a value.
            if characteristic.perms.contains(.read) {
                database.setValue(valid, for: id)
            }
        }
        return .success
    }

    /// Parses `"1.11,1.2"`; `nil` if the list is missing, empty or malformed.
    static func parseIDs(_ list: String?) -> [HAPCharacteristicID]? {
        guard let list, !list.isEmpty else { return nil }
        var ids: [HAPCharacteristicID] = []
        for item in list.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = item.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2, let aid = Int(parts[0]), let iid = Int(parts[1]) else { return nil }
            ids.append(HAPCharacteristicID(aid: aid, iid: iid))
        }
        return ids
    }

    private static func encode(_ entries: [Entry]) -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // Encoding plain structs and enums cannot fail.
        return (try? Array(encoder.encode(Body(characteristics: entries)))) ?? []
    }
}

extension HAPCharacteristicsEndpoint.Body: Encodable where Item: Encodable {}
extension HAPCharacteristicsEndpoint.Body: Decodable where Item: Decodable {}
