import AppKit
import SwiftUI

struct FloatingPanelSurface: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 17, style: .continuous)
            .fill(BitBunPalette.background)
            .shadow(color: .black.opacity(0.14), radius: 22, y: 9)
    }
}

struct TransferDrawer: View {
    let transfers: [TransferItem]
    let onOpen: (UUID) -> Void
    let onCopy: (UUID) -> Bool
    let onRemove: (UUID) -> Void
    let onRefresh: (UUID) -> Void

    var body: some View {
        Group {
            if transfers.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 3) {
                        ForEach(transfers) { transfer in
                            TransferDrawerRow(
                                transfer: transfer,
                                onOpen: onOpen,
                                onCopy: onCopy,
                                onRemove: onRemove,
                                onRefresh: onRefresh
                            )
                        }
                    }
                }
                .frame(height: listHeight)
            }
        }
        .padding(6)
        .frame(width: 300)
        .background {
            FloatingPanelSurface()
        }
    }

    private var emptyState: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .background(.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            Text("暂无传输")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()
        }
        .padding(.horizontal, 7)
        .frame(height: 44)
    }

    private var listHeight: CGFloat {
        min(CGFloat(transfers.count) * 47, 220)
    }
}

private struct TransferDrawerRow: View {
    let transfer: TransferItem
    let onOpen: (UUID) -> Void
    let onCopy: (UUID) -> Bool
    let onRemove: (UUID) -> Void
    let onRefresh: (UUID) -> Void
    @State private var isHovered = false
    @State private var showsCopyConfirmation = false

    private var canReveal: Bool {
        transfer.state == .completed && transfer.localFileAvailability == .available
    }

    private var isMissing: Bool {
        transfer.state == .completed && transfer.localFileAvailability == .missing
    }

    private var isClipboardText: Bool {
        if case .clipboardText = transfer.content { return true }
        return false
    }

    private var isClipboardImage: Bool {
        transfer.content == .clipboardImage
    }

    private var canCopy: Bool {
        guard transfer.state == .completed else { return false }
        return isClipboardText || (isClipboardImage && canReveal)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if isClipboardText {
                    performCopy()
                } else if canReveal {
                    onOpen(transfer.id)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: transfer.direction == .outgoing ? "arrow.up.right" : "arrow.down.left")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 30, height: 30)
                        .background(.primary.opacity(isHovered ? 0.08 : 0.045))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(transfer.name)
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                        Text(isMissing ? "已移动或删除" : transfer.peerName)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12, weight: .medium))

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)

            trailing
        }
        .padding(.horizontal, 7)
        .frame(height: 44)
        .background(.primary.opacity(isHovered ? 0.055 : 0))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovered in
            if hovered { onRefresh(transfer.id) }
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovered
            }
        }
        .help(helpText)
    }

    private var helpText: String {
        if isClipboardText { return "\(transfer.name)\n复制文字" }
        if isClipboardImage && canReveal { return "\(transfer.name)\n复制图片或在 Finder 中显示" }
        if canReveal { return "\(transfer.name)\n在 Finder 中显示" }
        if isMissing { return "\(transfer.name)\n本机文件已移动或删除" }
        return transfer.name
    }

    @ViewBuilder
    private var trailing: some View {
        switch transfer.state {
        case .transferring:
            TransferProgressRing(progress: transfer.fractionCompleted)
        case .completed:
            if showsCopyConfirmation {
                Text("已复制")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            } else if isHovered && isMissing {
                Button("移除") { onRemove(transfer.id) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(.primary.opacity(0.07))
                    .clipShape(Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if isHovered && isClipboardText {
                Button("复制") { performCopy() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(.primary.opacity(0.07))
                    .clipShape(Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if isHovered && isClipboardImage && canReveal {
                HStack(spacing: 4) {
                    iconAction(symbol: "doc.on.doc", help: "复制图片") { performCopy() }
                    iconAction(symbol: "folder", help: "在 Finder 中显示") {
                        onOpen(transfer.id)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if isHovered && canReveal {
                Button("打开") { onOpen(transfer.id) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(.primary.opacity(0.07))
                    .clipShape(Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if isMissing {
                Image(systemName: "minus.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.green)
                    .frame(width: 18, height: 18)
                    .transition(.opacity)
            }
        case .failed:
            Image(systemName: "exclamationmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: 18, height: 18)
        }
    }

    private func iconAction(
        symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 24, height: 24)
                .background(.primary.opacity(0.07))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func performCopy() {
        guard canCopy, onCopy(transfer.id) else { return }
        withAnimation(.easeOut(duration: 0.12)) {
            showsCopyConfirmation = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            withAnimation(.easeOut(duration: 0.12)) {
                showsCopyConfirmation = false
            }
        }
    }
}

private struct TransferProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(.primary.opacity(0.09), lineWidth: 2)
            Circle()
                .trim(from: 0, to: max(0, min(progress, 1)))
                .stroke(
                    .primary.opacity(0.56),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 17, height: 17)
    }
}
