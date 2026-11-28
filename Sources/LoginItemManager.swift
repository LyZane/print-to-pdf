import Foundation

enum LoginItemManager {
    static let label = "com.printtopdf.app"

    private static var agentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents")
            .appendingPathComponent("\(label).plist")
    }

    static func setEnabled(_ enabled: Bool, bundleURL: URL) throws {
        let manager = FileManager.default
        guard enabled else {
            if manager.fileExists(atPath: agentURL.path) {
                try manager.removeItem(at: agentURL)
            }
            return
        }

        // Only register the next login. The current app is already running, so
        // bootstrapping the agent here would create a duplicate background app.
        let executable = bundleURL.appendingPathComponent("Contents/MacOS/Print To PDF").path
        try manager.createDirectory(at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable, "--background"],
            "RunAtLoad": true,
            "ProcessType": "Background",
            "WorkingDirectory": bundleURL.path
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentURL)
    }
}
