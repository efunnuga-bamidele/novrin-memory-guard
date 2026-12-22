import CareCore
import Foundation

/// The argument of "setAgent": one of the person's own background items, and whether it should run.
public struct AgentSwitch: Sendable {
    public let label: String
    public let isOn: Bool
    public init(label: String, isOn: Bool) { self.label = label; self.isOn = isOn }
}

/// How a background item stands after "setAgent".
public struct AgentState: Sendable, Equatable {
    public let isDisabled: Bool
    public let isLoaded: Bool
}

extension PerformanceScanner {
    /// - "setAgent", with an `AgentSwitch`: turns a background item on or off. Its file is never touched.
    /// - "openLoginItems", without an argument: opens that page of System Settings.
    /// - "runTask", with the id of an `UpkeepTask`: runs it after a confirm.
    /// - Parameter onAgentState: told how an item stands after "setAgent", also when that failed, before the outcome.
    public static func actions(run: ToolRunner, admin: AdminRunner, openURL: @escaping @Sendable (URL) async throws -> Void,
                               onAgentState: @escaping @Sendable (_ label: String, AgentState) async -> Void = { _, _ in }) -> [String: CareAction] {
        ["setAgent": { argument, context in
            guard let change = argument as? AgentSwitch, isPlainLabel(change.label) else { return .failed("That is not a background item.") }
            return try await set(change, home: context.home, run: run, onState: onAgentState)
        }, "openLoginItems": { _, _ in
            try await openURL(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
            return .done(nil)
        }, "runTask": { argument, context in
            guard let id = argument as? String, let task = UpkeepTask.all.first(where: { $0.id == id }) else { return .failed("Unknown task.") }
            guard await context.confirm(ConfirmPrompt(message: "\(task.name)?", detail: task.detail, button: task.button)) else { return .declined }
            let problem = ActionOutcome.failed("macOS reported a problem, so this may not have finished.")
            switch task.work {
            case .admin(let command, let prompt):
                return switch await admin(command, prompt: prompt) {
                case .done: .done(nil)
                case .cancelled: .declined
                case .failed: problem
                }
            case .tool(let tool, let arguments):
                return await run(tool, arguments, timeout: .seconds(300)) == nil ? problem : .done(nil)
            }
        }]
    }

    private static func set(_ change: AgentSwitch, home: String, run: ToolRunner,
                            onState: @Sendable (String, AgentState) async -> Void) async throws -> ActionOutcome {
        let label = change.label, isOn = change.isOn
        if SystemScan.isApple(label) || isNovrin(label) { return .failed("Memory Guard does not change this one.") }
        let folder = LaunchAgent.folder(home: home)
        guard isRealFolder(folder),
              let agent = try await LaunchAgent.read(folder, run).first(where: { $0.label.utf8.elementsEqual(label.utf8) && !$0.isLink }) else {
            return .failed("It is no longer among your background items. Scan again.")
        }
        func launchctl(_ arguments: String...) async -> Bool { await run("/bin/launchctl", arguments) != nil }
        let target = "\(LaunchState.domain)/\(label)"
        if isOn { if await launchctl("enable", target) { _ = await launchctl("bootstrap", LaunchState.domain, agent.file) } }
        else if await launchctl("disable", target) { _ = await launchctl("bootout", target) }

        // launchctl also fails when there was nothing to do, so only the state afterwards says whether this worked.
        let now = await LaunchState.read(run)
        guard let disabled = now.disabled, let loaded = now.loaded else { return .failed("macOS did not say whether that worked. Scan again.") }
        let state = AgentState(isDisabled: disabled[label] ?? agent.isOff, isLoaded: loaded.contains(label))
        await onState(label, state)
        if state.isDisabled == isOn { return .failed(isOn ? "macOS did not turn it on." : "macOS did not turn it off.") }
        if state.isLoaded != isOn {
            return .failed(isOn ? "It is on, but macOS has not started it. It may start when you next log in."
                : "It will not start again, but it is still running for now.")
        }
        return .done(nil)
    }

    /// Neither the folder nor one around it is a link.
    private static func isRealFolder(_ folder: String) -> Bool {
        var path = ""
        return SystemScan.split(folder, at: "/").dropFirst().allSatisfy { part in
            path = SystemScan.join(path, part)
            return (try? FileStat(at: path))?.isDirectory ?? false
        }
    }
}
