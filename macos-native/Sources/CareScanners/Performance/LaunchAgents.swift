import CareCore
import Foundation

/// A launchd file: something that starts in the background.
struct LaunchAgent: Sendable {
    let file: String
    let isLink: Bool
    let label: String
    let program: String
    /// What the file itself says; launchd's own list goes before it.
    let isOff: Bool
    /// Its app lets nobody else read the file, so only the file's name is known.
    var isShut = false

    static func folder(home: String) -> String { "\(home)/Library/LaunchAgents" }

    /// The launchd files in `folder`; `onError` is called once for each thing that cannot be read.
    /// `namesShut`: a file that only the system may open is listed by its name instead.
    static func read(_ folder: String, _ run: ToolRunner, namesShut: Bool = false, onError: () -> Void = {}) async throws -> [LaunchAgent] {
        var agents: [LaunchAgent] = []
        for entry in FileTree.children(of: folder, onError: { _, _ in onError() }) where entry.name.hasSuffix(".plist") && !entry.stat.isDirectory {
            try Task.checkCancellation()
            if namesShut, access(entry.path, R_OK) != 0, errno == EACCES {
                agents.append(LaunchAgent(file: entry.path, isLink: entry.stat.isLink, label: String(entry.name.dropLast(6)), program: "", isOff: false, isShut: true))
                continue
            }
            let json = await run("/usr/bin/plutil", ["-convert", "json", "-o", "-", entry.path])
            guard let json, let file = try? JSONDecoder().decode(File.self, from: Data(json.utf8)) else { onError(); continue }
            agents.append(LaunchAgent(file: entry.path, isLink: entry.stat.isLink, label: file.label, program: file.program, isOff: file.isOff))
        }
        return agents
    }

    /// Only the label must be right: anything else odd in the file is left out.
    private struct File: Decodable {
        enum CodingKeys: String, CodingKey { case label = "Label", program = "Program", arguments = "ProgramArguments", disabled = "Disabled" }
        let label: String
        let program: String
        let isOff: Bool

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            label = try values.decode(String.self, forKey: .label)
            isOff = (try? values.decode(Bool.self, forKey: .disabled)) ?? false
            var arguments = try? values.nestedUnkeyedContainer(forKey: .arguments)
            let first = try? arguments?.decode(String.self), named = try? values.decode(String.self, forKey: .program)
            program = named.flatMap { $0.isEmpty ? nil : $0 } ?? first ?? ""
        }
    }
}

/// What launchd says for this person now; either is nil if it did not answer.
struct LaunchState: Sendable {
    static let domain = "gui/\(getuid())"
    var disabled: [String: Bool]?
    var loaded: Set<String>?

    static func read(_ run: ToolRunner) async -> LaunchState {
        let off = await run("/bin/launchctl", ["print-disabled", domain]), list = await run("/bin/launchctl", ["list"])
        return LaunchState(disabled: off.map(parseDisabled), loaded: list.map { list in
            Set(SystemScan.split(list, at: "\n").dropFirst().compactMap { line in
                let columns = SystemScan.split(line, at: "\t")
                return columns.count > 2 && !columns[2].isEmpty ? columns[2] : nil
            })
        })
    }

    /// Lines such as `"com.acme.sync" => disabled`.
    private static func parseDisabled(_ text: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for line in SystemScan.split(text, at: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard SystemScan.starts(line, with: "\""), let arrow = line.range(of: "\" => ", options: [.backwards, .literal]) else { continue }
            let label = line[..<arrow.lowerBound].dropFirst()
            guard !label.isEmpty, let isOff = ["enabled": false, "disabled": true, "false": false, "true": true][line[arrow.upperBound...]] else { continue }
            out[String(label)] = isOff
        }
        return out
    }
}
