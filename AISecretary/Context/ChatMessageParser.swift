import Foundation
import CoreGraphics

enum ChatMessageParser {
    static func confirmedMessage(blocks: [RecognizedBlock], bounds: CGRect,
                                 session: SessionDescriptor?, capturedAt: Date,
                                 sourceBlockIndexes: [Int]) -> ChatMessage? {
        let ordered = WorkContext.normalizedBlocks(blocks)
        let content = ordered.map(\.text).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        let messageDirection = direction(for: bounds)
        return ChatMessage(id: UUID(), sender: sender(direction: messageDirection, session: session,
            nickname: nil, inheritedGroupSender: nil),
            time: MessageField(value: captureTime(capturedAt), confidence: .inferred, source: .captureTime),
            content: content, direction: messageDirection,
            sourceBlockIndexes: sourceBlockIndexes)
    }

    private enum TokenKind {
        case time(String)
        case nickname(String)
        case content(MessageDirection)
    }

    private struct Token {
        let index: Int
        let block: RecognizedBlock
        let kind: TokenKind
    }

    static func parse(blocks: [RecognizedBlock], session: SessionDescriptor?,
                      capturedAt: Date, messageImage: CGImage? = nil,
                      regions: [VisibleMessageClassification] = [],
                      metadataBlocks: [RecognizedBlock] = []) -> [ChatMessage] {
        if regions.contains(where: \.authorizesTextOCR) {
            return parseClassified(blocks: blocks, regions: regions, session: session,
                                   capturedAt: capturedAt, metadataBlocks: metadataBlocks)
        }
        return assemble(classify(ordered(blocks), sessionType: session?.type),
                 session: session, capturedAt: capturedAt,
                 pixels: messageImage.flatMap { GrayPixels(image: $0) })
    }

    private static func parseClassified(blocks: [RecognizedBlock],
                                        regions: [VisibleMessageClassification],
                                        session: SessionDescriptor?, capturedAt: Date,
                                        metadataBlocks: [RecognizedBlock]) -> [ChatMessage] {
        let orderedBlocks = ordered(blocks)
        let sortedRegions = regions.sorted { $0.bounds.maxY > $1.bounds.maxY }
        var visibleTime: String?
        var inheritedSender: String?
        return sortedRegions.enumerated().compactMap { offset, region -> ChatMessage? in
                let upperLimit = offset == 0 ? CGFloat(1) : sortedRegions[offset - 1].bounds.minY
                let nearby = metadataBlocks.filter {
                    $0.bounds.minY >= region.bounds.maxY && $0.bounds.maxY <= upperLimit
                }
                let timeLabel = nearby.first { isTimeLabel($0.text) && $0.bounds.midX >= 0.35 }
                if let timeLabel { visibleTime = timeLabel.text; inheritedSender = nil }
                let nickname = session?.type == .group ? nearby.first {
                    !isTimeLabel($0.text) && $0.bounds.midX < 0.45
                        && $0.bounds.minY - region.bounds.maxY <= 0.09
                }?.text : nil
                if let nickname { inheritedSender = nickname }
                guard region.authorizesTextOCR else { return nil }
                let matched = orderedBlocks.filter { region.bounds.contains(
                    CGPoint(x: $0.block.bounds.midX, y: $0.block.bounds.midY)) }
                let content = joinWrappedLines(matched.map(\.block))
                guard !content.isEmpty else { return nil }
                let messageDirection = direction(for: region.bounds)
                return ChatMessage(id: UUID(), sender: sender(direction: messageDirection,
                    session: session, nickname: nickname,
                    inheritedGroupSender: nickname == nil ? inheritedSender : nil),
                    time: visibleTime.map { MessageField(value: $0,
                        confidence: timeLabel == nil ? .inferred : .confirmed,
                        source: timeLabel == nil ? .inherited : .ocr) }
                        ?? MessageField(value: captureTime(capturedAt), confidence: .inferred,
                                        source: .captureTime), content: content,
                    direction: messageDirection, sourceBlockIndexes: matched.map(\.index))
            }
    }

