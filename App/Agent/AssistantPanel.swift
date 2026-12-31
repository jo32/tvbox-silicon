import SwiftUI
import TVCore

/// Sizes that differ by platform: the TV is read from across the room, at the app's fixed TV sizes.
enum AssistantMetrics {
    #if os(tvOS)
    static let gutter: CGFloat = 0, spacing: CGFloat = 26, bubbleRadius: CGFloat = 30, bubbleInset: CGFloat = 24
    static let cardWidth: CGFloat = 200, cardSpacing: CGFloat = 40
    static let body = Font.system(size: 29), detail = Font.system(size: 23), code = Font.system(size: 22, design: .monospaced)
    static let table = Font.system(size: 25), tableEm: CGFloat = 25
    #elseif os(macOS)
    static let gutter: CGFloat = 16, spacing: CGFloat = 14, bubbleRadius: CGFloat = 16, bubbleInset: CGFloat = 12
    static let cardWidth: CGFloat = 96, cardSpacing: CGFloat = 12
    static let body = Font.body, detail = Font.callout, code = Font.system(.caption, design: .monospaced)
    static let table = Font.callout, tableEm: CGFloat = 12
    #else
    static let gutter: CGFloat = 16, spacing: CGFloat = 16, bubbleRadius: CGFloat = 20, bubbleInset: CGFloat = 14
    static let cardWidth: CGFloat = 100, cardSpacing: CGFloat = 12
    static let body = Font.body, detail = Font.footnote, code = Font.system(.caption, design: .monospaced)
    static let table = Font.subheadline, tableEm: CGFloat = 15
    #endif

    /// A heading's font: larger for `#`, then `##`, then body-sized and bold.
    static func heading(_ level: Int) -> Font {
        #if os(tvOS)
        .system(size: level == 1 ? 36 : level == 2 ? 32 : 29, weight: .semibold)
        #else
        (level == 1 ? Font.title3 : level == 2 ? Font.headline : Font.body).weight(.semibold)
        #endif
    }
}

/// The chat: the conversation, what the assistant is doing, its questions, and the box to write in. The iPhone's
/// full-height panel, the iPad's and Mac's trailing panel; Apple TV lays the same pieces out as a page
/// (`AssistantTVPage`).
struct AssistantPanel: View {
    @Environment(AssistantController.self) private var assistant
    /// A close button in the header (iPhone, iPad, Mac).
    var closes = true
    #if os(macOS)
    /// The panel's width, so its title in the toolbar can reach across to the panel's leading edge.
    @State private var width: CGFloat = 380
    #endif
    var body: some View {
        @Bindable var assistant = assistant
        VStack(spacing: 0) {
            #if !os(macOS)
            AssistantHeader(closes: closes)
            Divider().opacity(0.5)
            #endif
            AssistantTranscript()
            AssistantComposer()
        }
        .background { Backdrop() }
        #if os(macOS)
        // The chat scrolls up under the toolbar's title and buttons, which have no band behind them.
        .hardToolbarEdge()
        // The Mac's header is the window toolbar over the panel, so it's one line with the window's buttons (a header
        // of its own made a second row under the toolbar, and one moved up into the toolbar's band was blurred by it).
        // The toolbar's sparkles hides while the panel is open (`AssistantEntry`); this close button takes its place.
        .toolbar {
            if assistant.isOpen {
                ToolbarItem(placement: .automatic) {
                    // The toolbar packs items to the trailing edge: the title takes the width the two buttons leave,
                    // so it starts where the panel does, as the header does on iPhone and iPad. A page's search field
                    // (`pageSearchable`) comes before it, over the page.
                    // The item starts at the panel's edge and its words where the chat's do, so a search field before
                    // it stays clear of the panel.
                    Label(L10n.text("Assistant"), systemImage: "sparkles").labelStyle(.titleAndIcon)
                        .font(.headline)
                        .padding(.leading, 12)
                        .frame(width: max(92, width - 112), alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                }
                .withoutGlassCapsule()
                ToolbarItem(placement: .automatic) {
                    AssistantMoreMenu { Image(systemName: "ellipsis") }
                        .menuIndicator(.hidden)
                        .help(L10n.text("More"))
                }
                ToolbarItem(placement: .automatic) {
                    Button { assistant.setOpen(false) } label: { Label(L10n.text("Close Assistant"), systemImage: "xmark") }
                        .keyboardShortcut(.cancelAction)
                        .help(L10n.text("Assistant (⇧⌘A)"))
                }
            }
        }
        .background {
            // ⇧⌘A still closes it while the toolbar's sparkles, which carries the shortcut, is hidden.
            Button("") { assistant.setOpen(false) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #endif
        #if !os(tvOS)
        .sheet(isPresented: $assistant.showsSettings, onDismiss: { assistant.prepare() }) {
            NavigationStack {
                AssistantSettingsView()
                    // Its Model row is a route link: without the routes in this stack, tapping it did nothing (#6498).
                    .routeDestinations()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { assistant.showsSettings = false } }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 560)
            #endif
        }
        .sheet(isPresented: $assistant.showsExport) {
            NavigationStack { AssistantExportView(messages: assistant.messages) }
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 560)
                #endif
        }
        .sheet(isPresented: $assistant.showsServer) {
            NavigationStack {
                AssistantServerView()
                    .routeDestinations()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { assistant.showsServer = false } }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 560)
            #endif
        }
        #endif
    }
}

