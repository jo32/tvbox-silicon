import SwiftUI
import TVCore

/// Writing a comment under a Bilibili video, or answering one, as the signed-in Bilibili account.
@MainActor @Observable final class BilibiliCommentWriter {
    /// The comment answered, and the one whose thread it is in (the same one unless it is a reply).
    struct Target: Equatable { let root: BilibiliAPI.Comment, to: BilibiliAPI.Comment }

    let aid: Int
    /// Who comments are posted as, "" for a name not known; nil when signed out.
    private(set) var sender: String?
    var text: String { didSet { Self.drafts[aid] = text.isEmpty ? nil : text } }
    var target: Target?
    private(set) var sending = false
    var failure: String?
    /// Posted while this list is open: what is read back can leave them out for a while.
    private(set) var posted: [BilibiliAPI.Comment] = []
    private(set) var answers: [Int: [BilibiliAPI.Comment]] = [:]
    private(set) var deleted: Set<Int> = []
    /// Optimistic like state and count overrides keyed by comment id (#11407).
    private var likeOverrides: [Int: (liked: Bool, likes: Int)] = [:]
    private var liking: Set<Int> = []
    /// What this list added to the video's count.
    private(set) var added = 0
    @ObservationIgnored private var me: Int?

    /// A comment half written stays while the app runs: a sheet is easily swiped away.
    private static var drafts: [Int: String] = [:]

    init(aid: Int) { self.aid = aid; text = Self.drafts[aid] ?? "" }

    func readSender() { sender = BilibiliAPI.commenter; me = BilibiliAPI.accountID }
    func isMine(_ comment: BilibiliAPI.Comment) -> Bool { me != nil && comment.mid == me }
    func isLiked(_ comment: BilibiliAPI.Comment) -> Bool { likeOverrides[comment.id]?.liked ?? comment.liked }
    func likes(for comment: BilibiliAPI.Comment) -> Int { likeOverrides[comment.id]?.likes ?? comment.likes }

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var ready: Bool { !trimmed.isEmpty && trimmed.count <= BilibiliAPI.commentLimit && !sending }
    /// Characters left, once it matters.
    var left: Int? { let left = BilibiliAPI.commentLimit - trimmed.count; return left <= 100 ? left : nil }
    var prompt: String {
        if let target { return L10n.text("Reply to %@", target.to.name) }
        guard let sender, !sender.isEmpty else { return L10n.text("Add a Comment") }
        return L10n.text("Comment as %@", sender)
    }

    /// The comment as Bilibili took it; nil when it refused, which `failure` says.
    func send() async -> BilibiliAPI.Comment? {
        guard ready else { return nil }
        sending = true; failure = nil
        defer { sending = false }
        let target = target
        do {
            let comment = try await BilibiliAPI.sendComment(trimmed, aid: aid, root: target?.root, to: target?.to)
            withAnimation(ContinuousMotion.rows) {
                if let target { answers[target.root.id, default: []].append(comment) } else { posted.insert(comment, at: 0) }
                added += 1
                text = ""; self.target = nil
            }
            return comment
        } catch {
            withAnimation(ContinuousMotion.settle) { failure = error.localizedDescription }
            return nil
        }
    }

    func delete(_ comment: BilibiliAPI.Comment) async -> Bool {
        do { try await BilibiliAPI.deleteComment(comment.id, aid: aid) } catch {
            withAnimation(ContinuousMotion.settle) { failure = error.localizedDescription }
            return false
        }
        withAnimation(ContinuousMotion.rows) {
            deleted.insert(comment.id); posted.removeAll { $0.id == comment.id }
            if target?.to.id == comment.id || target?.root.id == comment.id { target = nil }
            added -= 1
        }
        return true
    }

