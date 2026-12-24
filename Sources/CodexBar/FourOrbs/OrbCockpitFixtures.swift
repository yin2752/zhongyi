#if COCKPIT_REVIEW || COCKPIT_TESTS
import Foundation

/// The review UI and its tests consume the same deterministic examples.
actor OrbCockpitFixtures {
    static let grouped = #"""
    {"userStatus":{"quotaSummary":{"groups":[
        {"displayName":"Gemini Models","buckets":[
            {"id":"gemini-5h","window":"5h","remainingFraction":0.72},
            {"id":"gemini-weekly","window":"weekly","remainingFraction":0.54}]},
        {"name":"Claude and GPT models","buckets":[
            {"id":"3p-5h","remainingFraction":0.29},
            {"id":"3p-weekly","remainingFraction":0.83}]}
    ]}}}
    """#
    static let models = #"""
    {"userStatus":{"cascadeModelConfigData":{"clientModelConfigs":[
        {"label":"Gemini synthetic","quotaInfo":{"remainingFraction":0.66}},
        {"label":"Claude synthetic","quotaInfo":{"remainingFraction":0.92}}
    ]}}}
    """#
    private(set) var calls = 0
    func next() throws -> Data {
        defer { calls += 1 }
        switch calls % 4 {
        case 0: return Data(Self.grouped.utf8)
        case 1: return Data(Self.models.utf8)
        case 2: throw OrbCockpit.Issue.denied
        default: return Data(#"{"userStatus":{"quotaSummary":{"groups":[]}}}"#.utf8)
        }
    }
}
#endif