/// Export Conversation, Clear Conversation, Connect Agents, and Assistant Settings.
private struct AssistantMoreMenu<Icon: View>: View {
    @Environment(AssistantController.self) private var assistant
    @ViewBuilder let icon: () -> Icon
    var body: some View {
        Menu {
            #if !os(tvOS)
            Button { assistant.showsExport = true } label: { Label(L10n.text("Export Conversation"), menuIcon: "square.and.arrow.up") }
                .disabled(!assistant.canExport)
            #endif
            Button(role: .destructive) { assistant.clear() } label: { Label(L10n.text("Clear Conversation"), menuIcon: "trash") }
                .disabled(assistant.messages.isEmpty)
            #if !os(tvOS)
            Button { assistant.showsServer = true } label: { Label(L10n.text("Connect Agents"), menuIcon: "point.3.connected.trianglepath.dotted") }
            #endif
            Button { assistant.showsSettings = true } label: { Label(L10n.text("Assistant Settings"), menuIcon: "gearshape") }
        } label: {
            icon()
        }
        .accessibilityLabel(L10n.text("More"))
    }
}

private struct AssistantHeader: View {
    @Environment(AssistantController.self) private var assistant
    let closes: Bool
    var body: some View {
        HStack(spacing: 10) {
            Label {
                Text(L10n.text("Assistant")).font(.headline)
            } icon: {
                Image(systemName: "sparkles").foregroundStyle(Brand.cyan)
            }
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            AssistantMoreMenu { headerIcon("ellipsis") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .fixedSize()
            if closes {
                Button { assistant.setOpen(false) } label: { headerIcon("xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Close Assistant"))
                    #if os(macOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
            }
        }
        .padding(.horizontal, AssistantMetrics.gutter)
        .padding(.vertical, 10)
    }

    private func headerIcon(_ name: String) -> some View {
        #if os(macOS)
        let size: CGFloat = 28
        #else
        let size: CGFloat = 36
        #endif
        return Image(systemName: name)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .glassSurface(.regular.interactive(), in: Circle())
            .contentShape(Circle())
    }
}

// MARK: Transcript

/// One line of the conversation as it is drawn.
private enum TranscriptItem: Identifiable {
    case user(AgentMessage)
    case text(id: String, String)
    case tool(AgentToolCall, result: String?, cards: [AgentCard], state: AssistantToolRow.State)
    var id: String {
        switch self {
        case .user(let message): "user \(message.id)"
        case .text(let id, _): "text \(id)"
        case .tool(let call, _, _, _): "tool \(call.id)"
        }
    }
}

struct AssistantTranscript: View {
    @Environment(AssistantController.self) private var assistant
    private static let bottom = "assistant.bottom"

