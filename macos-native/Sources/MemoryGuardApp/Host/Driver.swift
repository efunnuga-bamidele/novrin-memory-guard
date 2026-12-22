#if DEBUG
import AppKit

/// Lets a script drive a test copy: it reads commands from the named pipe `drive` in the support folder and writes what
/// it sees to `state.json` there. Only for a made-up home, and only when the pipe exists.
@MainActor final class Driver {
    private let app: AppHost, folder: String
    private let source: any DispatchSourceRead

    init?(_ app: AppHost, _ folder: String) {
        self.app = app; self.folder = folder
        let file = open(folder + "/drive", O_RDWR | O_NONBLOCK | O_CLOEXEC)
        var info = stat()
        guard file >= 0, fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { if file >= 0 { close(file) }; return nil }
        source = DispatchSource.makeReadSource(fileDescriptor: file, queue: .main)
        source.setEventHandler { [weak self] in
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = read(file, &bytes, bytes.count)
            guard count > 0 else { return }
            let lines = String(decoding: bytes[..<count], as: UTF8.self).split(separator: "\n").map(String.init)
            MainActor.assumeIsolated { for line in lines { self?.run(line.split(separator: " ").map(String.init)) } }
        }
        source.resume()
    }
    private func run(_ words: [String]) {
        let id = words.dropFirst().first.flatMap(SectionID.init) ?? .smart
        switch words.first {
        case "close": app.window?.performClose(nil)
        case "show": app.show(id)
        case "popover": app.menuBar?.toggle()
        case "scan": Task { app.care.open(id); await app.care.scan(id)?.value; write() }; return
        default: break
        }
        write()
    }
    private func write() {
        let here = app.care.here
        let state: [String: Any] = ["window": app.window?.isVisible ?? false, "windowNumber": app.window?.windowNumber ?? 0,
            "dock": NSApp.activationPolicy() == .regular, "popover": app.menuBar?.isOpen ?? false, "popoverNumber": app.menuBar?.popoverWindow ?? 0,
            "section": app.care.current.rawValue, "phase": "\(here.phase)", "error": here.error ?? "", "found": here.result?.items().map { $0.path ?? $0.name } ?? []]
        try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys, .withoutEscapingSlashes])
            .write(to: URL(fileURLWithPath: folder + "/state.json"), options: .atomic)
    }
}
#endif
