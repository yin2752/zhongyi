import Foundation

/// Only called after the user explicitly authorizes the CLI for this session.
/// Never search PATH, import a shell environment or fall back to another account source.
package enum AntigravityOrbCLI {
    package enum Failure: Error { case unavailable, unsupported, noMeasurement, queryFailed }

    package static func resolveBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/Gemini.app/Contents/Helpers/agy",
            "\(home)/Applications/Gemini.app/Contents/Helpers/agy",
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "\(home)/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    package static func fetch() async throws -> Data {
        try Task.checkCancellation()
        guard let binary = Self.resolveBinary() else { throw Failure.unavailable }
        let environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
        ]
        do {
            return try await CLIUsageCommand.run(
                binary: binary, arguments: ["usage", "--json"], environment: environment,
                label: "antigravity-orb-usage", timeout: 30
            ) { directory in
                let version = try await AntigravityCLIUsageFetchStrategy.agyVersion(
                    binary: binary, environment: environment, directory: directory)
                guard let version, version >= (1, 5, 22) else { throw Failure.unsupported }
                try Task.checkCancellation()
            }
        } catch let issue as Failure {
            throw issue
        } catch {
            try Task.checkCancellation()
            // Never forward process diagnostics, raw JSON or account identifiers.
            throw Failure.queryFailed
        }
    }

    package static func parse(_ data: Data, at date: Date) throws -> UsageSnapshot {
        guard data.count <= 1_048_576,
              let report = try? AntigravityStatusProbe.parseCLIUsageReport(data),
              let summary = report.quotaSummary else { throw Failure.noMeasurement }
        // Reject invalid fractions before the generic UI projection can clamp them.
        let groups = summary.groups.compactMap { group -> AntigravityQuotaSummaryGroup? in
            let valid = group.buckets.filter {
                guard !$0.disabled, let fraction = $0.remainingFraction else { return false }
                return (0...1).contains(fraction)
            }
            guard !valid.isEmpty else { return nil }
            return .init(displayName: group.displayName, description: nil, buckets: valid)
        }
        guard !groups.isEmpty else { throw Failure.noMeasurement }
        return try AntigravityStatusSnapshot.usageSnapshot(
            from: .init(description: nil, groups: groups), accountEmail: nil, accountPlan: nil, updatedAt: date)
    }
}