    private var items: [TranscriptItem] {
        let messages = assistant.messages
        let results = Dictionary(messages.compactMap { message in message.toolCallID.map { ($0, message.text) } }, uniquingKeysWith: { $1 })
        let cards = Dictionary(messages.compactMap { message in message.toolCallID.map { ($0, message.cards ?? []) } }, uniquingKeysWith: { $1 })
        let running = assistant.runningTool
        let asking = assistant.pendingConfirmation?.call.id
        func state(_ call: AgentToolCall, _ result: String?) -> AssistantToolRow.State {
            if running?.id == call.id { return .running }
            if asking == call.id { return .asking }
            guard let result else { return .done }
            if result.hasPrefix(#"{"declined""#) { return .declined }
            if result.hasPrefix(#"{"error""#) { return .failed }
            return .done
        }
        var items: [TranscriptItem] = []
        for message in messages {
            switch message.role {
            case .user: items.append(.user(message))
            case .assistant:
                if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.append(.text(id: message.id.uuidString, message.text)) }
                for call in message.toolCalls {
                    items.append(.tool(call, result: results[call.id], cards: cards[call.id] ?? [], state: state(call, results[call.id])))
                }
            case .tool: break
            }
        }
        if let running, !items.contains(where: { $0.id == "tool \(running.id)" }) {
            items.append(.tool(running, result: nil, cards: [], state: .running))
        }
        return items
    }

    var body: some View {
        if !assistant.isReady {
            AssistantSetupState()
        } else if assistant.messages.isEmpty && assistant.streamingText.isEmpty && !assistant.isRunning {
            AssistantEmptyState()
        } else {
            transcript
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AssistantMetrics.spacing) {
                    ForEach(items) { item in
                        switch item {
                        case .user(let message): AssistantUserBubble(text: message.text)
                        case .text(_, let text): AssistantAnswer(text: text)
                        case .tool(let call, let result, let cards, let state):
                            VStack(alignment: .leading, spacing: AssistantMetrics.spacing * 0.6) {
                                AssistantToolRow(call: call, result: result, state: state)
                                if state == .done, !cards.isEmpty { AssistantCardRow(callID: call.id, cards: cards) }
                            }
                        }
                    }
                    if !assistant.streamingText.isEmpty {
                        AssistantAnswer(text: assistant.streamingText, streaming: true)
                    } else if assistant.isRunning, assistant.runningTool == nil, assistant.pendingConfirmation == nil {
                        AssistantThinking()
                    }
                    if let confirmation = assistant.pendingConfirmation {
                        AssistantConfirmationCard(confirmation: confirmation)
                    }
                    if let failure = assistant.failure {
                        AssistantFailureBanner(failure: failure)
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .padding(.horizontal, AssistantMetrics.gutter)
                .padding(.vertical, AssistantMetrics.spacing)
                #if os(tvOS)
                .glassRowInsets()
                #endif
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
            .onChange(of: assistant.messages.count) { scrollDown(proxy) }
            .onChange(of: assistant.streamingText.count / 40) { scrollDown(proxy, animated: false) }
            .onChange(of: assistant.pendingConfirmation?.id) { scrollDown(proxy) }
            .onChange(of: assistant.failure != nil) { scrollDown(proxy) }
        }
    }

    private func scrollDown(_ proxy: ScrollViewProxy, animated: Bool = true) {
        withAnimation(animated ? .easeOut(duration: 0.25) : nil) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
    }
}

/// The viewer's words, in a bubble at the trailing edge.
private struct AssistantUserBubble: View {
    let text: String
    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(AssistantMetrics.body)
                .foregroundStyle(bubbleText)
                .selectable()
                .padding(.horizontal, AssistantMetrics.bubbleInset).padding(.vertical, AssistantMetrics.bubbleInset * 0.7)
                .background(bubbleFill, in: RoundedRectangle(cornerRadius: AssistantMetrics.bubbleRadius, style: .continuous))
                .tvFocusableMessage()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("You: %@", text))
    }
    private var bubbleFill: Color {
        #if os(tvOS)
        .white.opacity(0.16)
        #else
        systemAccent
        #endif
    }
    private var bubbleText: Color {
        #if os(tvOS)
        .primary
        #else
        .white
        #endif
    }
}

/// The assistant's words, Markdown drawn (`AssistantMarkdown`): paragraphs, headings, lists, quotes, code and tables.
struct AssistantAnswer: View {
    let text: String
    var streaming = false
    var body: some View {
        let blocks = AssistantMarkdown.blocks(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                AssistantBlockView(block: block, cursor: streaming && index == blocks.count - 1)
            }
        }
        .font(AssistantMetrics.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .selectable()
        .tvFocusableMessage()
        .accessibilityElement(children: .combine)
    }
}

private struct AssistantBlockView: View {
    let block: AssistantMarkdown.Block
    let cursor: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        switch block {
        case .paragraph(let text): line(text)
        case .heading(let level, let text): line(text).font(AssistantMetrics.heading(level))
        case .bullet(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                line(text)
            }
            .padding(.leading, indent(depth))
        case .task(let done, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? Brand.cyan : Color.secondary)
                line(text).opacity(done ? 0.6 : 1)
            }
            .padding(.leading, indent(depth))
        case .quote(let blocks):
            // A bar down the side; its blocks drawn like the answer's own, a little quieter.
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Brand.cyan.opacity(0.55)).frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { index, inner in
                        AnyView(AssistantBlockView(block: inner, cursor: cursor && index == blocks.count - 1))
                    }
                }
                .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Rectangle().fill(Color.primary.opacity(0.15)).frame(height: 1).padding(.vertical, 4)
        case .code(let language, let code):
            VStack(alignment: .leading, spacing: 6) {
                if let language { Text(language).font(AssistantMetrics.detail).foregroundStyle(.secondary) }
                Text(code + (cursor ? " ▍" : "")).font(AssistantMetrics.code)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .table(let table):
            AssistantTable(table: table)
        }
    }

    private func indent(_ depth: Int) -> CGFloat { CGFloat(depth) * AssistantMetrics.tableEm * 1.4 }

    @ViewBuilder private func line(_ text: String) -> some View {
        let words = Text(AssistantMarkdown.inline(text))
        if cursor {
            // A soft caret after the last word while the answer arrives; steady with Reduce Motion.
            TimelineView(.periodic(from: .now, by: 0.55)) { context in
                let on = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.55) % 2 == 0
                words + Text(" ▍").foregroundStyle(Brand.cyan.opacity(on ? 0.8 : 0.2))
            }
        } else {
            words
        }
    }
}

