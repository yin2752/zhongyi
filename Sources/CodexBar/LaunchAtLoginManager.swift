import CodexBarCore
import ServiceManagement

enum LaunchAtLoginManager {
    typealias StatusProvider = () -> SMAppService.Status
    typealias RegistrationAction = () throws -> Void

    private static let isRunningTests = TestProcessSafety.isRunning

    static func setEnabled(_ enabled: Bool) {
        // Standalone build never modifies login items.
        return
    }

    static func setEnabled(
        _ enabled: Bool,
        status: StatusProvider,
        register: RegistrationAction,
        unregister: RegistrationAction)
    {
        do {
            if enabled {
                switch status() {
                case .enabled, .requiresApproval:
                    return
                case .notRegistered, .notFound:
                    try register()
                @unknown default:
                    try register()
                }
            } else {
                switch status() {
                case .enabled, .requiresApproval:
                    try unregister()
                case .notRegistered, .notFound:
                    return
                @unknown default:
                    try unregister()
                }
            }
        } catch {
            CodexBarLog.logger(LogCategories.launchAtLogin).error("Failed to update login item: \(error)")
        }
    }
}