    private static func joinWrappedLines(_ blocks: [RecognizedBlock]) -> String {
        let cleaned = blocks.compactMap { block -> (String, RecognizedBlock)? in
            let value = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : (value, block)
        }
        guard let first = cleaned.first else { return "" }
        var content = first.0
        var previous = first
        for next in cleaned.dropFirst() {
            let gap = previous.1.bounds.minY - next.1.bounds.maxY
            let paragraphEnd = "：:。！？!?；;>》".contains(previous.0.last ?? " ")
                || previous.0.hasPrefix("@") || previous.0.hasPrefix("＠")
                || gap > max(previous.1.bounds.height, next.1.bounds.height) * 1.1
            let listStart = next.0.range(of: #"^(?:[0-9]+[.、]|[一二三四五六七八九十]+[、.]|[@＠•★⭐🌟])"#,
                                       options: .regularExpression) != nil
            let westernWords = previous.0.last?.isASCII == true && previous.0.last?.isLetter == true
                && next.0.first?.isASCII == true && next.0.first?.isLetter == true
            content += paragraphEnd || listStart ? "\n" : westernWords ? " " : ""
            content += next.0
            previous = next
        }
        return content
    }

    private static func classify(_ ordered: [(index: Int, block: RecognizedBlock)],
                                 sessionType: SessionType?) -> [Token] {
        var tokens: [Token] = []
        var nicknameMustBeFollowedByContent = false
        var establishedContentBlock: RecognizedBlock?
        for (offset, item) in ordered.enumerated() {
            let text = item.block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let messageDirection = direction(for: item.block.bounds)
            let continuesContentRun = establishedContentBlock.map {
                shouldMerge($0, item.block, direction: messageDirection)
            } ?? false
            let belongsToContentRun = nicknameMustBeFollowedByContent || continuesContentRun
            let kind: TokenKind
            if isTimeLabel(text),
               (centerBand.contains(item.block.bounds.midX)
                || isRightAlignedTime(item.block, next: ordered.indices.contains(offset + 1)
                    ? ordered[offset + 1].block : nil)),
               !belongsToContentRun,
               !(establishedContentBlock.map { continuesTextColumn($0, item.block) } ?? false),
               !ordered.contains(where: {
                   $0.index != item.index && sharesTextRow($0.block, item.block)
               }) {
                kind = .time(text)
            } else if !belongsToContentRun,
                      sessionType == .group,
                      ordered.indices.contains(offset + 1),
                      isNickname(item.block, above: ordered[offset + 1].block) {
                kind = .nickname(text)
            } else {
                kind = .content(messageDirection)
            }
            tokens.append(Token(index: item.index, block: item.block, kind: kind))
            switch kind {
            case .nickname:
                nicknameMustBeFollowedByContent = true
                establishedContentBlock = nil
            case .content:
                nicknameMustBeFollowedByContent = false
                establishedContentBlock = item.block
            case .time:
                nicknameMustBeFollowedByContent = false
                establishedContentBlock = nil
            }
        }
        return tokens
    }

    private static func isNickname(_ current: RecognizedBlock,
                                   above next: RecognizedBlock) -> Bool {
        let text = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let verticalGap = current.bounds.minY - next.bounds.maxY
        return !text.isEmpty
            && text.count <= nicknameMaximumCharacters
            && current.bounds.width <= nicknameMaximumWidth
            && current.bounds.height <= next.bounds.height * nicknameHeightRatio
            && !text.contains(where: { "：:「」“”\"".contains($0) })
            && direction(for: current.bounds) == .incoming
            && direction(for: next.bounds) == .incoming
            && !isTimeLabel(text)
            && verticalGap >= 0
            && verticalGap <= nicknameToMessageVerticalGap
            && next.bounds.minX - current.bounds.minX >= nicknameMessageLeftEdgeMinimum
            && next.bounds.minX - current.bounds.minX <= nicknameMessageLeftEdgeDelta
    }

    private static func shouldMerge(_ upper: RecognizedBlock, _ lower: RecognizedBlock,
                                    direction: MessageDirection) -> Bool {
        ChatMessageParser.direction(for: upper.bounds) == direction
            && ChatMessageParser.direction(for: lower.bounds) == direction
            && continuesTextColumn(upper, lower)
    }

    private static func sharesTextRow(_ first: RecognizedBlock, _ second: RecognizedBlock) -> Bool {
        let verticalOverlap = min(first.bounds.maxY, second.bounds.maxY)
            - max(first.bounds.minY, second.bounds.minY)
        let shorterHeight = min(first.bounds.height, second.bounds.height)
        return shorterHeight > 0 && verticalOverlap / shorterHeight >= 0.5
    }