/// A Markdown table in an answer: the header in bold, rows parted by hairlines, on a soft plate the size of the table.
/// Up to three columns wrap their words to fit the panel; a wider table keeps its natural width when that fits, and
/// otherwise gives each column a width for its words and scrolls sideways. Apple TV, where nothing scrolls sideways
/// without focus, always wraps.
private struct AssistantTable: View {
    let table: AssistantMarkdown.Table

    var body: some View {
        Group {
            #if os(tvOS)
            grid(widths: nil, natural: false)
            #else
            if table.columns <= 3 {
                grid(widths: nil, natural: false)
            } else {
                ViewThatFits(in: .horizontal) {
                    grid(widths: nil, natural: true)
                    ScrollView(.horizontal, showsIndicators: false) { grid(widths: widths, natural: false) }
                }
            }
            #endif
        }
        .font(AssistantMetrics.table)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func grid(widths: [CGFloat]?, natural: Bool) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(0..<table.columns, id: \.self) { column in
                    cell(table.header[column], column, widths, natural).fontWeight(.semibold).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(0..<table.columns, id: \.self) { column in cell(row[column], column, widths, natural) }
                }
            }
        }
    }

    @ViewBuilder private func cell(_ text: String, _ column: Int, _ widths: [CGFloat]?, _ natural: Bool) -> some View {
        let alignment = table.alignments[column]
        let words = Text(AssistantMarkdown.inline(text))
            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
            .padding(.horizontal, AssistantMetrics.tableEm * 0.65)
            .padding(.vertical, AssistantMetrics.tableEm * 0.45)
        let frameAlignment: Alignment = alignment == .trailing ? .topTrailing : alignment == .center ? .top : .topLeading
        if natural {
            words.fixedSize()
        } else if let widths {
            words.frame(width: widths[column], alignment: frameAlignment)
        } else {
            words.gridColumnAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
        }
    }

    /// Each column's width for the sideways-scrolling table: its longest cell, estimated from its characters (wide
    /// scripts and emoji a whole em, others about half), held between a narrow column and a third of a phone.
    private var widths: [CGFloat] {
        let em = AssistantMetrics.tableEm
        return (0..<table.columns).map { column in
            let cells = [table.header[column]] + table.rows.map { $0[column] }
            let longest = cells.map { text in
                text.unicodeScalars.reduce(CGFloat(0)) { width, scalar in
                    width + (scalar.properties.isEmojiPresentation || scalar.value >= 0x1100 ? em : em * 0.56)
                }
            }.max() ?? 0
            return min(max(longest + em * 1.3, em * 4), em * 15)
        }
    }
}

/// Three dots while the model thinks, before any words.
private struct AssistantThinking: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Circle().fill(Color.secondary).frame(width: 7, height: 7)
                        .opacity(reduceMotion || index == step ? 0.9 : 0.3)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Thinking…"))
    }
}

