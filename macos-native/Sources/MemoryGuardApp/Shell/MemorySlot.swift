import SwiftUI

/// The place of the Memory page. It fills the window right of the narrow sidebar, under the title bar, on the Memory light.
/// Replace the body with the page; `\.theme` is already Memory's.
struct MemorySlot: View {
    let model: CareModel
    var body: some View {
        Emblem(id: .memory, mood: .idle).frame(width: 240).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
