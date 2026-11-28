import SwiftUI

struct ChatCalibrationView: View {
    let pending: PendingCalibration
    let onUse: (ChatLayout) -> Void
    let onCancel: () -> Void
    @State private var left: CGFloat
    @State private var headerBottom: CGFloat
    @State private var composerTop: CGFloat

    init(pending: PendingCalibration, onUse: @escaping (ChatLayout) -> Void,
         onCancel: @escaping () -> Void) {
        self.pending = pending
        self.onUse = onUse
        self.onCancel = onCancel
        _left = State(initialValue: pending.suggestedLayout.messageRegion.minX)
        _headerBottom = State(initialValue: pending.suggestedLayout.headerRegion.minY)
        _composerTop = State(initialValue: pending.suggestedLayout.composerRegion.maxY)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("拖动三条边界：排除左侧会话列表和底部输入框。绿色区域用于识别会话名称，蓝色区域用于识别聊天正文。")
                .font(.caption).foregroundStyle(.secondary)
            Image(decorative: pending.image, scale: 1)
                .resizable()
                .aspectRatio(CGFloat(pending.image.width) / CGFloat(pending.image.height), contentMode: .fit)
                .overlay { previewOverlay }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator, lineWidth: 1))
            HStack {
                Button("取消", action: onCancel)
                Spacer()
                Button("使用此区域") { onUse(layout) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!layout.isValid)
            }
        }
    }

    private var layout: ChatLayout {
        ChatLayout(
            headerRegion: CGRect(x: left, y: headerBottom, width: 1 - left, height: 1 - headerBottom),
            messageRegion: CGRect(x: left, y: composerTop, width: 1 - left,
                                  height: headerBottom - composerTop),
            composerRegion: CGRect(x: left, y: 0, width: 1 - left, height: composerTop),
            confidence: 1
        )
    }

    private var previewOverlay: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.42).frame(width: left * width, height: height)
                Color.green.opacity(0.16)
                    .frame(width: (1 - left) * width, height: (1 - headerBottom) * height)
                    .offset(x: left * width)
                Color.blue.opacity(0.13)
                    .frame(width: (1 - left) * width, height: (headerBottom - composerTop) * height)
                    .offset(x: left * width, y: (1 - headerBottom) * height)
                Color.black.opacity(0.30)
                    .frame(width: (1 - left) * width, height: composerTop * height)
                    .offset(x: left * width, y: (1 - composerTop) * height)

                boundary(color: .orange, vertical: true)
                    .position(x: left * width, y: height / 2)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("chat-preview"))
                        .onChanged { left = min(0.65, max(0.15, $0.location.x / width)) })
                boundary(color: .green, vertical: false)
                    .position(x: width / 2, y: (1 - headerBottom) * height)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("chat-preview"))
                        .onChanged {
                            headerBottom = min(0.95, max(composerTop + 0.25, 1 - $0.location.y / height))
                        })
                boundary(color: .blue, vertical: false)
                    .position(x: width / 2, y: (1 - composerTop) * height)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("chat-preview"))
                        .onChanged {
                            composerTop = min(headerBottom - 0.25, max(0.08, 1 - $0.location.y / height))
                        })
            }
            .coordinateSpace(name: "chat-preview")
        }
    }

    private func boundary(color: Color, vertical: Bool) -> some View {
        Rectangle().fill(color)
            .frame(width: vertical ? 3 : nil, height: vertical ? nil : 3)
            .frame(width: vertical ? 24 : nil, height: vertical ? nil : 24)
            .contentShape(Rectangle())
    }
}