    private static func continuesTextColumn(_ upper: RecognizedBlock, _ lower: RecognizedBlock) -> Bool {
        let verticalGap = upper.bounds.minY - lower.bounds.maxY
        let horizontalOverlap = max(0, min(upper.bounds.maxX, lower.bounds.maxX)
            - max(upper.bounds.minX, lower.bounds.minX))
        let narrowerWidth = min(upper.bounds.width, lower.bounds.width)
        return verticalGap >= 0
            && verticalGap <= sameMessageVerticalGap
            && narrowerWidth > 0
            && horizontalOverlap / narrowerWidth >= minimumHorizontalOverlapRatio
    }

    private static func assemble(_ tokens: [Token], session: SessionDescriptor?,
                                 capturedAt: Date, pixels: GrayPixels?) -> [ChatMessage] {
        var visibleTime: String?
        var firstMessageAfterTime = false
        var groupSender: (value: String, block: RecognizedBlock)?
        var pendingNickname: String?
        var messages: [ChatMessage] = []
        var offset = 0

        while offset < tokens.count {
            let token = tokens[offset]
            switch token.kind {
            case let .time(value):
                visibleTime = value
                firstMessageAfterTime = true
                groupSender = nil
                pendingNickname = nil
                offset += 1

            case let .nickname(value):
                pendingNickname = value
                offset += 1

            case let .content(messageDirection):
                var content = token.block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                var sourceBlockIndexes = [token.index]
                var lowerBlock = token.block
                var nextOffset = offset + 1
                while nextOffset < tokens.count,
                      case let .content(nextDirection) = tokens[nextOffset].kind,
                      nextDirection == messageDirection,
                      (shouldMerge(lowerBlock, tokens[nextOffset].block, direction: messageDirection)
                       || (session?.type == .group && pendingNickname != nil
                           && messageDirection == .incoming
                           && pixels.map { sameBubble(lowerBlock, tokens[nextOffset].block, pixels: $0) } == true)) {
                    content += "\n" + tokens[nextOffset].block.text
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    sourceBlockIndexes.append(tokens[nextOffset].index)
                    lowerBlock = tokens[nextOffset].block
                    nextOffset += 1
                }

                let inheritedGroupSender = groupSender.flatMap { context in
                    canInheritGroupSender(from: context.block, to: token.block)
                        ? context.value : nil
                }
                let sender = sender(direction: messageDirection, session: session,
                                    nickname: pendingNickname,
                                    inheritedGroupSender: inheritedGroupSender)
                let time: MessageField
                if let visibleTime {
                    time = MessageField(value: visibleTime,
                                        confidence: firstMessageAfterTime ? .confirmed : .inferred,
                                        source: firstMessageAfterTime ? .ocr : .inherited)
                    firstMessageAfterTime = false
                } else {
                    time = MessageField(value: captureTime(capturedAt),
                                        confidence: .inferred, source: .captureTime)
                }
                messages.append(ChatMessage(id: UUID(), sender: sender, time: time,
                                            content: content, direction: messageDirection,
                                            sourceBlockIndexes: sourceBlockIndexes))
                if session?.type == .group, messageDirection == .incoming,
                   let value = pendingNickname ?? inheritedGroupSender {
                    groupSender = (value: value, block: lowerBlock)
                } else {
                    groupSender = nil
                }
                pendingNickname = nil
                offset = nextOffset
            }
        }
        return messages
    }

    private static func canInheritGroupSender(from upper: RecognizedBlock,
                                              to lower: RecognizedBlock) -> Bool {
        let verticalGap = upper.bounds.minY - lower.bounds.maxY
        return direction(for: upper.bounds) == .incoming
            && direction(for: lower.bounds) == .incoming
            && verticalGap >= 0
            && verticalGap <= groupSenderInheritanceVerticalGap
    }