    /// Likes or unlikes a comment with optimistic UI update, rolling back on failure (#11407).
    func toggleLike(_ comment: BilibiliAPI.Comment) async {
        guard !liking.contains(comment.id) else { return }
        liking.insert(comment.id)
        defer { liking.remove(comment.id) }
        let previous = likeOverrides[comment.id]
        let currentLiked = previous?.liked ?? comment.liked
        let currentLikes = previous?.likes ?? comment.likes
        let targetLiked = !currentLiked
        let targetLikes = max(0, currentLikes + (targetLiked ? 1 : -1))
        withAnimation(ContinuousMotion.settle) {
            likeOverrides[comment.id] = (targetLiked, targetLikes)
            failure = nil
        }
        do {
            try await BilibiliAPI.likeComment(comment.id, aid: aid, liked: targetLiked)
        } catch {
            withAnimation(ContinuousMotion.settle) {
                if let previous { likeOverrides[comment.id] = previous } else { likeOverrides.removeValue(forKey: comment.id) }
                failure = error.localizedDescription
            }
        }
    }

    /// The replies to show under a comment: those read, and the viewer's own after them.
    func thread(_ root: BilibiliAPI.Comment, read: [BilibiliAPI.Comment]) -> [BilibiliAPI.Comment] {
        let known = Set(read.map(\.id))
        return (read + (answers[root.id] ?? []).filter { !known.contains($0.id) }).filter { !deleted.contains($0.id) }
    }
}

#if os(tvOS)
/// Apple TV: a screen of its own for writing, with the comment answered above the field.
struct BilibiliTVCommentWriting: View {
    @Bindable var writer: BilibiliCommentWriter
    let done: (BilibiliAPI.Comment) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var writing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text(writer.target == nil ? L10n.text("Add a Comment") : writer.prompt).font(.system(size: 44, weight: .bold)).lineLimit(1)
            if let target = writer.target {
                Text(target.to.text).font(.system(size: 26)).opacity(0.6).lineLimit(3)
            }
            TextField(writer.prompt, text: $writer.text).font(.system(size: 30)).focused($writing)
                // The field turns white under focus.
                .foregroundStyle(writing ? Color.black : Color.white)
                .accessibilityIdentifier("bilibili.comment.field")
            // Send alone: the remote goes straight down to it, and Back leaves.
            HStack(spacing: 24) {
                Button(L10n.text("Send")) { Task { if let comment = await writer.send() { done(comment); dismiss() } } }
                    .buttonStyle(DiscoverTVActionStyle(height: 72, font: 28)).disabled(!writer.ready)
                    .accessibilityIdentifier("bilibili.comment.send")
                if writer.sending { ProgressView() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            // A line kept for it, so nothing moves when it comes.
            Text(writer.failure ?? writer.left.map(String.init) ?? " ").font(.system(size: 24)).opacity(0.7).lineLimit(2, reservesSpace: true)
        }
        .frame(width: 1100, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.black.opacity(0.75).background(.ultraThinMaterial).ignoresSafeArea() }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .defaultFocus($writing, true)
    }
}
#else
/// The bar at the foot of the comments: a field that grows with what is written, and what it answers above it. Signed
/// out, the same bar opens the sign-in.
struct BilibiliCommentBar: View {
    @Bindable var writer: BilibiliCommentWriter
    var focus: FocusState<Bool>.Binding
    let signIn: () -> Void
    let sent: (BilibiliAPI.Comment) -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 23, style: .continuous) }

    var body: some View {
        Group {
            if writer.sender == nil {
                Button(action: signIn) {
                    HStack(spacing: 8) {
                        BilibiliGlyph(size: 18)
                        Text(L10n.text("Sign in to Bilibili to comment")).font(.subheadline.weight(.medium)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).frame(minHeight: 46).contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bilibili.comment.signIn")
            } else {
                writing
            }
        }
        #if os(iOS)
        // Over the list: clear glass let the comments under it read through the prompt.
        .background(.thickMaterial, in: shape)
        #else
        .glassOrFill(.regular, Color(white: 0.2), in: shape)
        #endif
        .overlay { shape.strokeBorder(Color.primary.opacity(0.08)) }
    }

    private var writing: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let target = writer.target {
                HStack(spacing: 8) {
                    Text(L10n.text("Reply to %@", target.to.name)).font(.footnote.weight(.semibold)).lineLimit(1).layoutPriority(1)
                    Text(target.to.text.replacingOccurrences(of: "\n", with: " ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button { withAnimation(ContinuousMotion.settle) { writer.target = nil } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(L10n.text("Cancel"))
                }
                .padding(.leading, 16).padding(.trailing, 7).padding(.top, 6)
                .transition(ContinuousMotion.panelTransition)
            }
            if let failure = writer.failure {
                Text(failure).font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.top, 10)
                    .transition(ContinuousMotion.panelTransition)
                    .accessibilityIdentifier("bilibili.comment.failure")
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(writer.target == nil ? writer.prompt : L10n.text("Add a Comment"), text: $writer.text, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...5).focused(focus)
                    #if os(macOS)
                    .onSubmit(send)
                    #endif
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("bilibili.comment.field")
                if let left = writer.left {
                    Text(left, format: .number).font(.caption).monospacedDigit().foregroundStyle(left < 0 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .frame(height: 46)
                }
                Button(action: send) {
                    ZStack {
                        Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.white).opacity(writer.sending ? 0 : 1)
                        if writer.sending { ProgressView().appControlSize(.small).tint(.white) }
                    }
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(writer.ready || writer.sending ? BilibiliMark.pink : Color.gray.opacity(0.4)))
                    .contentShape(Circle())
                }
                .buttonStyle(.plain).disabled(!writer.ready).padding(.bottom, 6)
                .animation(.easeOut(duration: 0.15), value: writer.ready)
                .accessibilityLabel(L10n.text("Send")).accessibilityIdentifier("bilibili.comment.send")
            }
            .padding(.leading, 16).padding(.trailing, 6)
        }
    }

    private func send() {
        Task { if let comment = await writer.send() { focus.wrappedValue = false; sent(comment) } }
    }
}

