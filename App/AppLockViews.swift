import SwiftUI
import TVCore

// MARK: Lock screen (#2978, #3000)

/// What covers the app: the lock screen, a passcode screen the app asked for, or the privacy cover.
struct AppLockOverlay: View {
    @State private var lock = AppLock.shared
    var body: some View {
        if lock.session.isLocked {
            PasscodeScreen(purpose: .unlock).id("lock \(lock.episode)")
        } else if let request = lock.request {
            PasscodeScreen(purpose: .request(request)).id(request.id)
        } else if lock.covered {
            AppLockCover()
        }
    }
}

/// The app switcher's picture while something is locked: the canvas and the app's icon, nothing of the page.
struct AppLockCover: View {
    var body: some View {
        ZStack {
            Backdrop()
            AppMark(size: PasscodeMetrics.mark)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

enum PasscodeMetrics {
    #if os(tvOS)
    static let mark: CGFloat = 132, key: CGFloat = 112, dot: CGFloat = 22, title: CGFloat = 46, note: CGFloat = 28, header: CGFloat = 640
    #elseif os(macOS)
    static let mark: CGFloat = 72, key: CGFloat = 62, dot: CGFloat = 12, title: CGFloat = 22, note: CGFloat = 13, header: CGFloat = 340
    #else
    static let mark: CGFloat = 64, key: CGFloat = 76, dot: CGFloat = 13, title: CGFloat = 22, note: CGFloat = 15, header: CGFloat = 340
    #endif
}

/// Digits on a keypad, as the system's own passcode screens have: tapped, clicked, typed on a keyboard, or picked
/// with the Siri Remote. Checks as soon as the passcode's length is typed.
struct PasscodeScreen: View {
    enum Purpose {
        case unlock
        case request(AppLock.Request)
    }
    enum Stage: Equatable {
        case enter
        case new
        /// The new passcode, typed once.
        case confirm(String)
    }
    private enum Note: Equatable {
        case wrong
        case unavailable
        case mismatch
        case info(String)
    }

    let purpose: Purpose
    @State private var lock = AppLock.shared
    @State private var stage: Stage
    @State private var typed = ""
    @State private var note: Note?
    @State private var checking = false
    @State private var waitUntil: Date?
    @State private var biometry: AppLock.Biometry?
    @State private var triedBiometrics = false
    @State private var shakes = 0
    #if os(tvOS)
    @FocusState private var focusedKey: String?
    #else
    @FocusState private var keyboard: Bool
    #endif

    init(purpose: Purpose) {
        self.purpose = purpose
        if case .request(let request) = purpose, request.kind == .create { _stage = State(initialValue: .new) }
        else { _stage = State(initialValue: .enter) }
    }

    private var request: AppLock.Request? {
        if case .request(let request) = purpose { request } else { nil }
    }

    private var title: String {
        switch stage {
        case .new: return L10n.text("Set a Passcode")
        case .confirm: return L10n.text("Confirm Passcode")
        case .enter:
            if case .confirm(let title)? = request?.kind { return title }
            if let profile = lock.lockedProfileTitle { return L10n.text("“%@” Is Locked", profile) }
            return L10n.text("Yingxia Is Locked")
        }
    }

    /// Under the title: what went wrong, how long to wait, or what to do.
    private var message: (text: String, warning: Bool) {
        if let waitUntil {
            return (L10n.text("Too many wrong tries. Try again at %@.", waitUntil.formatted(date: .omitted, time: .shortened)), true)
        }
        switch note {
        case .wrong: return (L10n.text("Wrong passcode. Try again."), true)
        case .unavailable: return (L10n.text("The passcode can't be read right now. Try again in a moment."), true)
        case .mismatch: return (L10n.text("The passcodes didn't match. Choose one again."), true)
        case .info(let text): return (text, false)
        case nil: break
        }
        switch stage {
        case .new: return (L10n.text("Choose 4 to 6 digits."), false)
        case .confirm: return (L10n.text("Enter the same digits again."), false)
        case .enter:
            if let biometry { return (L10n.text("Enter the passcode, or use %@.", biometry.title), false) }
            return (L10n.text("Enter the passcode."), false)
        }
    }

    /// How many digits make the passcode; nil while choosing one.
    private var expectedLength: Int? {
        switch stage {
        case .enter: lock.settings.passcodeLength ?? AppPasscode.lengths.upperBound
        case .new: nil
        case .confirm(let first): first.count
        }
    }

    private func type(_ digit: Character) {
        guard !checking, waitUntil == nil, typed.count < AppPasscode.lengths.upperBound else { return }
        typed.append(digit)
        if case .info = note {} else { note = nil }
        if let expectedLength, typed.count == expectedLength { submit() }
        else if stage == .new, typed.count == AppPasscode.lengths.upperBound { submit() }
    }

    private func deleteDigit() {
        guard !checking, !typed.isEmpty else { return }
        typed.removeLast()
    }

    private func submit() {
        switch stage {
        case .new:
            guard AppPasscode.isValid(typed) else { return }
            stage = .confirm(typed)
            typed = ""; note = nil
        case .confirm(let first):
            guard typed == first else {
                stage = .new; typed = ""; note = .mismatch; shakes += 1
                return
            }
            checking = true
            Task {
                let saved = await lock.settings.setPasscode(first)
                checking = false
                if saved { complete(true) } else { stage = .new; typed = "" }
            }
        case .enter:
            checking = true
            let code = typed
            Task {
                let result = await lock.settings.check(code)
                checking = false
                typed = ""
                switch result {
                case .accepted: complete(true)
                case .rejected: note = .wrong; shakes += 1; refreshWait()
                case .waiting: refreshWait()
                case .unavailable: note = .unavailable
                }
            }
        }
    }

    private func refreshWait() {
        let wait = lock.settings.remainingWait()
        waitUntil = wait > 0 ? Date.now.addingTimeInterval(wait) : nil
    }

    private func complete(_ result: Bool) {
        switch purpose {
        case .unlock: lock.unlock()
        case .request(let request): lock.finish(request, result)
        }
    }

    private func cancel() {
        if let request { lock.finish(request, false) }
    }

    private func useBiometrics() async {
        let reason = request == nil ? L10n.text("Unlock Yingxia") : title
        if await lock.authenticateWithBiometrics(reason: reason) { complete(true) }
    }

    private func forgot() {
        #if os(tvOS)
        // No Face ID and no device passcode here to prove it's the owner (see the PR's open questions).
        note = .info(L10n.text("To reset the passcode, delete Yingxia from this Apple TV and install it again. That also removes its subscriptions, profiles and settings on this Apple TV."))
        #else
        Task {
            switch await lock.authenticateDeviceOwner() {
            case .success:
                stage = .new; typed = ""; waitUntil = nil; note = nil
            case .failed: break
            case .unavailable:
                note = .info(L10n.text("This device has no passcode of its own to prove it's yours. Deleting Yingxia and installing it again turns its locks off."))
            }
        }
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            // Side by side on a TV, a Mac window and a phone on its side; stacked when taller than wide.
            let wide = proxy.size.width > proxy.size.height * 1.15
            let key = min(PasscodeMetrics.key, max(44, wide ? (proxy.size.height - 80) / 4.9 : (proxy.size.height - 330) / 5.2))
            ZStack {
                Backdrop()
                if wide {
                    HStack(spacing: key * 1.2) {
                        VStack(spacing: key * 0.3) { header; actions }.frame(maxWidth: PasscodeMetrics.header)
                        keypad(key)
                    }
                } else {
                    VStack(spacing: key * 0.32) {
                        header.frame(maxWidth: PasscodeMetrics.header)
                        keypad(key)
                        actions
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea(.keyboard)
        #if os(tvOS)
        .defaultFocus($focusedKey, "5")
        // Menu cancels what the app asked for; on the lock screen it leaves the app as usual.
        .onExitCommand(perform: request == nil ? nil : { cancel() })
        #else
        .focusable()
        .focusEffectDisabled()
        .focused($keyboard)
        .onKeyPress(phases: .down) { press in keyPressed(press) }
        .onAppear { keyboard = true }
        #endif
        #if os(iOS)
        .sensoryFeedback(.error, trigger: shakes)
        #endif
        .task(id: lock.isActive) {
            if biometry == nil { biometry = lock.biometry() }
            if waitUntil == nil { refreshWait() }
            #if DEBUG
            let prefilled = UserDefaults.standard.integer(forKey: "qaPasscodeTyped")
            if prefilled > 0, typed.isEmpty { typed = String(String(repeating: "1", count: prefilled).prefix(5)) }
            #endif
            // Face ID once by itself, when the app is in front; its button asks again.
            guard lock.isActive, stage == .enter, biometry != nil, !triedBiometrics else { return }
            triedBiometrics = true
            await useBiometrics()
        }
        // The keypad comes back when the wait is over: one sleep, no timer.
        .task(id: waitUntil) {
            guard let waitUntil else { return }
            try? await Task.sleep(for: .seconds(max(0, waitUntil.timeIntervalSinceNow)))
            if !Task.isCancelled { self.waitUntil = nil; note = nil }
        }
    }

    #if !os(tvOS)
    /// A Mac's or iPad's keyboard: digits, Delete, Return (to go on with a new passcode) and Escape.
    private func keyPressed(_ press: KeyPress) -> KeyPress.Result {
        if press.characters.count == 1, let character = press.characters.first, character.isASCII, character.isNumber {
            type(character); return .handled
        }
        switch press.key {
        case .delete, .deleteForward: deleteDigit(); return .handled
        case .return: if stage == .new, AppPasscode.isValid(typed) { submit() }; return .handled
        case .escape: cancel(); return .handled
        default: return .ignored
        }
    }
    #endif

    private var header: some View {
        VStack(spacing: PasscodeMetrics.dot * 1.4) {
            AppMark(size: PasscodeMetrics.mark)
            VStack(spacing: PasscodeMetrics.note * 0.5) {
                Text(title).font(.system(size: PasscodeMetrics.title, weight: .semibold)).lineLimit(2)
                let message = message
                Text(message.text).font(.system(size: PasscodeMetrics.note))
                    .foregroundStyle(message.warning ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    // Two lines kept free, so a message coming and going doesn't move the keypad.
                    .frame(minHeight: PasscodeMetrics.note * 2.6, alignment: .top)
            }
            .multilineTextAlignment(.center)
            dots
        }
    }

    private var dots: some View {
        let slots = expectedLength ?? max(AppPasscode.lengths.lowerBound, typed.count)
        return HStack(spacing: PasscodeMetrics.dot * 1.3) {
            ForEach(0..<slots, id: \.self) { index in
                Circle().fill(index < typed.count ? Color.primary : .clear)
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.55), lineWidth: PasscodeMetrics.dot / 9) }
                    .frame(width: PasscodeMetrics.dot, height: PasscodeMetrics.dot)
            }
        }
        .modifier(Shake(travel: CGFloat(shakes)))
        .animation(.linear(duration: 0.4), value: shakes)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("%lld digits entered", typed.count))
    }

    private func keypad(_ size: CGFloat) -> some View {
        VStack(spacing: size * 0.24) {
            ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], id: \.self) { row in
                HStack(spacing: size * 0.32) { ForEach(row, id: \.self) { digitKey($0, size) } }
            }
            HStack(spacing: size * 0.32) {
                if stage == .enter, let biometry {
                    Button { Task { await useBiometrics() } } label: {
                        Image(systemName: biometry.symbol).font(.system(size: size * 0.36))
                    }
                    .buttonStyle(PasscodeKeyStyle(size: size, plain: true))
                    .accessibilityLabel(biometry.title)
                } else {
                    Color.clear.frame(width: size, height: size)
                }
                digitKey("0", size)
                Button { deleteDigit() } label: {
                    Image(systemName: "delete.left").font(.system(size: size * 0.3))
                }
                .buttonStyle(PasscodeKeyStyle(size: size, plain: true))
                .accessibilityLabel(L10n.text("Delete"))
                #if os(tvOS)
                .focused($focusedKey, equals: "delete")
                #endif
            }
        }
        .disabled(waitUntil != nil)
    }

    private func digitKey(_ digit: String, _ size: CGFloat) -> some View {
        Button { type(Character(digit)) } label: {
            Text(digit).font(.system(size: size * 0.42, weight: .regular, design: .rounded)).monospacedDigit()
        }
        .buttonStyle(PasscodeKeyStyle(size: size))
        #if os(tvOS)
        .focused($focusedKey, equals: digit)
        #endif
    }

    /// Continue while choosing a 4- or 5-digit passcode, Forgot Passcode?, and the ways out.
    private var actions: some View {
        HStack(spacing: PasscodeMetrics.note * 1.6) {
            if stage == .new, AppPasscode.isValid(typed), typed.count < AppPasscode.lengths.upperBound {
                actionButton(L10n.text("Continue")) { submit() }
            }
            if stage == .enter, lock.settings.hasPasscode {
                actionButton(L10n.text("Forgot Passcode?")) { forgot() }
            }
            if request == nil, lock.canLeaveForMainProfile {
                actionButton(L10n.text("Open Main Profile")) { lock.leaveForMainProfile() }
            }
            if request != nil {
                actionButton(L10n.text("Cancel")) { cancel() }
            }
        }
        .frame(minHeight: PasscodeMetrics.note * 3)
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            #if os(tvOS)
            .font(.system(size: 26, weight: .medium))
            .controlButton()
            #else
            .font(.system(size: PasscodeMetrics.note + 1, weight: .medium))
            .buttonStyle(.borderless)
            .tint(systemAccent)
            #endif
    }
}

/// A key: a round plate (none for Delete and Face ID), white under the Apple TV's focus.
private struct PasscodeKeyStyle: ButtonStyle {
    let size: CGFloat
    var plain = false
    func makeBody(configuration: Configuration) -> some View { Key(configuration: configuration, size: size, plain: plain) }
    private struct Key: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let plain: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let fill: Color = focused ? .white : configuration.isPressed ? .primary.opacity(0.28) : plain ? .clear : .primary.opacity(0.1)
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.primary)
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .contentShape(Circle())
                .scaleEffect(focused ? 1.12 : 1)
                .opacity(enabled ? 1 : 0.35)
                .animation(.easeOut(duration: 0.12), value: focused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// The dots' shake after a wrong passcode.
private struct Shake: GeometryEffect {
    var travel: CGFloat
    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(travel * .pi * 4), y: 0))
    }
}