    private static func sameBubble(_ upper: RecognizedBlock, _ lower: RecognizedBlock,
                                   pixels: GrayPixels) -> Bool {
        let gap = upper.bounds.minY - lower.bounds.maxY
        let overlap = max(0, min(upper.bounds.maxX, lower.bounds.maxX)
            - max(upper.bounds.minX, lower.bounds.minX))
        let narrower = min(upper.bounds.width, lower.bounds.width)
        guard gap >= -0.01, gap <= 0.10, narrower > 0,
              overlap / narrower >= minimumHorizontalOverlapRatio else { return false }
        if gap < 0 { return true }

        let left = min(upper.bounds.minX, lower.bounds.minX)
        let insideX = Int((left - 0.012) * CGFloat(pixels.width))
        let outsideX = Int((left - 0.05) * CGFloat(pixels.width))
        guard outsideX >= 0, insideX < pixels.width else { return false }
        let matchingRows = [CGFloat(0.25), 0.5, 0.75].filter { fraction in
            let y = lower.bounds.maxY + gap * fraction
            let row = Int((1 - y) * CGFloat(pixels.height))
            guard row >= 0, row < pixels.height else { return false }
            return abs(Int(pixels[insideX, row]) - Int(pixels[outsideX, row])) >= 5
        }
        return matchingRows.count >= 2
    }

    private static func sender(direction: MessageDirection, session: SessionDescriptor?,
                               nickname: String?, inheritedGroupSender: String?) -> MessageField {
        switch direction {
        case .outgoing:
            return MessageField(value: "我", confidence: .confirmed, source: .layout)
        case .incoming where session?.type == .group:
            if let nickname {
                return MessageField(value: nickname, confidence: .confirmed, source: .ocr)
            }
            if let inheritedGroupSender {
                return MessageField(value: inheritedGroupSender,
                                    confidence: .inferred, source: .inherited)
            }
            return MessageField(value: "未确定人物", confidence: .inferred, source: .layout)
        case .incoming:
            return MessageField(value: session?.displayName ?? "未确定人物",
                                confidence: .inferred, source: .session)
        case .unknown:
            return MessageField(value: "未确定人物", confidence: .inferred, source: .layout)
        }
    }

    private static func isTimeLabel(_ text: String) -> Bool {
        timePatterns.contains { pattern in
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    private static func direction(for bounds: CGRect) -> MessageDirection {
        let rightMargin = 1 - bounds.maxX
        if bounds.maxX >= 0.78, rightMargin + 0.04 < bounds.minX { return .outgoing }
        if bounds.minX <= 0.25, bounds.minX + 0.04 < rightMargin { return .incoming }
        if bounds.midX >= outgoingMidpoint { return .outgoing }
        if bounds.midX <= incomingMidpoint { return .incoming }
        return .unknown
    }

    private static func isRightAlignedTime(_ current: RecognizedBlock,
                                           next: RecognizedBlock?) -> Bool {
        guard let next else { return false }
        let gap = current.bounds.minY - next.bounds.maxY
        return current.bounds.maxX >= 0.8
            && direction(for: next.bounds) == .outgoing
            && gap >= 0 && gap <= 0.08
    }

    private static func captureTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func ordered(_ blocks: [RecognizedBlock]) -> [(index: Int, block: RecognizedBlock)] {
        WorkContext.normalizedBlocks(blocks).enumerated().map { (index: $0.offset, block: $0.element) }
    }

    private static let centerBand: ClosedRange<CGFloat> = 0.42...0.58
    private static let outgoingMidpoint: CGFloat = 0.55
    private static let incomingMidpoint: CGFloat = 0.45
    private static let nicknameMaximumCharacters = 24
    private static let nicknameMaximumWidth: CGFloat = 0.22
    private static let nicknameHeightRatio: CGFloat = 0.95
    private static let nicknameToMessageVerticalGap: CGFloat = 0.05
    private static let nicknameMessageLeftEdgeMinimum: CGFloat = 0.008
    private static let nicknameMessageLeftEdgeDelta: CGFloat = 0.04
    private static let groupSenderInheritanceVerticalGap: CGFloat = 0.08
    private static let sameMessageVerticalGap: CGFloat = 0.025
    private static let minimumHorizontalOverlapRatio: CGFloat = 0.45
    private static let timePatterns: [NSRegularExpression] = [
        #"^(?:[01]?\d|2[0-3]):[0-5]\d$"#,
        #"^(?:上午|下午)\s*(?:[01]?\d|2[0-3]):[0-5]\d$"#,
        #"^(?:昨天|星期[一二三四五六日天])(?:\s*(?:上午|下午)?\s*(?:[01]?\d|2[0-3]):[0-5]\d)?$"#,
        #"^\d{1,2}(?:月|/)\d{1,2}(?:日)?(?:\s*(?:上午|下午)?\s*(?:[01]?\d|2[0-3]):[0-5]\d)?$"#
    ].map { try! NSRegularExpression(pattern: $0) }
}
