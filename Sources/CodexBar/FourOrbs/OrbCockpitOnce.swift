#if COCKPIT_ONCE
import Foundation
import Darwin

/// One user gesture, one process selection, one TLS connection, one HTTP message.
/// All dependencies here are local. An authority must come from a separately trusted
/// host integration; neither the candidate process nor the TLS probe can supply it.
final class OrbCockpitOnce: Sendable {
    typealias Issue = OrbCockpit.Issue
    typealias Endpoint = OrbCockpitLocator.Endpoint
    typealias Inspect = OrbCockpitLocator.Inspect
    struct Authority: Sendable {
        let endpoint: Endpoint
        let certificateSHA256: Data
        let expires: ContinuousClock.Instant
        // A host-provided one-use, read-only grant for GetUserStatus only.
        // Return value must be fresh, locally issued CSRF bytes, never an OAuth token.
        let issueLocalCSRF: @Sendable (Endpoint) throws -> [UInt8]
    }
    typealias Broker = @Sendable (Endpoint) throws -> Authority
    struct Evidence: Sendable {
        let endpoint: Endpoint
        let trustedForLoopback: Bool
        let certificateSHA256: Data
    }
    typealias Build = @Sendable (Evidence) throws -> Data
    typealias Exchange = @Sendable (Endpoint, @escaping Build) async throws -> Data

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func take() throws {
            try lock.withLock {
                guard !used else { throw Issue.spent }
                used = true
            }
        }
        var taken: Bool { lock.withLock { used } }
    }
    private let attempt = Gate()
    private let inspect: Inspect
    private let broker: Broker?
    private let exchange: Exchange

    init(inspect: @escaping Inspect, broker: Broker?, exchange: @escaping Exchange) {
        self.inspect = inspect
        self.broker = broker
        self.exchange = exchange
    }

    static func local() -> OrbCockpitOnce {
        // No independently authenticated desktop session handoff has been verified.
        // This build can diagnose the signed listener but cannot open a socket.
        OrbCockpitOnce(inspect: OrbCockpitLocator.inspect, broker:nil, exchange: OrbCockpitTLS.exchange)
    }

    func perform() async throws -> Data {
        try attempt.take()
        do {
            try Task.checkCancellation()
            let endpoint = try OrbCockpitLocator.select(inspect())
            guard let broker else { throw Issue.noIssuer }
            try Task.checkCancellation()
            let binding = try broker(endpoint)
            guard binding.endpoint == endpoint, binding.expires > .now else { throw Issue.denied }
            guard binding.certificateSHA256.count == 32,
                  binding.certificateSHA256.contains(where:{ $0 != 0 }) else { throw Issue.certificate }
            let sent = Gate()
            let issued = Gate()
            let canceled = Gate()
            let inspect = self.inspect
            let data = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await exchange(endpoint) { evidence in
                    try sent.take()
                    guard !canceled.taken, evidence.endpoint == endpoint else { throw Issue.changed }
                    guard evidence.trustedForLoopback, evidence.certificateSHA256 == binding.certificateSHA256
                    else { throw Issue.certificate }
                    guard try OrbCockpitLocator.select(inspect()) == endpoint else { throw Issue.changed }
                    guard !canceled.taken, binding.expires > .now else { throw Issue.denied }
                    var proof = try binding.issueLocalCSRF(endpoint)
                    defer { proof.withUnsafeMutableBytes { if let p = $0.baseAddress { _ = memset_s(p,$0.count,0,$0.count) } } }
                    guard !canceled.taken, binding.expires > .now else { throw Issue.denied }
                    let request = try Self.message(port:endpoint.listener.port, proof:proof)
                    guard !canceled.taken else { throw Issue.denied }
                    try issued.take()
                    return request
                }
            } onCancel: { try? canceled.take() }
            try Task.checkCancellation()
            guard issued.taken, try OrbCockpitLocator.select(inspect()) == endpoint else { throw Issue.changed }
            return try Self.body(data)
        } catch let issue as Issue { throw issue }
        catch { throw Issue.transport }
    }

    private static func message(port:Int, proof:[UInt8]) throws -> Data {
        // Conservative UUID syntax is an additional filter, never proof of provenance.
        let hyphens = [8,13,18,23]
        guard proof.count == 36, proof.enumerated().allSatisfy({ i, b in
            hyphens.contains(i) ? b == 45 : (48...57).contains(b) || (65...70).contains(b) || (97...102).contains(b)
        }), proof.contains(where:{ $0 != 48 && $0 != 45 }) else { throw Issue.denied }
        let request = try OrbCockpitClient.request(port:port)
        guard let body = request.httpBody else { throw Issue.invalid }
        let header = [
            "POST \(OrbCockpitClient.path) HTTP/1.1", "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json", "Connect-Protocol-Version: 1",
            "Accept-Encoding: identity", "Connection: close", "Content-Length: \(body.count)",
            "X-Codeium-Csrf-Token: "
        ].joined(separator:"\r\n")
        var bytes = Data(header.utf8)
        bytes.reserveCapacity(bytes.count + proof.count + body.count + 4)
        bytes.append(contentsOf:proof)
        bytes.append(contentsOf:"\r\n\r\n".utf8)
        bytes.append(body)
        return bytes
    }

    static let wireLimit = OrbCockpitClient.limit + 65536
    private static let line = Data([13,10])
    static func body(_ wire:Data) throws -> Data {
        guard wire.count <= wireLimit, let split = wire.range(of:Data([13,10,13,10])),
              split.lowerBound <= 16384,
              let head = String(data:wire[..<split.lowerBound],encoding:.ascii) else { throw Issue.invalid }
        let fields = head.components(separatedBy:"\r\n")
        let parts = fields[0].split(separator:" ",maxSplits:2)
        guard parts.count >= 2, parts[0] == "HTTP/1.1", parts[1].count == 3, let code = Int(parts[1])
        else { throw Issue.invalid }
        switch code {
        case 200: break
        case 300..<400: throw Issue.redirect
        case 401,403: throw Issue.denied
        default: throw Issue.transport
        }
        var headers = [String:String]()
        for field in fields.dropFirst() {
            guard let colon = field.firstIndex(of:":"), colon > field.startIndex,
                  field.utf8.allSatisfy({ (32...126).contains($0) }) else { throw Issue.invalid }
            let key = field[..<colon].lowercased()
            guard key.utf8.allSatisfy({ $0 == 45 || (97...122).contains($0) || (48...57).contains($0) }),
                  headers[key] == nil else { throw Issue.invalid }
            headers[key] = field[field.index(after:colon)...].trimmingCharacters(in:.whitespaces).lowercased()
        }
        guard headers["location"] == nil, headers["content-encoding"] == nil,
              headers["content-type"]?.components(separatedBy:";").first == "application/json" else { throw Issue.invalid }
        let payload = Data(wire[split.upperBound...])
        if let size = headers["content-length"] {
            guard headers["transfer-encoding"] == nil, size == String(payload.count),
                  (1...OrbCockpitClient.limit).contains(payload.count) else { throw Issue.invalid }
            return payload
        }
        guard headers["transfer-encoding"] == "chunked" else { throw Issue.invalid }
        var offset = 0, result = Data()
        while offset < payload.count {
            guard let end = payload.range(of:line,in:offset..<min(offset + 10,payload.count)),
                  let size = String(data:payload[offset..<end.lowerBound],encoding:.ascii),
                  size.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  let n = Int(size,radix:16), n <= OrbCockpitClient.limit - result.count else { throw Issue.invalid }
            let next = end.upperBound + n
            guard next + 2 <= payload.count, payload[next..<(next+2)] == line else { throw Issue.invalid }
            if n == 0 {
                guard next+2 == payload.count, !result.isEmpty else { throw Issue.invalid }
                return result
            }
            result.append(payload[end.upperBound..<next])
            offset = next + 2
        }
        throw Issue.invalid
    }
}
#endif
