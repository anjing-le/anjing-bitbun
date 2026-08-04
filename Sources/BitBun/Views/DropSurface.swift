import SwiftUI

struct DropSurface: View {
    let isTargeted: Bool
    let connected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(isTargeted ? 0.70 : (isHovered ? 0.48 : 0.30)),
                        style: StrokeStyle(
                            lineWidth: isTargeted ? 1.5 : 1,
                            lineCap: .round,
                            dash: [6, 7]
                        )
                    )

                VStack(spacing: 10) {
                    Image(systemName: connected ? "arrow.up.right" : "dot.radiowaves.left.and.right")
                        .font(.system(size: 27, weight: .light))
                        .foregroundStyle(.primary.opacity(isTargeted ? 0.78 : 0.42))
                        .frame(width: 62, height: 54)

                    if isHovered || isTargeted {
                        Text(connected ? "选择文件" : "选择附近的 Mac")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.52))
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!connected)
        .animation(.easeOut(duration: 0.18), value: isTargeted)
        .animation(.easeOut(duration: 0.18), value: isHovered)
        .onHover { isHovered = $0 }
        .help(connected ? "拖入、选择文件，或按 ⌘V" : "先连接附近的 Mac")
    }
}
