import SwiftUI
import TVCore

/// The viewer's custom buttons on the picture's fixed slotted areas. Two modes:
///
/// • Editing (`editing == true`): every slot is visible as a dashed target. Tapping one opens the action list; picking
///   an action binds it to that slot, picking Clear unbinds it. A Done button leaves editing.
/// • Playing: only slots with a bound action show a button. A tap reports the action through `onAction`; the player
///   performs it, since the action needs the player's own session and state.
///
/// Coordinates are fractions of the picture, so a slot stays put when the phone turns. The title bar and seek bar
/// are not slots and are never drawn here. This is touch-only: tvOS has no pointer, so the caller does not mount it
/// there. Buttons use `.plain` so one tap hits one slot (the Form/HStack trap of #6882).
struct PlayerCanvasOverlay: View {
    let editing: Bool
    @Binding var layout: PlayerCanvasLayout
    let onAction: (PlayerCanvasAction) -> Void
    let onDone: () -> Void

    /// The slot whose action list is open, or nil.
    @State private var picking: CanvasSlotSelection?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // In edit mode the whole picture is ours: a transparent catcher under the slots swallows taps in the
                // gaps so they don't reach the picture's double-tap-to-skip gestures. While playing there is no catcher,
                // so taps on the picture still show/hide the controls.
                if editing {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { /* consumed: no picture gesture while editing */ }
                }
                ForEach(PlayerCanvasSlots.all, id: \.id) { slot in
                    let rect = CGRect(x: geo.size.width * slot.x,
                                      y: geo.size.height * slot.y,
                                      width: geo.size.width * slot.width,
                                      height: geo.size.height * slot.height)
                    if editing {
                        editTarget(slot, in: rect)
                    } else if let action = layout.action(in: slot.id) {
                        boundButton(slot, action: action, in: rect)
                    }
                }
            }
            // The whole picture is the coordinate space; slots are placed at absolute points inside it. The empty
            // areas are not a content shape, so taps there pass through to the picture's own gestures: only a bound
            // button (playing) or a target (editing) takes a tap.
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .sheet(item: $picking) { selection in
            PlayerCanvasActionPicker(slot: selection.slot, layout: $layout)
                .presentationDetents([.medium, .large])
        }
        .overlay(alignment: .top) {
            if editing {
                Button(action: onDone) {
                    Label(L10n.text("Done"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .accessibilityIdentifier("player.canvas.done")
            }
        }
    }

    /// A dashed target in edit mode, showing the action already bound (if any). One tap opens its action list.
    @ViewBuilder
    private func editTarget(_ slot: PlayerCanvasSlot, in rect: CGRect) -> some View {
        Button { picking = CanvasSlotSelection(slot: slot.id) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.red.opacity(0.16))
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.red.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                if let action = layout.action(in: slot.id) {
                    Image(systemName: action.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: rect.midX, y: rect.midY)
        .accessibilityLabel("\(L10n.text("Edit Layout")) \(slot.id + 1)")
        .accessibilityIdentifier("player.canvas.slot.\(slot.id)")
    }

    /// A bound control while playing: just its symbol, tinted glass so it reads over both light and dark pictures.
    @ViewBuilder
    private func boundButton(_ slot: PlayerCanvasSlot, action: PlayerCanvasAction, in rect: CGRect) -> some View {
        Button { onAction(action) } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: min(rect.width, 44), height: min(rect.height, 44))
                .background(.ultraThinMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: rect.midX, y: rect.midY)
        .accessibilityLabel(L10n.text(action.labelKey))
        .accessibilityIdentifier("player.canvas.action.\(slot.id)")
    }
}

/// A sheet item carrying the slot being edited (sheet items must be Identifiable).
private struct CanvasSlotSelection: Identifiable {
    let slot: Int
    var id: Int { slot }
}

/// The action list for one slot. Every case is offered; Clear removes whatever was bound. Existing L10n keys only.
private struct PlayerCanvasActionPicker: View {
    let slot: Int
    @Binding var layout: PlayerCanvasLayout
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(PlayerCanvasAction.allCases, id: \.self) { action in
                        Button {
                            layout.set(action, in: slot)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: action.symbol)
                                    .frame(width: 26)
                                Text(L10n.text(action.labelKey))
                                Spacer()
                                if layout.action(in: slot) == action {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if layout.action(in: slot) != nil {
                    Section {
                        Button(role: .destructive) {
                            layout.set(nil, in: slot)
                            dismiss()
                        } label: {
                            Label(L10n.text("Clear"), systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("\(L10n.text("Edit Layout")) \(slot + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }
                }
            }
        }
    }
}