/// A tool the assistant used: a line saying what it did, opening to the call's arguments and result.
struct AssistantToolRow: View {
    /// Running now; waiting for the viewer's answer on the card below; refused by the viewer; failed; or done.
    enum State { case running, asking, declined, failed, done }
    let call: AgentToolCall
    let result: String?
    let state: State
    @SwiftUI.State private var expanded = false
    private var running: Bool { state == .running }
    private var line: String {
        let activity = AssistantActivity(call)
        switch state {
        case .running, .asking: return activity.running
        case .declined: return L10n.text("Not allowed: %@", activity.running.trimmingCharacters(in: CharacterSet(charactersIn: "…")))
        case .failed, .done: return activity.done
        }
    }
    private var symbol: String {
        switch state {
        case .asking: "hand.raised"
        case .declined: "hand.raised.slash"
        case .failed: "exclamationmark.triangle"
        case .running, .done: AssistantActivity(call).symbol
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 8) {
                    Group {
                        if running { ProgressView().appControlSize(.mini) } else { Image(systemName: symbol) }
                    }
                    .frame(width: 18)
                    Text(line).lineLimit(2).multilineTextAlignment(.leading)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
                .font(AssistantMetrics.detail)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .glassRow()
            .accessibilityLabel(line)
            .accessibilityHint(L10n.text(expanded ? "Hides the details" : "Shows the details"))
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    detail(L10n.text("Request"), AssistantActivity.pretty(call.arguments))
                    if let result { detail(L10n.text("Result"), AssistantActivity.pretty(result)) }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .transition(.opacity)
            }
        }
    }

    private func detail(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(AssistantMetrics.detail.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(AssistantMetrics.code).lineLimit(40).selectable()
        }
    }
}

/// What a tool found (search results, history, favorites), as cards in a row under its line; tapping one plays or
/// opens it.
private struct AssistantCardRow: View {
    let callID: String
    let cards: [AgentCard]
    @Environment(AssistantController.self) private var assistant
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            strip
            if let problem = assistant.cardProblem, problem.key.hasPrefix(callID + "/") {
                Label(problem.message, systemImage: "exclamationmark.triangle")
                    .font(AssistantMetrics.detail).foregroundStyle(.secondary)
            }
        }
    }

    /// The row runs to the panel's edges, and its first cover lines up with the words above.
    @ViewBuilder private var strip: some View {
        #if os(tvOS)
        ScrollView(.horizontal) { covers }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, AssistantMetrics.gutter, for: .scrollContent)
            .scrollClipDisabled()
            .padding(.horizontal, -AssistantMetrics.gutter)
        #else
        // A mouse wheel can't scroll sideways: on the Mac the strip can also be dragged, and has arrows at its ends
        // (centred on the covers) while there is more to see.
        ScrollStrip(overlayArrows: true, arrowCenter: AssistantMetrics.cardSpacing / 2 + AssistantMetrics.cardWidth * 3 / 4) {
            covers.padding(.horizontal, AssistantMetrics.gutter)
        }
        .padding(.horizontal, -AssistantMetrics.gutter)
        // The strip's content is as wide as all the cards; it must not set a minimum or maximum width for the panel.
        .frame(minWidth: 0, maxWidth: .infinity)
        #endif
    }

    private var covers: some View {
        LazyHStack(alignment: .top, spacing: AssistantMetrics.cardSpacing) {
            ForEach(cards) { card in AssistantVideoCard(card: card, key: callID + "/" + card.id) }
        }
        .padding(.vertical, AssistantMetrics.cardSpacing / 2)
    }
}

/// One result: its cover, name and source (or episode), as on Global Search. Tapping plays or opens it; a title in
/// progress shows how much was watched.
private struct AssistantVideoCard: View {
    let card: AgentCard
    let key: String
    @Environment(AssistantController.self) private var assistant
    /// On the Mac the cover under the pointer gets the mouse-up that ends a drag of the row, which must not play it.
    @Environment(\.stripDrag) private var drag
    private var starting: Bool { assistant.startingCard == key }
    var body: some View {
        Button {
            guard drag?.active != true else { return }
            #if os(macOS)
            assistant.open(card, key: key, closing: false)
            #else
            assistant.open(card, key: key, closing: true)
            #endif
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                cover
                    .overlay(alignment: .top) {
                        // Over the picture only (not its title), dimmed, with the spinner in its middle. Sized by a
                        // shape rather than by the spinner, which shrank it to a spinner in the picture's corner.
                        if starting {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(.black.opacity(0.45))
                                .aspectRatio(aspect, contentMode: .fit)
                                .overlay { ProgressView().tint(.white) }
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: starting)
                if let subtitle = card.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
                }
            }
            .frame(width: AssistantMetrics.cardWidth, alignment: .leading)
        }
        .cardButton()
        .disabled(assistant.startingCard != nil && !starting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([card.title, card.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }

    private var aspect: CGFloat { card.square == true ? 1 : 2.0 / 3.0 }

    /// A poster as on Global Search; a song's, channel's or setting's square, with its symbol when it has no picture.
    @ViewBuilder private var cover: some View {
        if card.square == true {
            VStack(alignment: .leading, spacing: 10) {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if card.poster == nil, let symbol = card.symbol {
                            Image(systemName: symbol).font(.title2).foregroundStyle(Brand.cyan)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.quaternary)
                        } else {
                            PosterImage(url: card.poster, headers: card.posterHeaders ?? [:], symbol: card.symbol ?? "music.note")
                        }
                    }
                    .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(card.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(1).truncationMode(.tail).cardCaption()
            }
        } else {
            PosterCard(name: card.title, poster: card.poster, headers: card.posterHeaders ?? [:],
                       remarks: card.progress.map { "\(Int(($0 * 100).rounded()))%" } ?? "", symbol: card.symbol ?? "film")
        }
    }
}

/// The assistant wants to change something: what, and the viewer's yes or no.
private struct AssistantConfirmationCard: View {
    @Environment(AssistantController.self) private var assistant
    let confirmation: AgentConfirmation
    private var destructive: Bool { confirmation.effect == .destructive }
    /// A diff (a script's change) shows in monospace; a one-line note ("Now: 1×") is plain words under the question.
    private var diff: String? {
        guard let detail = confirmation.detail, detail.contains("\n") else { return nil }
        return detail
    }
    private var note: String? {
        guard let detail = confirmation.detail, !detail.isEmpty, !detail.contains("\n") else { return nil }
        return detail
    }

