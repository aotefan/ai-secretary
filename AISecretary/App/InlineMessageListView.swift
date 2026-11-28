import AppKit
import SwiftUI

enum MessageClipboardWriter {
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general,
                     writeString: (NSPasteboard, String) -> Bool = { $0.setString($1, forType: .string) }) -> Bool {
        var previousItems: [NSPasteboardItem] = []
        for item in pasteboard.pasteboardItems ?? [] {
            let snapshot = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), snapshot.setData(data, forType: type) else {
                    return false
                }
            }
            previousItems.append(snapshot)
        }
        let attemptChangeCount = pasteboard.clearContents()
        guard writeString(pasteboard, text) else {
            if pasteboard.changeCount == attemptChangeCount {
                pasteboard.clearContents()
                pasteboard.writeObjects(previousItems)
            }
            return false
        }
        return true
    }
}

struct InlineMessageEditState {
    struct Selection: Hashable {
        let messageID: UUID
        let field: EditableMessageField
    }

    private(set) var selection: Selection?
    var draft = ""
    private var resultID: Date?

    static func canEdit(_ message: ChatMessage, field: EditableMessageField) -> Bool {
        switch field {
        case .sender, .time: true
        case .content: true
        }
    }

    mutating func begin(message: ChatMessage, field: EditableMessageField) {
        guard Self.canEdit(message, field: field) else { return }
        selection = Selection(messageID: message.id, field: field)
        switch field {
        case .sender: draft = message.sender.value
        case .time: draft = message.time.value
        case .content: draft = message.content
        }
    }

    mutating func submit(commit: (UUID, EditableMessageField, String) -> Void) {
        guard let selection else { return }
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel()
        if !value.isEmpty { commit(selection.messageID, selection.field, value) }
    }

    mutating func loseFocus(commit: (UUID, EditableMessageField, String) -> Void) {
        submit(commit: commit)
    }

    mutating func cancel() {
        selection = nil
        draft = ""
    }

    mutating func reset(for resultID: Date?) {
        guard self.resultID != resultID else { return }
        self.resultID = resultID
        cancel()
    }
}

@MainActor
final class ArchiveConversationProjectionCache {
    private var archived: [ArchivedMessage] = []
    private var session: SessionDescriptor?
    private var cached: ArchiveConversationProjection.Snapshot?

    func snapshot(for archived: [ArchivedMessage], session: SessionDescriptor?) -> ArchiveConversationProjection.Snapshot {
        if let cached, self.archived == archived, self.session == session { return cached }
        let next = ArchiveConversationProjection.snapshot(archived, session: session)
        self.archived = archived
        self.session = session
        cached = next
        return next
    }
}

enum ArchiveConversationProjection {
    final class Snapshot {
        let messages: [ChatMessage]
        let canonical: [UUID: UUID]
        init(messages: [ChatMessage], canonical: [UUID: UUID]) {
            self.messages = messages
            self.canonical = canonical
        }
    }
    private static func collapsed(_ archived: [ArchivedMessage])
        -> (visible: [ArchivedMessage], canonical: [UUID: UUID]) {
        var unique: [ArchivedMessage] = []
        var canonical: [UUID: UUID] = [:]
        let repeated = VisibleMessageSimilarity.repeatedSequences(in: archived)
        for message in archived where message.kind == .textMessage {
            if let earlierID = repeated[message.id] {
                canonical[message.id] = canonical[earlierID] ?? earlierID
            } else if let earlier = unique.suffix(8).first(where: {
                VisibleMessageSimilarity.likelySameCapture($0, message)
            }) {
                canonical[message.id] = earlier.id
            } else {
                canonical[message.id] = message.id
                unique.append(message)
            }
        }
        return (unique, canonical)
    }

    static func canonicalIDs(_ archived: [ArchivedMessage]) -> [UUID: UUID] {
        collapsed(archived).canonical
    }

    static func messages(_ archived: [ArchivedMessage], session: SessionDescriptor? = nil) -> [ChatMessage] {
        snapshot(archived, session: session).messages
    }

