import AppKit
import CareCore
import CareScanners

/// The care service with the real system behind it. For a test copy, whatever reaches past its made-up home refuses.
struct LiveCare: Sendable {
    let launch: Launch
    private var refusal: String { Launch.refusal ?? "" }

    func service(confirm: @escaping @Sendable (ConfirmPrompt) async -> Bool, progress: @escaping @Sendable (CareProgress) -> Void,
                 log: @escaping @Sendable (String, Int) -> Void, onAgentState: @escaping @Sendable (String, AgentState) async -> Void) -> CareService {
        let run = runner, trash = trashCan, home = launch.home
        let openURL: @Sendable (URL) async throws -> Void = { if !(await open($0)) { throw CareError("macOS did not open it.") } }
        return CareService(
            CareDependencies(home: home, run: run, trash: { try await trash.trash($0) }, confirm: confirm,
                             openApps: { await OpenPrograms.read(run)?.names }, syncedFolders: { await CloudFolders.synced(home: home, run: run) },
                             openOwners: { await OpenPrograms.owners(run) },
                             thumbnail: { await PictureThumbnail.grey($0) }, progress: progress, log: log),
            scanners: [.cleanup: CleanupScanner(), .protection: ProtectionScanner(), .performance: PerformanceScanner(),
                       .apps: AppsScanner(), .clutter: ClutterScanner(), .lens: LensScanner()],
            actions: [.cleanup: CleanupScanner.actions, .protection: ProtectionScanner.actions(run: run, openURL: openURL),
                      .performance: PerformanceScanner.actions(run: run, admin: admin, openURL: openURL, onAgentState: onAgentState),
                      .apps: AppsScanner.actions(run: run, open: { await open($0) })])
    }
    @MainActor private func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }

    var runner: ToolRunner {
        guard launch.isTrial else { return Tools.runner }
        return ToolRunner { tool, arguments, timeout in
            Self.onlyReads(tool, arguments) ? await Tools.runner(tool, arguments, timeout: timeout) : nil
        }
    }
    /// The tools a test copy may run: those that change nothing.
    static func onlyReads(_ tool: String, _ arguments: [String]) -> Bool {
        switch tool {
        case "/bin/launchctl": ["print-disabled", "list"].contains(arguments.first)
        case "/usr/bin/defaults": arguments.first == "read"
        case "/usr/bin/plutil": arguments.first == "-extract" || arguments.starts(with: ["-convert", "json", "-o", "-"])
        case "/bin/ps", "/usr/bin/mdls", "/usr/bin/mdfind", "/usr/bin/sw_vers", "/usr/bin/codesign", "/usr/bin/xattr": true
        default: false
        }
    }

    var trashCan: TrashCan {
        guard launch.isTrial else {
            return TrashCan(home: launch.home, move: { try FileManager.default.trashItem(at: URL(fileURLWithPath: $0, isDirectory: false), resultingItemURL: nil) },
                            script: { arguments in
                                let result = await Tools.run(TrashCan.scriptTool, arguments, timeout: .seconds(11 * 60))
                                return result.status == 0 ? nil : result.errorText
                            })
        }
        // A scan of the apps lists the real ones too, so only what is in the made-up home may move.
        return TrashCan(home: launch.home, move: { [home = launch.home, refusal] path in
            guard path.hasPrefix(home + "/") else { throw CareError(refusal) }
            let folder = home + "/.Trash"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: path, toPath: "\(folder)/\(UUID().uuidString) \((path as NSString).lastPathComponent)")
        }, script: { [refusal] _ in refusal })
    }

    var admin: AdminRunner {
        if launch.isTrial { return AdminRunner { [refusal] _, _ in .failed(refusal) } }
        return AdminRunner { command, prompt in
            Self.outcome(await Tools.run(TrashCan.scriptTool, ["-e", Self.script(command, prompt)], timeout: .seconds(10 * 60)))
        }
    }
    static func script(_ command: StaticString, _ prompt: StaticString) -> String {
        func quoted(_ text: StaticString) -> String {
            "\"" + "\(text)".replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return "do shell script \(quoted(command)) with prompt \(quoted(prompt)) with administrator privileges"
    }
    static func outcome(_ result: ToolResult) -> AdminRunner.Outcome {
        result.status == 0 ? .done : result.errorText.contains("-128") ? .cancelled : .failed(result.errorText)
    }
}
