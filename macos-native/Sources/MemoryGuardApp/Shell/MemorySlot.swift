import SwiftUI

/// The place of the Memory page. It fills the window right of the narrow sidebar, under the title bar, on the Memory light.
struct MemorySlot: View {
    let model: CareModel
    @Environment(MemoryModel.self) private var memory: MemoryModel?
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            if let memory, let page = memory.page {
                MemoryPageView(memory: memory, page: page, say: model.say).transition(Motion.page(reduced))
            } else {
                VStack(spacing: Space.xl) {
                    Emblem(id: .memory, mood: memory == nil ? .still : .scanning).frame(width: 240)
                    Text(memory == nil ? "Memory is not being watched" : "Reading memory…").font(Type.headline)
                }
                .transition(Motion.page(reduced))
            }
        }
        .animation(.default, value: memory?.page == nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
