import Foundation
import Security
import CryptoKit

/// An explicit, one-request local capability. Nothing here discovers ports,
/// reads credentials or grants access. The review target has no live transport.
enum OrbCockpitClient {
    typealias Issue = OrbCockpit.Issue
    typealias Read = @Sendable () async throws -> Data
    static let path = "/exa.language_server_pb.LanguageServerService/GetUserStatus"
    static let limit = 1_048_576

    static func request(port: Int) throws -> URLRequest {
        guard (1024...65535).contains(port),
              let url = URL(string:"https://127.0.0.1:\(port)" + path) else { throw Issue.identity }
        var r = URLRequest(url:url, cachePolicy:.reloadIgnoringLocalCacheData, timeoutInterval:6)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.setValue("application/json", forHTTPHeaderField:"Content-Type")
        r.setValue("1", forHTTPHeaderField:"Connect-Protocol-Version")
        r.httpBody = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#.utf8)
        return r
    }
    static func check(_ response: HTTPURLResponse, expected: URL) throws {
        guard response.url == expected else { throw Issue.identity }
        if [401,403].contains(response.statusCode) { throw Issue.denied }
        guard response.statusCode == 200 else { throw Issue.transport }
        guard response.mimeType == "application/json", response.expectedContentLength <= limit else { throw Issue.invalid }
    }

    #if !COCKPIT_REVIEW && !COCKPIT_ONCE
    /// A future approved host must supply an independently verified peer and
    /// a session scoped to this request. Do not take a pin from an untrusted probe.
    struct Grant: Sendable {
        let port: Int
        let certificateSHA256: Data
        let authorize: @Sendable () throws -> String
    }
    private final class Peer: NSObject, URLSessionTaskDelegate, Sendable {
        let port: Int
        let pin: Data
        init(_ grant: Grant) { port = grant.port; pin = grant.certificateSHA256 }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  space.host == "127.0.0.1", space.port == port,
                  let trust = space.serverTrust,
                  SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil),
                  let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
                  Data(SHA256.hash(data:SecCertificateCopyData(leaf) as Data)) == pin else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust:trust))
        }
    }
    static func fetch(_ grant: Grant?) async throws -> Data {
        guard let grant else { throw Issue.locked }
        guard grant.certificateSHA256.count == 32 else { throw Issue.identity }
        try Task.checkCancellation()
        var req = try request(port:grant.port)
        guard let target = req.url else { throw Issue.identity }
        guard let proof = try? grant.authorize(), (1...512).contains(proof.utf8.count),
              proof.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Issue.denied }
        req.setValue(proof, forHTTPHeaderField:"X-Codeium-Csrf-Token")
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration:config, delegate:Peer(grant), delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (bytes,response) = try await session.bytes(for:req)
            guard let http = response as? HTTPURLResponse else { throw Issue.transport }
            try check(http, expected:target)
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw Issue.invalid }
                data.append(byte)
            }
            try Task.checkCancellation()
            return data
        } catch let issue as Issue { throw issue }
          catch let error as URLError where [.serverCertificateUntrusted,.secureConnectionFailed,
              .serverCertificateHasUnknownRoot,.userCancelledAuthentication].contains(error.code) {
            throw Issue.identity
        } catch { throw Issue.transport }
    }
    #endif
}
