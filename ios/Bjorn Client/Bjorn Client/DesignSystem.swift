import SwiftUI

enum BjornDesign {
    static let accent = Color.red
    static let cardCornerRadius: CGFloat = 16
    static let thumbnailCornerRadius: CGFloat = 8
    static let actionSize: CGFloat = 44
}

enum BjornGlyph {
    static let download = "arrow.down.circle"
    static let cancel = "xmark.circle"
    static let retry = "arrow.clockwise"
    static let waiting = "clock"
    static let failure = "exclamationmark.circle"
    static let completed = "checkmark.circle.fill"
}

struct BjornActionLabel: View {
    let title: String
    let icon: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.headline)
                .frame(width: BjornDesign.actionSize, height: BjornDesign.actionSize)
                .background(.thinMaterial, in: Circle())
            Text(title)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
        }
        .frame(minWidth: BjornDesign.actionSize)
    }
}
