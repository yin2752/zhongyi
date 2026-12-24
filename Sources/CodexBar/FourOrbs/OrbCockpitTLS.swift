#if COCKPIT_ONCE
import Foundation
import Security
import CryptoKit
import Network

/// No HTTP stack, cookies, authentication callbacks, caches, redirect handling or retries.
/// A single serial queue owns the connection, evidence, continuation and receive buffer.
final class OrbCockpitTLS: @unchecked Sendable {
    typealias Issue = OrbCockpit.Issue
    typealias Once = OrbCockpitOnce
    private let queue = DispatchQueue(label:"FourOrbs.local.once")
    private var channel: NWConnection?
    private var completion: CheckedContinuation<Data,Error>?
    private var prepare: Once.Build?
    private var digest: Data?
    private var buffer = Data()
    private var stopped = false
    private var submitted = false
    private let deadline = DispatchTime.now() + .seconds(8)
    private let endpoint: Once.Endpoint
    private init(_ endpoint:Once.Endpoint) { self.endpoint = endpoint }

    static func exchange(_ endpoint:Once.Endpoint, build:@escaping Once.Build) async throws -> Data {
        let tls = OrbCockpitTLS(endpoint)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { done in
                tls.queue.async {
                    guard !tls.stopped else { done.resume(throwing:Issue.transport); return }
                    tls.completion = done
                    tls.prepare = build
                    tls.open()
                }
            }
        } onCancel: { tls.queue.async { tls.finish(.failure(.transport)) } }
    }

    private func finish(_ result:Result<Data,Issue>) {
        guard !stopped else { return }
        stopped = true
        channel?.stateUpdateHandler = nil
        channel?.cancel()
        channel = nil
        prepare = nil
        digest = nil
        buffer = Data()
        let done = completion
        completion = nil
        switch result {
        case .success(let data): done?.resume(returning:data)
        case .failure(let issue): done?.resume(throwing:issue)
        }
    }

    private func open() {
        guard endpoint.listener.localOnly, let n = UInt16(exactly:endpoint.listener.port), n >= 1024,
              let port = NWEndpoint.Port(rawValue:n) else { finish(.failure(.identity)); return }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options,.TLSv12)
        sec_protocol_options_set_tls_tickets_enabled(options,false)
        sec_protocol_options_set_tls_resumption_enabled(options,false)
        sec_protocol_options_set_tls_false_start_enabled(options,false)
        sec_protocol_options_add_tls_application_protocol(options,"http/1.1")
        sec_protocol_options_set_verify_block(options,{ [weak self] _, object, complete in
            guard let self, !self.stopped, self.digest == nil else { complete(false); return }
            let trust = sec_trust_copy_ref(object).takeRetainedValue()
            guard SecTrustSetNetworkFetchAllowed(trust,false) == errSecSuccess,
                  SecTrustSetPolicies(trust,SecPolicyCreateSSL(true, "127.0.0.1" as CFString)) == errSecSuccess,
                  SecTrustEvaluateWithError(trust,nil),
                  let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
                complete(false)
                self.finish(.failure(.certificate))
                return
            }
            self.digest = Data(SHA256.hash(data:SecCertificateCopyData(leaf) as Data))
            complete(true)
        },queue)
        let params = NWParameters(tls:tls,tcp:NWProtocolTCP.Options())
        params.requiredInterfaceType = .loopback
        params.preferNoProxies = true
        let peer = NWEndpoint.hostPort(host:.ipv4(.loopback),port:port)
        let connection = NWConnection(to:peer,using:params)
        channel = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                guard !self.submitted, let prepare = self.prepare, let digest = self.digest,
                      let path = self.channel?.currentPath, path.usesInterfaceType(.loopback),
                      path.remoteEndpoint == peer else { self.finish(.failure(.identity)); return }
                self.submitted = true
                self.prepare = nil
                do {
                    guard DispatchTime.now() < self.deadline else { throw Issue.transport }
                    let bytes = try prepare(.init(endpoint:self.endpoint,trustedForLoopback:true,certificateSHA256:digest))
                    guard DispatchTime.now() < self.deadline else { throw Issue.transport }
                    self.channel?.send(content:bytes,completion:.contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        if error != nil { self.finish(.failure(.transport)) } else { self.receive() }
                    })
                } catch let issue as Issue { self.finish(.failure(issue)) }
                  catch { self.finish(.failure(.transport)) }
            case .failed(let error):
                if case .tls = error { self.finish(.failure(.certificate)) }
                else { self.finish(.failure(.transport)) }
            case .waiting, .cancelled: self.finish(.failure(.transport))
            default: break
            }
        }
        // Single in-flight deadline only. No repeating work or background refresh.
        queue.asyncAfter(deadline:deadline) { [weak self] in self?.finish(.failure(.transport)) }
        connection.start(queue:queue)
    }

    private func receive() {
        channel?.receive(minimumIncompleteLength:1,maximumLength:16384) { [weak self] bytes, _, closed, error in
            guard let self, !self.stopped else { return }
            guard error == nil, DispatchTime.now() < self.deadline else { self.finish(.failure(.transport)); return }
            if let bytes {
                guard self.buffer.count + bytes.count <= Once.wireLimit else { self.finish(.failure(.invalid)); return }
                self.buffer.append(bytes)
            }
            if closed { self.finish(.success(self.buffer)) }
            else { self.receive() }
        }
    }
}
#endif