    var body: some View {
        #if os(macOS)
        // As a Mac alert: the question, the buttons at the trailing edge at their usual size.
        VStack(alignment: .leading, spacing: 10) {
            question
            if let diff { AssistantDiff(text: diff) }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.text("Don't Allow")) { assistant.confirm(false) }
                    .buttonStyle(.bordered)
                Button(L10n.text("Allow")) { assistant.confirm(true) }
                    .buttonStyle(.borderedProminent)
                    .tint(destructive ? .red : systemAccent)
            }
            .controlSize(.large)
        }
        .padding(12)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        #else
        VStack(alignment: .leading, spacing: 12) {
            question
            if let diff { AssistantDiff(text: diff) }
            HStack(spacing: 10) {
                Button { assistant.confirm(false) } label: { Text(L10n.text("Don't Allow")).frame(maxWidth: .infinity) }
                    .controlButton()
                #if os(tvOS)
                Button { assistant.confirm(true) } label: { Text(L10n.text("Allow")).frame(maxWidth: .infinity) }
                    .controlButton()
                #else
                // Filled like the system's own default button: red when it can't easily be undone.
                Button { assistant.confirm(true) } label: {
                    Text(L10n.text("Allow")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Capsule().fill(destructive ? Color.red : systemAccent))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressFade())
                #endif
            }
            .tvFocusSection()
        }
        .padding(AssistantMetrics.bubbleInset + 2)
        .contentPanel(cornerRadius: AssistantMetrics.bubbleRadius)
        .accessibilityElement(children: .contain)
        #endif
    }

    private var question: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: destructive ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                .foregroundStyle(destructive ? Brand.rose : Brand.amber)
            VStack(alignment: .leading, spacing: 3) {
                Text(confirmation.summary).font(AssistantMetrics.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note).font(AssistantMetrics.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A diff or a value change, in monospace with added lines green and removed lines red.
private struct AssistantDiff: View {
    let text: String
    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(60)
        // Long lines wrap: a sideways scroll hid the end of the change, which is what the viewer is asked about.
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : String(line))
                    .foregroundStyle(color(line))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(fill(line))
            }
        }
        .font(AssistantMetrics.code)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel(text)
    }
    private func color(_ line: Substring) -> Color {
        if line.hasPrefix("@@") { return .secondary }
        return .primary
    }
    private func fill(_ line: Substring) -> Color {
        if line.hasPrefix("+"), !line.hasPrefix("+++") { return .green.opacity(0.16) }
        if line.hasPrefix("-"), !line.hasPrefix("---") { return .red.opacity(0.16) }
        return .clear
    }
}