    static func snapshot(_ archived: [ArchivedMessage], session: SessionDescriptor?) -> Snapshot {
        let projection = collapsed(archived)
        let messages = projection.visible.map { message in
            let sender = message.senderCorrection.map {
                MessageField(value: $0, confidence: .confirmed, source: .manual)
            } ?? (session?.type == .group && message.senderSource == .session
                ? MessageField(value: "未确定人物", confidence: .inferred, source: .layout)
                : nil)
                ?? MessageField(value: message.senderRaw, confidence: message.senderConfidence,
                              source: message.senderSource)
            let time = message.timeCorrection.map {
                MessageField(value: $0, confidence: .confirmed, source: .manual)
            } ?? MessageField(value: message.timeRaw,
                              confidence: message.timeOCRConfirmed ? .confirmed : .inferred,
                              source: message.timeSource)
            return ChatMessage(id: message.id, sender: sender, time: time,
                               content: message.contentRaw, direction: message.direction,
                               sourceBlockIndexes: [])
        }
        return Snapshot(messages: messages, canonical: projection.canonical)
    }
}

enum UnifiedConversationOrder {
    enum Entry: Equatable { case archived(UUID), current(UUID) }

    static func entries(archived: [UUID], current: [(UUID, Bool)],
                        archiveID: [UUID: UUID]) -> [Entry] {
        let positions = Dictionary(uniqueKeysWithValues: archived.enumerated().map { ($0.element, $0.offset) })
        var result: [Entry] = []
        let firstSavedPosition = current.compactMap { id, isText in
            isText ? archiveID[id].flatMap { positions[$0] } : nil
        }.first
        let nextStart = firstSavedPosition ?? archived.count
        result += archived.prefix(nextStart).map(Entry.archived)
        var next = nextStart
        for (id, isText) in current {
            if isText, let savedID = archiveID[id], let position = positions[savedID] {
                if position >= next {
                    result += archived[next...position].map(Entry.archived)
                    next = position + 1
                }
            } else {
                result.append(.current(id))
            }
        }
        result += archived.dropFirst(next).map(Entry.archived)
        return result
    }

    static func focusID(entries: [Entry], current: [UUID], archiveID: [UUID: UUID]) -> UUID? {
        let displayed = Set(entries.map { entry in
            switch entry { case .archived(let id), .current(let id): id }
        })
        return current.reversed().lazy.compactMap { id in
            if let savedID = archiveID[id], displayed.contains(savedID) { return savedID }
            return displayed.contains(id) ? id : nil
        }.first
    }
}

struct InlineMessageListView: View {
    private struct DisplayRow: Identifiable {
        let id: UUID
        let message: ChatMessage?
        let kind: MessageKind?
        let caption: String?
        let preview: String?
        let archived: Bool
    }
    @ObservedObject var model: CopilotModel
    @ObservedObject var context: ContextManager
    @State private var edit = InlineMessageEditState()
    @State private var editingArchived = false
    @State private var feedback = ""
    @State private var knownArchiveIDs = Set<UUID>()
    @State private var initializedArchiveIDs = false
    @State private var highlightedIDs = Set<UUID>()
    @State private var highlightTask: Task<Void, Never>?
    @State private var viewportTarget: UUID?
    @FocusState private var focusedField: InlineMessageEditState.Selection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accent = Color(red: 0.12, green: 0.48, blue: 0.40)

    init(model: CopilotModel) {
        self.model = model
        self.context = model.context
    }