/// Under a comment: its likes, answering it, and taking the viewer's own away.
struct BilibiliCommentActions: View {
    let comment: BilibiliAPI.Comment
    var size: CGFloat = 12
    var liked = false
    var likes: Int? = nil
    var like: (() -> Void)? = nil
    let reply: () -> Void
    var delete: (() -> Void)?
    /// Not on Apple TV: one more stop for the remote on every comment.
    private var likeButton: (() -> Void)? {
        #if os(tvOS)
        nil
        #else
        like
        #endif
    }

    var body: some View {
        let count = likes ?? comment.likes
        HStack(spacing: 18) {
            if let like = likeButton {
                Button(action: like) {
                    HStack(spacing: 4) {
                        Image(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        if count > 0 {
                            Text(BilibiliAPI.count(count)).monospacedDigit()
                        }
                    }
                    .foregroundStyle(liked ? AnyShapeStyle(BilibiliMark.pink) : AnyShapeStyle(.secondary))
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.text("Like"))
                .accessibilityValue(count > 0 ? Text(BilibiliAPI.count(count)) : Text(""))
                .accessibilityAddTraits(liked ? .isSelected : [])
                .accessibilityIdentifier("bilibili.comment.like")
            } else if count > 0 {
                Label(BilibiliAPI.count(count), systemImage: liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .monospacedDigit().labelStyle(.titleAndIcon)
            }
            Button(action: reply) { Text(L10n.text("Reply")).fontWeight(.semibold).padding(.vertical, 6).contentShape(Rectangle()) }
                .accessibilityIdentifier("bilibili.comment.reply")
            if let delete {
                Button(action: delete) { Text(L10n.text("Delete")).fontWeight(.semibold).padding(.vertical, 6).contentShape(Rectangle()) }
                    .accessibilityIdentifier("bilibili.comment.delete")
            }
        }
        .buttonStyle(.plain)
        #if os(iOS)
        .font(.caption)
        #else
        .font(.system(size: size))
        #endif
        .foregroundStyle(.secondary)
        .padding(.vertical, -4)
    }
}
#endif