/// Why the last answer didn't come, and what to do about it.
private struct AssistantFailureBanner: View {
    @Environment(AssistantController.self) private var assistant
    @Environment(\.openURL) private var openURL
    let failure: AgentFailure
    static let usage = URL(string: "https://chatgpt.com/settings/usage")!
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol).foregroundStyle(Brand.amber)
                Text(failure.message).font(AssistantMetrics.detail).fixedSize(horizontal: false, vertical: true)
            }
            if let action {
                Button(action: action.run) { Label(action.title, systemImage: action.symbol) }
                    .controlButton()
                    .appControlSize(.small)
            }
        }
        .padding(AssistantMetrics.bubbleInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: AssistantMetrics.bubbleRadius, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        switch failure.kind {
        case .network: "wifi.exclamationmark"
        case .usageLimit: "gauge.with.dots.needle.100percent"
        case .notSignedIn, .unauthorized: "person.crop.circle.badge.exclamationmark"
        default: "exclamationmark.triangle.fill"
        }
    }

    private var action: (title: String, symbol: String, run: () -> Void)? {
        switch failure.kind {
        case .notSignedIn, .unauthorized:
            return (L10n.text("Sign In Again"), "person.crop.circle", { assistant.showsSettings = true })
        case .usageLimit:
            #if os(tvOS)
            return nil
            #else
            // Only ChatGPT plan limits have a usage page we can link to. API-key providers (GLM, DeepSeek, …) can
            // hit .usageLimit too (insufficient quota / 429) — sending those to chatgpt.com is wrong (#5836). For
            // them, open Assistant Settings so the viewer can check the key and billing instead.
            if case .chatGPT = AgentSettings.connection {
                return (L10n.text("Open Usage Page"), "arrow.up.right", { openURL(Self.usage) })
            }
            return (L10n.text("Assistant Settings"), "gearshape", { assistant.showsSettings = true })
            #endif
        case .unsupported:
            return (L10n.text("Assistant Settings"), "gearshape", { assistant.showsSettings = true })
        case .cancelled:
            return nil
        case .unavailable, .network, .server, .invalidResponse:
            return (L10n.text("Try Again"), "arrow.clockwise", { assistant.retry() })
        }
    }
}

// MARK: Empty and setup states

