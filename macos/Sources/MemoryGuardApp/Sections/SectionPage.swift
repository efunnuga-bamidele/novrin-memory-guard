import CareCore
import SwiftUI

struct Summary: Equatable {
    let headline: String
    let sub: String
    init(_ headline: String, _ sub: String = "") { self.headline = headline; self.sub = sub }
}
/// A section's line in Smart Care. `ids`: what its Clean may remove.
struct SmartAnswer {
    let value: String
    let sub: String
    var ids: [ItemID] = []
}
struct Tile: Identifiable {
    enum Action {
        case review([String])
        case act(String)
        case privacy(PrivacyPane)
        case rescan
        case run(@MainActor () -> Void)
    }
    struct Button { let title: String; let action: Action }
    let title: String
    let sub: String
    var buttons: [Button] = []
    /// Takes a whole row.
    var isWide = false
    var id: String { title }
}
enum PrivacyPane: String {
    case disk = "Privacy_AllFiles", camera = "Privacy_Camera", microphone = "Privacy_Microphone", screen = "Privacy_ScreenCapture"
    case accessibility = "Privacy_Accessibility", location = "Privacy_LocationServices", automation = "Privacy_Automation"
    init?(permission: String) {
        let all: [String: Self] = ["disk": .disk, "camera": .camera, "microphone": .microphone, "screen": .screen,
                                   "accessibility": .accessibility, "location": .location, "automation": .automation]
        guard let pane = all[permission] else { return nil }
        self = pane
    }
}

/// One section of the window. The shell does the rest: the start page, the scan, the tiles, the manager and the end page.
/// To give a section a results page of its own, answer `resultsView`; it stands under the headline, in place of the tiles.
@MainActor protocol SectionPage {
    var id: SectionID { get }
    var title: String { get }
    var tagline: String { get }
    var features: [String] { get }
    /// Shown while it scans.
    var verb: String { get }
    /// False hides the round button on the results: the page has its own.
    var canClean: Bool { get }
    /// The groups that the section shows in a place of its own: the shared review page leaves them out.
    var ownGroups: [String] { get }
    func summary(_ result: CareResult) -> Summary
    func tiles(_ result: CareResult) -> [Tile]
    func smart(_ result: CareResult, ticked: Set<ItemID>) -> SmartAnswer?
    func resultsView(_ result: CareResult, _ model: CareModel) -> AnyView?
    /// Controls under the features on the start page.
    func startView(_ model: CareModel) -> AnyView?
}
extension SectionPage {
    var canClean: Bool { true }
    var ownGroups: [String] { [] }
    func summary(_ result: CareResult) -> Summary { Summary(title) }
    func tiles(_ result: CareResult) -> [Tile] { [] }
    func smart(_ result: CareResult, ticked: Set<ItemID>) -> SmartAnswer? { nil }
    func resultsView(_ result: CareResult, _ model: CareModel) -> AnyView? { nil }
    func startView(_ model: CareModel) -> AnyView? { nil }
}
