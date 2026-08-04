import SwiftUI

struct UpdateSheet: View {
    @EnvironmentObject private var updates: UpdateModel
    @State private var isCloseHovered = false

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .frame(width: 356)
        .frame(minHeight: 246)
        .background(BitBunPalette.background)
        .interactiveDismissDisabled(updates.isBusy)
        .onExitCommand {
            if !updates.isBusy { updates.dismiss() }
        }
        .animation(.easeOut(duration: 0.15), value: updates.state)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("更新")
                .font(.system(size: 17, weight: .semibold))

            Text("v\(updates.currentVersion.description)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Button { updates.dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(.primary.opacity(isCloseHovered ? 0.09 : 0))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(updates.isBusy)
            .opacity(updates.isBusy ? 0.25 : 1)
            .onHover { isCloseHovered = $0 }
            .help("关闭")
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var content: some View {
        switch updates.state {
        case .idle:
            StatusView(symbol: "arrow.clockwise", title: "检查更新") {
                Button("检查") { updates.check() }
                    .buttonStyle(UpdateActionButtonStyle())
            }

        case .checking:
            StatusView(symbol: nil, title: "正在检查", isLoading: true) { EmptyView() }

        case .upToDate:
            StatusView(symbol: "checkmark", title: "已是最新版本") {
                EmptyView()
            }

        case let .failed(message, _):
            StatusView(symbol: "exclamationmark", title: message) {
                Button(updates.retryTitle) { updates.retry() }
                    .buttonStyle(UpdateActionButtonStyle())
            }

        case .ready, .downloading, .verified, .validating:
            releaseContent
        }
    }

    private var releaseContent: some View {
        VStack(spacing: 12) {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 3) {
                    ForEach(updates.releases) { release in
                        UpdateReleaseRow(
                            release: release,
                            isSelected: release.id == updates.selectedReleaseID,
                            isInteractive: updates.state == .ready
                        ) {
                            updates.select(release)
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 160)
            .background(.primary.opacity(0.025))
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))

            footer
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var footer: some View {
        switch updates.state {
        case .ready:
            Button {
                updates.downloadSelected()
            } label: {
                Text(downloadButtonTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(UpdateActionButtonStyle(isProminent: true))
            .disabled(updates.selectedRelease == nil)

        case let .downloading(release):
            HStack(spacing: 10) {
                ProgressView(value: updates.downloadProgress)
                    .frame(width: 46)
                Text("正在下载 \(release.version.tagName)")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Button("取消") { updates.cancelDownload() }
                    .buttonStyle(UpdateActionButtonStyle())
            }
            .frame(height: 34)

        case .validating:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在验证")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
            }
            .frame(height: 34)

        case .verified:
            HStack(spacing: 10) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.green)
                Text("下载完成")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Button("打开安装包") { updates.openVerifiedDownload() }
                    .buttonStyle(UpdateActionButtonStyle(isProminent: true))
            }
            .frame(height: 34)

        default:
            EmptyView()
        }
    }

    private var downloadButtonTitle: String {
        guard let release = updates.selectedRelease else { return "选择版本" }
        return "下载 \(release.version.tagName)"
    }
}

private struct StatusView<Action: View>: View {
    let symbol: String?
    let title: String
    let isLoading: Bool
    let action: Action

    init(
        symbol: String?,
        title: String,
        isLoading: Bool = false,
        @ViewBuilder action: () -> Action
    ) {
        self.symbol = symbol
        self.title = title
        self.isLoading = isLoading
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.primary.opacity(0.045))
                if isLoading {
                    ProgressView().controlSize(.small)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .semibold))
                }
            }
            .frame(width: 46, height: 46)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            action
        }
        .frame(maxWidth: .infinity, minHeight: 166)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }
}

private struct UpdateReleaseRow: View {
    let release: AppRelease
    let isSelected: Bool
    let isInteractive: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 30, height: 30)
                    .background(.primary.opacity(isHovered && isInteractive ? 0.08 : 0.045))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(release.version.tagName)
                            .foregroundStyle(.primary)
                        if release.isPrerelease {
                            Text("测试版")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let publishedAt = release.publishedAt {
                        Text(publishedAt.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12, weight: .medium))

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 42, alignment: .trailing)
                } else if isHovered && isInteractive {
                    Text("选择")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(.primary.opacity(0.07))
                        .clipShape(Capsule())
                        .frame(width: 42, alignment: .trailing)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 44)
            .background(.primary.opacity(isHovered && isInteractive ? 0.055 : 0))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
        .onHover { hovered in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovered }
        }
    }
}

private struct UpdateActionButtonStyle: ButtonStyle {
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        UpdateActionButtonBody(
            configuration: configuration,
            isProminent: isProminent
        )
    }
}

private struct UpdateActionButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isProminent: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 13)
            .frame(minHeight: 32)
            .foregroundStyle(isProminent ? Color.white : Color.primary)
            .background(background)
            .clipShape(Capsule())
            .opacity(isEnabled ? 1 : 0.35)
            .onHover { isHovered = $0 }
    }

    private var background: Color {
        if isProminent {
            return Color.accentColor.opacity(
                configuration.isPressed ? 0.76 : (isHovered ? 0.88 : 1)
            )
        }
        return Color.primary.opacity(
            configuration.isPressed ? 0.12 : (isHovered ? 0.09 : 0.065)
        )
    }
}
