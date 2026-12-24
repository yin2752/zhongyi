import Foundation

// Discovery never requests text, titles, field values or the contents of a
// web area. Only the selected, verified Models page reaches the quota parser.
protocol OrbWebNode: OrbControlNode {
    var webAddress: URL? { get }
    var provenEmpty: Bool { get }
    var disabledAndUnfocused: Bool { get }
    var explicitlyHidden: Bool { get }
    func same(as other: Self) -> Bool
    func belongs(to window: Self) -> Bool
}

struct OrbWebMatch<Node:OrbWebNode> {
    let web:Node
    let window:Node
    let origin:String
    let page:OrbPage
    let wrapper:Node?
    var diagnostics:OrbPathReport? = nil

    func validateIdentity(_ other:Self) throws {
        guard window.same(as:other.window), web.same(as:other.web) else { throw OrbAXError.lost(.staleWeb) }
        switch (wrapper,other.wrapper) {
        case (nil,nil): break
        case let (left?,right?) where left.same(as:right): break
        default: throw OrbAXError.lost(.staleWeb)
        }
        guard origin == other.origin else { throw OrbAXError.lost(.originChanged) }
    }

    func validate(_ other:Self) throws {
        try validateIdentity(other)
        guard page == other.page else { throw OrbAXError.diagnostic(.changedPage) }
    }
}

enum OrbWebAreas {
    // Read-only scans require an explicit Models route. A route that merely
    // happens to be on localhost is never sufficient to inspect page labels.
    enum Purpose {
        case background, oneClickProbe, navigation
        var stage:OrbPathReport.Stage {
            switch self {
            case .background: .read
            case .oneClickProbe: .probe
            case .navigation: .navigation
            }
        }
    }

    // A transparent wrapper must have exactly one structural chain and
    // nothing else. Never enter a document with a real or missing origin.
    // This exception permits passive model reads, never an AXPress.
    private static func nestedModel<N:OrbWebNode>(_ wrapper:N, window:N) throws -> N {
        guard wrapper.belongs(to:window), !wrapper.explicitlyHidden else {
            throw OrbAXError.diagnostic(.nestedArea)
        }
        var cursor = wrapper
        for _ in 0..<6 {
            try Task.checkCancellation()
            guard let children = cursor.structuralChildren, children.count == 1,
                  let child = children.first else { throw OrbAXError.diagnostic(.nestedArea) }
            switch child.role {
            case "AXGroup","AXGenericElement","AXScrollArea": cursor = child
            case "AXWebArea":
                return child
            default: throw OrbAXError.diagnostic(.nestedArea)
            }
        }
        throw OrbAXError.diagnostic(.areaLimit)
    }