// MARK: Settings

/// App Lock's group: in Settings › Privacy on iPhone and iPad, in Settings itself on the Mac and Apple TV.
struct AppLockSettingsSection: View {
    @State private var lock = AppLock.shared
    @State private var biometry: AppLock.Biometry?
    private var settings: AppLockSettings { lock.settings }

    private var footer: String {
        let opening = biometry.map { L10n.text("Opening Yingxia asks for %@ or the app passcode.", $0.title) }
            ?? L10n.text("Opening Yingxia asks for the app passcode.")
        return opening + " " + L10n.text("Picture in Picture and music keep playing while it's locked. Profiles can be locked with the same passcode in Profiles.")
    }

    var body: some View {
        let on = Binding(get: { settings.isAppLockOn }, set: { value in Task { await setAppLock(value) } })
        SettingsGroup(footer: footer) {
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("App Lock"), isOn: on)
            if settings.guardsAnything {
                // Selecting the row moves to the next choice, as the TV's own Settings rows do.
                TVSettingsAction(title: L10n.text("Require Passcode"), value: settings.delay.title) { nextDelay() }
                TVSettingsAction(title: L10n.text("Change Passcode")) { Task { await changePasscode() } }
            }
            #else
            Toggle(isOn: on) {
                FormLabel(symbol: "lock.fill", tint: .blue, title: L10n.text("App Lock"))
            }
            .settingsSwitch()
            .accessibilityIdentifier("settings.appLock")
            .settingsCardRow()
            if settings.guardsAnything {
                SettingsCardDivider()
                Picker(selection: Binding(get: { settings.delay }, set: { settings.delay = $0 })) {
                    ForEach(AppLockDelay.allCases) { Text($0.title).tag($0) }
                } label: {
                    FormLabel(symbol: "timer", tint: .orange, title: L10n.text("Require Passcode"))
                }
                .settingsCardRow()
                SettingsCardDivider()
                SettingsActionRow(symbol: "lock.rotation", title: L10n.text("Change Passcode")) { Task { await changePasscode() } }
                    .settingsCardRow()
            }
            #endif
        }
        .task { biometry = lock.biometry() }
    }

    /// On: a passcode first, if there's none yet. Off: the passcode, Face ID or Touch ID first.
    private func setAppLock(_ on: Bool) async {
        if on {
            if !settings.hasPasscode {
                guard await lock.createPasscode() else { return }
            }
            settings.setAppLock(true)
        } else {
            guard await lock.confirmOwner(L10n.text("Turn Off App Lock")) else { return }
            settings.setAppLock(false)
        }
    }

    private func changePasscode() async {
        guard await lock.confirmOwner(L10n.text("Change Passcode")) else { return }
        _ = await lock.createPasscode()
    }

    #if os(tvOS)
    private func nextDelay() {
        let all = AppLockDelay.allCases
        settings.delay = all[((all.firstIndex(of: settings.delay) ?? 0) + 1) % all.count]
    }
    #endif
}
