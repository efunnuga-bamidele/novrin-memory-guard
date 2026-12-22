import CareScanners
import Foundation
import Observation

/// What the Applications page keeps while the person is on another page. It belongs to one scan: a new one starts at the tiles.
@MainActor @Observable final class AppsDesk {
    enum Place { case tiles, uninstall, updates }
    private var place = (Place.tiles, scan: Date.distantPast)
    private var found: (report: AppUpdateReport, at: Date)?
    private(set) var isChecking = false
    /// Why the last check gave no answer.
    private(set) var failure: String?

    func place(_ result: CareResult) -> Place { place.scan == result.time ? place.0 : .tiles }
    func open(_ new: Place, _ result: CareResult) { place = (new, result.time) }
    /// Nil also when a later scan has seen the apps since: they may have been updated.
    func report(_ result: CareResult) -> AppUpdateReport? { found.flatMap { $0.at >= result.time ? $0.report : nil } }

    /// Uses the network, so only a button calls it.
    func check(_ result: CareResult, _ model: CareModel) async {
        guard !isChecking else { return }
        isChecking = true; found = nil; failure = nil
        open(.updates, result)
        let outcome = await model.act(.apps, "checkUpdates", AppUpdateReceiver { [weak self] in await self?.take($0) })
        isChecking = false
        if case .failed(let why) = outcome { failure = why }
        if found == nil, place.0 == .updates { place.0 = .tiles }
    }
    private func take(_ report: AppUpdateReport) { found = (report, .now) }
}