    var body: some View {
        VStack(spacing: 8) {
            if let update = model.aiUpdate, update.syncID == context.currentPageReport?.syncID,
               let target = update.replyTargetMessageID ?? update.latestDecision.flatMap({ decision in
                   update.decisions.first(where: { $0.value == decision }).flatMap { update.decisionTargetMessageIDs[$0.key] }
               }) {
                Button("查看最新意图与回复") { viewportTarget = target }
                    .font(.system(size: 11, weight: .medium)).buttonStyle(.borderless)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(displayRows) { row in
                        rowView(row).id(row.id)
                    }
                }
                .scrollTargetLayout()
                .padding(8)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: MessageContentHeightKey.self, value: geometry.size.height)
                })
            }
            .scrollPosition(id: $viewportTarget, anchor: .bottom)
            .background(.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            .onPreferenceChange(MessageContentHeightKey.self, perform: model.updateMessageContentHeight)
            .onChange(of: context.viewportRevision, initial: true) { _, _ in
                viewportTarget = currentFocusID
            }

            HStack(spacing: 10) {
                Button("复制文字") {
                    finishEditing()
                    copy(displayRows.compactMap(\.message).map(\.content).joined(separator: "\n"))
                }
                Button("复制 JSON") {
                    finishEditing()
                    do {
                        guard var result = context.result else { return }
                        result.messages = displayRows.compactMap(\.message)
                        result.content = result.messages.map(\.content).joined(separator: "\n")
                        copy(try result.json())
                    } catch { feedback = "JSON 生成失败" }
                }
                Spacer(minLength: 0)
                Text(feedback).foregroundStyle(.secondary).lineLimit(1)
                Button("清除") {
                    finishEditing(cancel: true)
                    context.clear()
                }
                Button("收起") {
                    finishEditing()
                    model.collapseResult()
                }
            }
            .font(.system(size: 10))
            .buttonStyle(.borderless)
            .foregroundStyle(accent)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: context.result?.timestamp, initial: true) { _, resultID in
            let wasEditing = edit.selection != nil
            edit.reset(for: resultID)
            focusedField = nil
            if wasEditing { model.endMessageEditing() }
            feedback = ""
        }
        .onChange(of: context.result?.session?.localSessionID) { _, _ in
            finishEditing(cancel: true)
            highlightedIDs = []
            knownArchiveIDs = Set(context.visibleArchiveMessages.map(\.id))
        }
        .onChange(of: context.visibleArchiveMessages.map(\.id), initial: true) { old, new in
            let added = Set(new).subtracting(knownArchiveIDs)
            knownArchiveIDs = Set(new)
            guard initializedArchiveIDs else {
                initializedArchiveIDs = true
                return
            }
            guard !added.isEmpty else { return }
            highlightTask?.cancel()
            highlightedIDs = added
            highlightTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.3))
                guard !Task.isCancelled else { return }
                if reduceMotion { highlightedIDs = [] }
                else { withAnimation(.easeOut(duration: 0.45)) { highlightedIDs = [] } }
            }
        }
        .onChange(of: focusedField) { previous, current in
            if let previous, previous != current, edit.selection == previous { finishEditing() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification,
                                                        object: model.panel)) { _ in
            finishEditing()
        }
        .onDisappear { finishEditing(); highlightTask?.cancel() }
    }

    private var displayRows: [DisplayRow] {
        let projection = context.archiveProjection
        let archived = projection.messages
        let archivedRows = Dictionary(uniqueKeysWithValues: archived.map { message in
            (message.id, DisplayRow(id: message.id, message: message, kind: nil,
                                    caption: nil, preview: nil, archived: true))
        })
        let current = currentRows
        let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let canonical = projection.canonical
        let archiveIDs = context.currentMessageArchiveIDs.mapValues { canonical[$0] ?? $0 }
        let entries = UnifiedConversationOrder.entries(archived: archived.map(\.id),
            current: current.map { ($0.id, $0.message != nil) },
            archiveID: archiveIDs)
        return entries.compactMap { entry in
            switch entry {
            case .archived(let id): archivedRows[id]
            case .current(let id): currentByID[id]
            }
        }
    }

    private var currentFocusID: UUID? {
        let current = currentRows
        let projection = context.archiveProjection
        let visibleArchiveIDs = projection.messages.map(\.id)
        let canonical = projection.canonical
        let archiveIDs = context.currentMessageArchiveIDs.mapValues { canonical[$0] ?? $0 }
        return UnifiedConversationOrder.focusID(
            entries: UnifiedConversationOrder.entries(
                archived: visibleArchiveIDs,
                current: current.map { ($0.id, $0.message != nil) },
                archiveID: archiveIDs),
            current: current.map(\.id), archiveID: archiveIDs)
    }

    private var currentRows: [DisplayRow] {
        guard let result = context.result else { return [] }
        var used = Set<UUID>()
        var rows: [DisplayRow] = []
        let sorted = result.classifications.sorted { $0.bounds.maxY > $1.bounds.maxY }
        var visibleTime: String?
        var groupSender: String?
        for (offset, region) in sorted.enumerated() {
            let upperLimit = offset == 0 ? CGFloat(1) : sorted[offset - 1].bounds.minY
            let nearby = result.metadataBlocks.filter {
                $0.bounds.minY >= region.bounds.maxY && $0.bounds.maxY <= upperLimit
            }
            if let time = nearby.first(where: { $0.text.contains(":") && $0.bounds.midX >= 0.35 }) {
                visibleTime = time.text
                groupSender = nil
            }
            if result.session?.type == .group,
               let nickname = nearby.first(where: { !$0.text.contains(":") && $0.bounds.midX < 0.45 }) {
                groupSender = nickname.text
            }
            if region.kind == .textMessage {
                if let message = result.messages.first(where: { message in
                    !used.contains(message.id) && message.sourceBlockIndexes.contains { index in
                        result.blocks.indices.contains(index) && region.bounds.contains(
                            CGPoint(x: result.blocks[index].bounds.midX,
                                    y: result.blocks[index].bounds.midY))
                    }
                }) {
                    rows.append(DisplayRow(id: message.id, message: message, kind: nil,
                                           caption: nil, preview: nil, archived: false))
                    used.insert(message.id)
                }
            } else {
                let outgoing = region.bounds.maxX >= 0.78
                    && 1 - region.bounds.maxX + 0.04 < region.bounds.minX
                let sender = outgoing ? "我" : result.session?.type == .group
                    ? (groupSender ?? "未确定人物") : (result.session?.displayName ?? "未确定人物")
                let caption = [sender, visibleTime].compactMap { $0 }.joined(separator: " · ")
                rows.append(DisplayRow(id: region.id, message: nil, kind: region.kind,
                                       caption: caption,
                                       preview: result.cardPreviews.first { $0.regionID == region.id }?.text,
                                       archived: false))
            }
        }
        rows += result.messages.filter { !used.contains($0.id) }
            .map { DisplayRow(id: $0.id, message: $0, kind: nil, caption: nil, preview: nil,
                              archived: false) }
        return rows
    }

    @ViewBuilder private func rowView(_ row: DisplayRow) -> some View {
        if let message = row.message {
            messageRow(message, archived: row.archived)
        } else if let kind = row.kind {
            VStack(alignment: .leading, spacing: 4) {
                if let caption = row.caption {
                    Text(caption).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text("[\(kind.displayLabel)]")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                if let preview = row.preview {
                    Text(preview).font(.system(size: 12))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, 6)
        }
    }

    private func messageRow(_ message: ChatMessage, archived: Bool) -> some View {
        let outgoing = message.direction == .outgoing
        let update = context.currentPageReport?.syncID == model.aiUpdate?.syncID ? model.aiUpdate : nil
        let canonical = context.archiveProjection.canonical
        let displayedTarget: (UUID) -> UUID = { id in
            let archivedID = context.currentMessageArchiveIDs[id] ?? id
            return canonical[archivedID] ?? archivedID
        }
        let decision = update?.decisions.first(where: {
            let target = update?.decisionTargetMessageIDs[$0.key] ?? $0.key
            return displayedTarget(target) == message.id
        })?.value
        let reply = update?.replyTargetMessageID.flatMap { displayedTarget($0) == message.id ? update?.reply : nil }
        return VStack(alignment: outgoing ? .trailing : .leading, spacing: 5) {
            HStack(spacing: 6) {
                metadata(message, field: .sender, archived: archived)
                metadata(message, field: .time, archived: archived)
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            let selection = InlineMessageEditState.Selection(messageID: message.id, field: .content)
            if edit.selection == selection {
                TextField("正文", text: $edit.draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...8)
                    .focused($focusedField, equals: selection)
                    .onSubmit { finishEditing() }
                    .onExitCommand { finishEditing(cancel: true) }
            } else {
                HStack(alignment: .top, spacing: 5) {
                    Text(message.content)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Button {
                        finishEditing()
                        edit.begin(message: message, field: .content)
                        editingArchived = archived
                        model.beginMessageEditing()
                        focusedField = selection
                    } label: { Image(systemName: "pencil") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("修改识别正文")
                }
            }
            if !outgoing, let reply, model.pageGPTEnabled, let request = reply.concreteRequest {
                VStack(alignment: .leading, spacing: 7) {
                    Text("对方具体希望你做什么")
                        .font(.system(size: 12, weight: .semibold))
                    Text(request.summary)
                        .font(.system(size: 14, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if request.status == .explicit || request.status == .inferred {
                        Text("希望得到：\(request.expectedOutcome ?? "尚未明确")")
                        Text("时间要求：\(request.deadline ?? "原话未明确说明")")
                    }
                    Text(request.status == .inferred
                         ? "结合上下文推测 · 需要你核对" : "GPT 根据可见原文提炼 · 需要你核对")
                        .foregroundStyle(.secondary)
                    ForEach(Array(request.evidence.enumerated()), id: \.offset) { _, evidence in
                        Text("依据原话：“\(evidence.quote)”")
                            .foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if !request.missingDetails.isEmpty {
                        Text("待确认：\(request.missingDetails.joined(separator: "；"))")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            if !outgoing, let decision, model.pageJevEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Jev 意图分析", systemImage: "sparkle")
                        .font(.system(size: 12, weight: .semibold))
                    ForEach(Array(JevDecisionPresentation.lines(for: decision).enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: index == 0 ? 13 : 11, weight: index == 0 ? .semibold : .regular))
                            .foregroundStyle(index == 0 ? Color.primary : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("依据：本轮、选中的同会话归档及当前屏此前文字\((context.result?.session.map { model.conversationBackground(for: $0.localSessionID).isEmpty } ?? true) ? "" : "、你填写的背景")。意图是推测，请结合原消息核对。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    if !model.pageGPTEnabled {
                        Text("开启“GPT 诉求与回复”可提炼具体事项和原话依据。")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    if decision.conversation != nil {
                        DisclosureGroup("业务事项补充") {
                            Text(String(format: "业务重要度 %.2f/2 · 业务风险 %.2f/2", decision.importance.score, decision.risk.score))
                        }.font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            if !outgoing, let reply, model.pageGPTEnabled {
                VStack(alignment: .leading, spacing: 10) {
                    Text(reply.displayedCandidates.contains { $0.rankingProbability != nil }
                         ? "回复候选 · Jev 排序" : "回复候选 · 尚未排序")
                        .font(.system(size: 11, weight: .medium))
                    ForEach(reply.displayedCandidates) { candidate in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                if let probability = candidate.rankingProbability {
                                    Text(String(format: "模型偏好 %.0f%%", probability * 100))
                                        .help("仅表示这些候选之间的模型偏好，不是回复成功率")
                                }
                                Spacer(minLength: 0)
                                Button("复制") { copy(candidate.text) }.buttonStyle(.borderless)
                                    .accessibilityLabel("复制候选回复：\(candidate.text)")
                            }.font(.system(size: 10)).foregroundStyle(.secondary)
                            Text(candidate.text).font(.system(size: 12)).textSelection(.enabled)
                            Text(candidate.strategy).font(.system(size: 10)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    }
                    Text("请核对事实和承诺，再自行决定是否发送。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
        .background(highlightedIDs.contains(message.id) ? accent.opacity(0.18)
                    : outgoing ? accent.opacity(0.06) : .clear,
                    in: RoundedRectangle(cornerRadius: 5))
    }

    @ViewBuilder private func metadata(_ message: ChatMessage, field: EditableMessageField,
                                       archived: Bool) -> some View {
        let value = field == .sender ? message.sender : message.time
        let selection = InlineMessageEditState.Selection(messageID: message.id, field: field)
        if edit.selection == selection {
            TextField(field == .sender ? "人物" : "时间", text: $edit.draft)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: selection)
                .onSubmit { finishEditing() }
                .onExitCommand { finishEditing(cancel: true) }
        } else {
            Text(value.value).lineLimit(1).help(value.value)
            if InlineMessageEditState.canEdit(message, field: field) {
                Button {
                    finishEditing()
                    edit.begin(message: message, field: field)
                    editingArchived = archived
                    model.beginMessageEditing()
                    focusedField = selection
                } label: {
                    Image(systemName: value.isUncertain ? "questionmark.circle" : "pencil")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("修改\(field == .sender ? "人物" : "时间")")
                .help(value.isUncertain ? "推断信息，点击可修改" : "点击可修改识别结果")
            }
        }
    }

    private func finishEditing(cancel: Bool = false) {
        guard edit.selection != nil else { return }
        edit.reset(for: context.result?.timestamp)
        if cancel { edit.cancel() }
        else if editingArchived { edit.loseFocus(commit: context.updateArchivedMessage) }
        else { edit.loseFocus(commit: context.updateMessage) }
        focusedField = nil
        model.endMessageEditing()
    }

    private func copy(_ text: String) {
        feedback = MessageClipboardWriter.copy(text) ? "已复制" : "复制失败"
    }

}

private struct MessageContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
