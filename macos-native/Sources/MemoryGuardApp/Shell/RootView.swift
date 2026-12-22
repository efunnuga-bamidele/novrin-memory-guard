import SwiftUI

/// Everything inside the window. The host makes the model and puts this view in the window.
struct RootView: View {
    let model: CareModel
    init(model: CareModel) { self.model = model }
    var body: some View { Color.black }
}
