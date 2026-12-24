#if COCKPIT_ONCE
import AppKit
import Darwin
import Security

/// This scope never reads argv, environment, a window, a profile or a file descriptor's contents.
enum OrbCockpitLocator {
    typealias Issue = OrbCockpit.Issue
    struct ProcessID: Equatable, Sendable {
        let pid: pid_t
        let seconds, micros: UInt64
    }
    struct Listener: Equatable, Sendable {
        let port: Int
        let generation: UInt64
        let localOnly: Bool
    }
    struct Candidate: Sendable {
        let chain: [ProcessID]
        let verified: Bool
        let listeners: [Listener]
    }
    struct Snapshot: Sendable {
        let roots: Int
        let services: [Candidate]
    }
    struct Endpoint: Equatable, Sendable {
        let chain: [ProcessID]
        let listener: Listener
    }
    typealias Inspect = @Sendable () throws -> Snapshot

    static func select(_ s: Snapshot) throws -> Endpoint {
        guard s.roots > 0 else { throw Issue.absent }
        guard s.roots == 1 else { throw Issue.ambiguous }
        guard !s.services.isEmpty else { throw Issue.absent }
        guard s.services.count == 1, let c = s.services.first else { throw Issue.ambiguous }
        guard c.verified, (2...8).contains(c.chain.count),
              c.chain.allSatisfy({ $0.pid > 1 && $0.seconds > 0 }),
              Set(c.chain.map(\.pid)).count == c.chain.count else { throw Issue.identity }
        guard !c.listeners.isEmpty else { throw Issue.absent }
        guard c.listeners.count == 1, let listener = c.listeners.first else { throw Issue.ambiguous }
        guard listener.localOnly, (1024...65535).contains(listener.port),
              listener.generation != 0 else { throw Issue.identity }
        return Endpoint(chain:c.chain, listener:listener)
    }

    private static let bundle = "com.google.antigravity"
    private static let app = "/Applications/Antigravity.app"
    // Conservative candidate policy. Never learn a team ID from the candidate.
    private static let vendor = #"anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
    private static let names = ["language_server_macos_arm", "language_server_macos_x64"]

    private static func signed(_ pid: pid_t, path: String, root: Bool) throws {
        let flags = SecCSFlags(rawValue:1 << 29) // kSecCSNoNetworkAccess in CSCommon.h
        var code: SecCode?
        var disk: SecStaticCode?
        var requirement: SecRequirement?
        var actual: CFURL?
        let condition = vendor + (root ? " and identifier \"com.google.antigravity\"" : "")
        guard path.hasPrefix(app + "/Contents/"),
              URL(fileURLWithPath:path).resolvingSymlinksInPath().path == path,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid:pid] as CFDictionary, [], &code) == errSecSuccess,
              let code, SecRequirementCreateWithString(condition as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
              SecCodeCopyPath(disk, [], &actual) == errSecSuccess, let actual else { throw Issue.identity }
        let location = (actual as URL).standardizedFileURL.path
        guard root ? location == app :
            (location == path || (location.hasPrefix(app + "/Contents/") &&
                location.hasSuffix(".app") && path.hasPrefix(location + "/Contents/MacOS/"))) else { throw Issue.identity }
    }

    private static func identity(_ pid: pid_t, parent: pid_t?) throws -> ProcessID {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue:info))
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_uid == geteuid(), info.pbi_ruid == getuid(),
              parent.map({ UInt32($0) == info.pbi_ppid }) ?? true else { throw Issue.identity }
        return ProcessID(pid:pid,seconds:info.pbi_start_tvsec,micros:info.pbi_start_tvusec)
    }
    private static func executable(_ pid: pid_t) throws -> String {
        var bytes = [UInt8](repeating:0, count:4096)
        let n = bytes.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard n > 0, n < bytes.count, let path = String(bytes:bytes.prefix(Int(n)),encoding:.utf8)
        else { throw Issue.identity }
        return path
    }
    private static func children(_ pid:pid_t) throws -> [pid_t] {
        var ids = [pid_t](repeating:0,count:256)
        let n = ids.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard n >= 0, n < ids.count else { throw Issue.identity }
        return Array(ids.prefix(Int(n)))
    }

    private static func listeners(_ pid:pid_t) throws -> [Listener] {
        var fds = [proc_fdinfo](repeating:proc_fdinfo(), count:4096)
        let n = fds.withUnsafeMutableBytes { proc_pidinfo(pid,PROC_PIDLISTFDS,0,$0.baseAddress,Int32($0.count)) }
        let stride = MemoryLayout<proc_fdinfo>.stride
        guard n > 0, Int(n) % stride == 0, Int(n)/stride < fds.count else { throw Issue.identity }
        var result = [Listener]()
        for fd in fds.prefix(Int(n)/stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout.size(ofValue:info))
            guard proc_pidfdinfo(pid,fd.proc_fd,PROC_PIDFDSOCKETINFO,&info,size) == size
            else { throw Issue.changed }
            guard info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let local = tcp.tcpsi_ini
            let loop = info.psi.soi_family == AF_INET &&
                local.insi_laddr.ina_46.i46a_addr4.s_addr == UInt32(0x7f000001).bigEndian
            let port = UInt16(bigEndian:UInt16(truncatingIfNeeded:local.insi_lport))
            result.append(Listener(port:Int(port),generation:local.insi_gencnt,localOnly:loop))
        }
        return result
    }

    static func inspect() throws -> Snapshot {
        try Task.checkCancellation()
        let roots = NSRunningApplication.runningApplications(withBundleIdentifier:bundle).filter { !$0.isTerminated }
        guard roots.count == 1, let root = roots.first else { return Snapshot(roots:roots.count,services:[]) }
        guard root.bundleURL?.standardizedFileURL.path == app else { throw Issue.identity }
        let pid = root.processIdentifier
        let first = try identity(pid,parent:nil)
        try signed(pid,path:executable(pid),root:true)
        var candidates = [Candidate]()
        var visited = Set([pid])
        func walk(_ chain: [ProcessID]) throws {
            guard let parent = chain.last else { throw Issue.identity }
            for child in try children(parent.pid) {
                try Task.checkCancellation()
                guard visited.insert(child).inserted, visited.count <= 256 else { throw Issue.identity }
                let path = try executable(child)
                // No descent into shells, user tools or unrelated external helpers.
                let named = names.contains((path as NSString).lastPathComponent)
                guard path.hasPrefix(app + "/Contents/") else {
                    if named { throw Issue.identity }
                    continue
                }
                guard chain.count < 8 else { throw Issue.identity }
                let instance = try identity(child,parent:parent.pid)
                try signed(child,path:path,root:false)
                let next = chain + [instance]
                if named {
                    candidates.append(Candidate(chain:next,verified:true,listeners:try listeners(child)))
                }
                try walk(next)
                guard try identity(child,parent:parent.pid) == instance else { throw Issue.changed }
            }
        }
        try walk([first])
        guard !root.isTerminated, try identity(pid,parent:nil) == first else { throw Issue.changed }
        return Snapshot(roots:1,services:candidates)
    }
}
#endif