    static func resolve<N:OrbWebNode>(_ windows:[N], purpose:Purpose,
        pinClosed:(OrbWebMatch<N>) throws -> Void = { _ in }) throws -> OrbWebMatch<N> {
        var eligible:[OrbWebMatch<N>] = []
        var seen:[(N,N)] = []
        var unknown = false
        var report = OrbPathReport(stage:purpose.stage)
        var nonRoots:[(web:N,window:N,asset:URL?)] = []
        var invalid:OrbAXDiagnostic?
        var excluded = false
        let navigation = purpose == .navigation
        guard !windows.isEmpty else { throw OrbAXError.diagnostic(.noWindow) }
        for window in windows {
            try Task.checkCancellation()
            let nodes = try window.webAreas(passive:!navigation)
            for outer in nodes {
                var web = outer
                try Task.checkCancellation()
                if let duplicate = seen.first(where:{ $0.0.same(as:web) }) {
                    guard duplicate.1.same(as:window) else { throw OrbAXError.diagnostic(.areaOwner) }
                    continue
                }
                guard seen.count < 48 else { throw OrbAXError.diagnostic(.areaLimit) }
                seen.append((web,window))
                let address = web.webAddress
                report.record(OrbPathReport.classify(address))
                guard var url = address else { unknown = true; continue }
                // Do not infer that an unlabeled or zero-size area is inert.
                var wrapper:N?
                if url.absoluteString == "about:blank" {
                    if web.provenEmpty { excluded = true; continue }
                    guard !navigation else { throw OrbAXError.diagnostic(.nestedArea) }
                    wrapper = outer
                    web = try nestedModel(outer,window:window)
                    let nestedAddress = web.webAddress
                    let nestedType = OrbPathReport.classify(nestedAddress)
                    report.record(nestedType,nested:true)
                    guard let current = nestedAddress else { throw OrbAXError.lost(.staleWeb) }
                    guard let route = try? OrbPage.route(current), route.page == .models else {
                        if nestedType.nonRoot { throw OrbAXError.pathCheck(report) }
                        throw OrbAXError.diagnostic(.nestedArea)
                    }
                    url = current
                }
                if OrbPathReport.isRemotePeer(url) {
                    excluded = true
                    continue
                }
                let route:(origin:String,page:OrbPage)
                do { route = try OrbPage.route(url) }
                catch OrbAXError.diagnostic(.invalidPath) {
                    nonRoots.append((web,window,OrbPathReport.assetOrigin(url) == nil ? nil : url))
                    continue
                } catch OrbAXError.diagnostic(let code) {
                    // Fixed precedence, independent of accessibility tree order.
                    if invalid == nil || code.rawValue < (invalid?.rawValue ?? "") { invalid = code }
                    continue
                }
                // Ownership and visibility are vetoes, not a scoring heuristic.
                // A second suspect local peer poisons the whole selection.
                guard web.belongs(to:window) else { throw OrbAXError.diagnostic(.areaOwner) }
                guard !web.explicitlyHidden else { throw OrbAXError.diagnostic(.hiddenArea) }
                eligible.append(OrbWebMatch(web:web,window:window,origin:route.origin,page:route.page,wrapper:wrapper))
            }
        }
        func failure(_ code:OrbAXDiagnostic) -> OrbAXError {
            report.nonRootCount > 0 ? .pathContext(code,report) : .diagnostic(code)
        }
        guard !seen.isEmpty else { throw OrbAXError.diagnostic(.areaMissing) }
        let models = eligible.filter { $0.page == .models }
        guard models.count <= 1 else { throw failure(.duplicateModels) }

        guard eligible.count <= 1 else { throw failure(.areaMultiple) }
        // A non-root region is never selected. It can be classified as an
        // inert sibling only with positive, independently rechecked evidence.
        // No title, label, value or other page contents are inspected.
        if let root = eligible.first {
            for peer in nonRoots {
                try Task.checkCancellation()
                guard let asset = peer.asset, OrbPathReport.assetOrigin(asset) == root.origin,
                      peer.window.same(as:root.window),
                      peer.web.belongs(to:root.window), peer.web.provenEmpty,
                      peer.web.disabledAndUnfocused,
                      let fresh = peer.web.webAddress, fresh.absoluteString == asset.absoluteString,
                      peer.web.belongs(to:root.window),
                      peer.web.provenEmpty, peer.web.disabledAndUnfocused else { continue }
                report.markInert()
            }
        }
        // AX4 passive reads still require a single exact Models route. A
        // competing or malformed model signal vetoes even a passive read.
        if !navigation, var model = models.first {
            guard !report.hasUnresolvedModel else { throw OrbAXError.pathCheck(report) }
            try verify(model)
            model.diagnostics = report
            return model
        }
        if nonRoots.count != report.inert { throw OrbAXError.pathCheck(report) }
        if unknown { throw failure(seen.count > 1 ? .opaquePeer : .areaAddress) }
        if let invalid { throw failure(invalid) }
        guard var only = eligible.first else {
            throw OrbAXError.diagnostic(excluded ? .noLocalArea : .areaMissing)
        }
        try verify(only)
        only.diagnostics = report
        if !navigation {
            guard only.page == .closed else { throw failure(.otherSettings) }
            if purpose == .background { throw failure(.closedRoute) }
            try pinClosed(only)
            throw OrbAXError.noOpenModel
        }
        return only
    }

    private static func verify<N:OrbWebNode>(_ match:OrbWebMatch<N>) throws {
        if let wrapper = match.wrapper {
            guard wrapper.webAddress?.absoluteString == "about:blank",
                  try nestedModel(wrapper,window:match.window).same(as:match.web)
            else { throw OrbAXError.lost(.staleWeb) }
        }
        guard !match.web.explicitlyHidden else { throw OrbAXError.diagnostic(.hiddenArea) }
        if !match.web.belongs(to:match.window) { throw OrbAXError.diagnostic(.areaOwner) }
        guard let url = match.web.webAddress else { throw OrbAXError.lost(.staleWeb) }
        let current = try OrbPage.route(url)
        guard current.origin == match.origin else { throw OrbAXError.lost(.originChanged) }
        guard current.page == match.page else { throw OrbAXError.diagnostic(.changedPage) }
    }
}
