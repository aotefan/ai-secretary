import SwiftUI

struct SessionResolutionView: View {
    let pending: PendingSession
    let onConfirm: (String, SessionType, String?, UUID?) -> Void
    let onCancel: () -> Void
    @State private var name: String
    @State private var type: SessionType
    @State private var externalID = ""
    @State private var selectedID: UUID?

    init(pending: PendingSession,
         onConfirm: @escaping (String, SessionType, String?, UUID?) -> Void,
         onCancel: @escaping () -> Void) {
        self.pending = pending
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _name = State(initialValue: pending.title.displayName)
        _type = State(initialValue: pending.title.type)
        _selectedID = State(initialValue: nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("请确认这次识别属于哪个会话。这里生成的是 AI秘书本地 ID，不是微信内部 ID。")
                .font(.caption).foregroundStyle(.secondary)
            TextField("会话名称", text: $name).textFieldStyle(.roundedBorder)
            Picker("会话类型", selection: $type) {
                Text("群聊").tag(SessionType.group)
                Text("单聊").tag(SessionType.direct)
                Text("暂不确定").tag(SessionType.unknown)
            }
            .pickerStyle(.segmented)

            if !pending.matches.isEmpty {
                Text("同名会话").font(.subheadline.weight(.medium))
                VStack(spacing: 6) {
                    choice(title: "新建本地会话", subtitle: "创建新的本地 ID", id: nil)
                    ForEach(pending.matches, id: \.localSessionID) { record in
                        choice(title: record.displayName,
                               subtitle: "\(record.type.label) · \(record.externalID ?? record.localSessionID.uuidString)",
                               id: record.localSessionID)
                    }
                }
            }

            TextField("外部业务编号（可选，不是微信 ID）", text: $externalID)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("取消", action: onCancel)
                Spacer()
                Button("确认并绑定") {
                    onConfirm(name, type, externalID.isEmpty ? nil : externalID, selectedID)
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func choice(title: String, subtitle: String, id: UUID?) -> some View {
        Button {
            selectedID = id
            if let id, let record = pending.matches.first(where: { $0.localSessionID == id }) {
                type = record.type
                externalID = record.externalID ?? ""
            }
        } label: {
            HStack {
                Image(systemName: selectedID == id ? "checkmark.circle.fill" : "circle")
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
    }
}

private extension SessionType {
    var label: String {
        switch self {
        case .group: return "群聊"
        case .direct: return "单聊"
        case .unknown: return "类型未确认"
        }
    }
}
