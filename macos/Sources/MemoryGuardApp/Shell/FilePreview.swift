import AppKit
import CareCore
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// A small picture of a file, or its icon. Asked for once its row has stayed in sight for a moment, so fast scrolling asks for nothing.
struct FilePreview: View {
    let item: CareItem
    @State private var made: Previews.Made?
    init(item: CareItem) { self.item = item; _made = State(initialValue: Previews.kept(item.id)) }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        ZStack {
            if let made, made.isPicture {
                Image(decorative: made.image, scale: 2).resizable().scaledToFill().frame(width: 36, height: 36).clipShape(shape).overlay { shape.strokeBorder(.black.opacity(0.12)) }
            } else if let made {
                Image(decorative: made.image, scale: 2).resizable().scaledToFit()
            } else { shape.fill(.black.opacity(0.05)) }
        }
        .frame(width: 36, height: 36).accessibilityHidden(true)
        .task(id: item.id) {
            made = Previews.kept(item.id)
            guard made == nil, let path = item.path, (try? await Task.sleep(for: .milliseconds(150))) != nil, let new = await Previews.make(path), !Task.isCancelled else { return }
            Previews.keep(new, item.id)
            withAnimation(.easeOut(duration: 0.18)) { made = new }
        }
    }
}

@MainActor enum Previews {
    final class Made: Sendable {
        let image: CGImage, isPicture: Bool
        init(_ image: CGImage, isPicture: Bool) { self.image = image; self.isPicture = isPicture }
    }
    private static let cache: NSCache<NSString, Made> = { let new = NSCache<NSString, Made>(); new.countLimit = 400; return new }()
    static func kept(_ id: ItemID) -> Made? { cache.object(forKey: id.description as NSString) }
    static func keep(_ made: Made, _ id: ItemID) { cache.setObject(made, forKey: id.description as NSString) }

    /// What to ask Quick Look for; nil for a file that is not on this Mac, because reading it could download it.
    nonisolated static func wanted(_ path: String) -> QLThumbnailGenerator.Request.RepresentationTypes? {
        guard let stat = try? FileStat(at: path), !stat.isDataless else { return nil }
        return stat.isFile && type(path).conforms(to: .image) ? .thumbnail : .icon
    }
    private nonisolated static func type(_ path: String) -> UTType { UTType(filenameExtension: (path as NSString).pathExtension) ?? .data }

    @concurrent nonisolated static func make(_ path: String) async -> Made? {
        if let wanted = wanted(path) {
            nonisolated(unsafe) let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 56, height: 56), scale: 2, representationTypes: wanted)
            let answer = await withTaskCancellationHandler { try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage } onCancel: { QLThumbnailGenerator.shared.cancel(request) }
            if let answer { return Made(answer, isPicture: wanted == .thumbnail) }
        }
        // The icon of its kind, found by name alone.
        var box = CGRect(x: 0, y: 0, width: 72, height: 72)
        return Task.isCancelled ? nil : NSWorkspace.shared.icon(for: type(path)).cgImage(forProposedRect: &box, context: nil, hints: nil).map { Made($0, isPicture: false) }
    }
}