/// Before the first message: what the assistant can do, and a few things to ask.
struct AssistantEmptyState: View {
    @Environment(AssistantController.self) private var assistant
    static var suggestions: [String] {
        [L10n.text("Find the playback speed setting"), L10n.text("Search 庆余年"), L10n.text("What's playing?"), L10n.text("Fix my Python source")]
    }
    var body: some View {
        ScrollView {
            VStack(spacing: AssistantMetrics.spacing) {
                AssistantBadge()
                VStack(spacing: 6) {
                    Text(L10n.text("How can I help?")).font(titleFont).multilineTextAlignment(.center)
                    Text(L10n.text("Ask me to find a setting, search and play, or fix a source. I change things only after you allow it."))
                        .font(AssistantMetrics.detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AssistantFlow(spacing: 8) {
                    ForEach(Self.suggestions, id: \.self) { suggestion in
                        Button { assistant.send(suggestion) } label: {
                            Text(suggestion).font(AssistantMetrics.detail).lineLimit(2)
                                #if !os(tvOS)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .glassSurface(.regular.interactive(), in: Capsule())
                                #endif
                        }
                        #if os(tvOS)
                        .controlButton()
                        #else
                        .buttonStyle(.plain)
                        #endif
                    }
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, AssistantMetrics.gutter + 8)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
    }
    private var titleFont: Font {
        #if os(tvOS)
        .system(size: 44, weight: .bold)
        #else
        .title2.weight(.bold)
        #endif
    }
}

/// On but not connected: where to set it up.
private struct AssistantSetupState: View {
    @Environment(AssistantController.self) private var assistant
    var body: some View {
        VStack(spacing: AssistantMetrics.spacing) {
            AssistantBadge()
            Text(L10n.text("Set Up the Assistant")).font(.title3.weight(.bold))
            Text(assistant.setupProblem ?? L10n.text("Choose how the assistant connects to a model in Settings › Assistant."))
                .font(AssistantMetrics.detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button { assistant.showsSettings = true } label: { Label(L10n.text("Assistant Settings"), systemImage: "gearshape") }
                .controlButton(prominent: true)
            // Needs no model: the other agent brings its own.
            Button { assistant.showsServer = true } label: { Label(L10n.text("Connect Agents"), systemImage: "point.3.connected.trianglepath.dotted") }
                .controlButton()
        }
        .padding(.horizontal, AssistantMetrics.gutter + 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The assistant's mark: sparkles on a soft circle in the icon's cyan.
struct AssistantBadge: View {
    var size: CGFloat = {
        #if os(tvOS)
        120
        #else
        64
        #endif
    }()
    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(Brand.cyan)
            .frame(width: size, height: size)
            .background(Brand.cyan.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: Composer

struct AssistantComposer: View {
    @Environment(AssistantController.self) private var assistant
    @FocusState private var focused: Bool
    #if os(iOS)
    @State private var dictation = AssistantDictation()
    #endif
    var body: some View {
        @Bindable var assistant = assistant
        let canSend = !assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 6) {
        #if os(iOS)
        if let failure = dictation.failure {
            Text(failure).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("assistant.dictation.failure")
        }
        #endif
        HStack(alignment: .bottom, spacing: 8) {
            field($assistant.draft)
            #if os(iOS)
            // Speak instead of typing (#3932); the words fill the field as they come, to be sent or corrected.
            if !assistant.isRunning {
                Button {
                    dictation.toggle(draft: assistant.draft) { assistant.draft = $0 }
                } label: {
                    microphoneIcon
                }
                .buttonStyle(.plain)
                .disabled(!assistant.isReady)
                .accessibilityLabel(L10n.text(dictation.state == .idle ? "Speak" : "Stop Listening"))
                .accessibilityIdentifier("assistant.dictate")
            }
            #endif
            Button {
                #if os(iOS)
                dictation.stop()
                #endif
                if assistant.isRunning { assistant.stop() } else { assistant.send(); focused = false }
            } label: {
                sendIcon(running: assistant.isRunning, enabled: canSend)
            }
            #if os(tvOS)
            .controlButton()
            #else
            .buttonStyle(.plain)
            #endif
            .disabled(!assistant.isReady || (!assistant.isRunning && !canSend))
            .accessibilityLabel(L10n.text(assistant.isRunning ? "Stop" : "Send"))
            #if os(macOS)
            .keyboardShortcut(assistant.isRunning ? KeyboardShortcut(".", modifiers: .command) : KeyboardShortcut(.return, modifiers: .command))
            #endif
        }
        }
        #if os(iOS)
        .onDisappear { dictation.stop() }
        #endif
        .padding(.horizontal, AssistantMetrics.gutter)
        .padding(.top, 8).padding(.bottom, 10)
    }

    @ViewBuilder private func field(_ text: Binding<String>) -> some View {
        #if os(tvOS)
        // Selecting it opens the system keyboard, where the remote's microphone dictates.
        TextField(L10n.text("Ask the assistant"), text: text)
            .font(AssistantMetrics.body)
            .onSubmit { assistant.send() }
            .disabled(!assistant.isReady)
            .focused($focused)
            // The page opens on the text field. prefersDefaultFocus alone left focus on the first row of the
            // left column (Clear Conversation) when the page came up as a full-screen cover.
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                focused = true
            }
            .onChange(of: assistant.composerFocus) { focused = true }
            .accessibilityIdentifier("assistant.field")
        #else
        TextField(L10n.text("Ask the assistant"), text: text, axis: .vertical)
            .lineLimit(1...6)
            .textFieldStyle(.plain)
            .font(AssistantMetrics.body)
            .focused($focused)
            .onSubmit { assistant.send() }
            .disabled(!assistant.isReady)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .frame(minHeight: 38)
            .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(Color.primary.opacity(0.08))
            }
            .accessibilityIdentifier("assistant.field")
        #endif
    }

    #if os(iOS)
    /// The microphone; while listening, a red waveform that moves.
    private var microphoneIcon: some View {
        let listening = dictation.state != .idle
        return Image(systemName: listening ? "waveform" : "mic.fill")
            .font(.system(size: 16, weight: .semibold))
            .symbolEffect(.variableColor.iterative, isActive: dictation.state == .listening)
            .foregroundStyle(listening ? Color.white : Color.primary)
            .frame(width: 38, height: 38)
            .background(Circle().fill(listening ? Color.red : Color.primary.opacity(0.1)))
            .contentShape(Circle())
            .animation(.smooth(duration: 0.2), value: listening)
    }
    #endif

    @ViewBuilder private func sendIcon(running: Bool, enabled: Bool) -> some View {
        let name = running ? "stop.fill" : "arrow.up"
        #if os(tvOS)
        Image(systemName: name).font(.system(size: 30, weight: .semibold))
        #else
        Image(systemName: name)
            .font(.system(size: running ? 13 : 16, weight: .bold))
            .foregroundStyle(running || enabled ? Color.white : Color.secondary)
            .frame(width: 38, height: 38)
            .background(Circle().fill(running || enabled ? systemAccent : Color.primary.opacity(0.1)))
            .contentShape(Circle())
        #endif
    }
}

// MARK: Pieces

/// Lays its children out in rows, wrapping as text does, centred.
struct AssistantFlow: SwiftUI.Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }
    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty { rows.append(row); row = Row() }
            row.width = row.indices.isEmpty ? min(size.width, width) : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

extension View {
    /// Apple TV: a message takes focus, so the remote can move through the conversation and scroll it.
    @ViewBuilder func tvFocusableMessage() -> some View {
        #if os(tvOS)
        Button {} label: { self.padding(16) }.panelCardButton(cornerRadius: 26).padding(-16)
        #else
        self
        #endif
    }
}

/// A label that fades a little while pressed.
struct PressFade: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}
