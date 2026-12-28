import SwiftUI
import StrandDesign
import ZeppProtocol

// MARK: - Helio Strap key setup
//
// The Amazfit Helio Strap hands its history only to an app that knows its 16-byte key. Zepp's servers
// create that key when the strap is paired, so it has to be fetched once (or pasted). This sheet is the
// only place in NOOP that starts a request to Zepp, and only on the user's tap: the sign-in fetches the
// key, no health data is sent, and strap syncing never comes through here. The password lives in `@State`
// until the request returns; it is never stored or logged. The key goes to the Keychain (`HelioKeyStore`).

/// Set or change the key of one Helio Strap: sign in to Zepp once, or paste the key.
struct HelioKeySheet: View {
    @EnvironmentObject var model: AppModel
    let deviceId: String
    let onDone: () -> Void

    @State private var email = ""
    @State private var password = ""
    @State private var keyDraft = ""
    @State private var lookup: Task<Void, Never>?
    @State private var errorText: String?
    /// Filled only when the account does not name exactly one Helio Strap, so the user has to choose.
    @State private var candidates: [ZeppAccountDevice] = []

    private static let guideURL = URL(string: "https://gadgetbridge.org/basics/pairing/huami-xiaomi-server/")!

    init(deviceId: String, onDone: @escaping () -> Void) {
        self.deviceId = deviceId
        self.onDone = onDone
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionSpacing) {
                intro
                if let errorText { errorNote(errorText) }
                if candidates.isEmpty { signInCard } else { pickCard }
                pasteCard
                keepKeyNote
                NoopButton("Later", kind: .tertiary, fullWidth: true, action: onDone)
            }
            .padding(NoopMetrics.space5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(StrandPalette.surfaceBase)
        .onDisappear { lookup?.cancel(); password = "" }
        #if os(macOS)
        .frame(width: 480, height: 640)
        #endif
    }

    // MARK: Pieces

    private var intro: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            Text("Set up your strap key")
                .font(StrandFont.title2)
                .foregroundStyle(StrandPalette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            note("Your Helio Strap shares its history only with an app that knows its key. Zepp created that key when you paired the strap. NOOP needs it once and keeps it only in this device's keychain.")
        }
    }

    private var signInCard: some View {
        StrandCard(padding: 18) {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                cardTitle("Get the key from Zepp")
                note("Works only if you sign in to Zepp with an email and password. A Zepp account made with Google or Apple can't sign in here; paste the key below instead.")
                emailField
                passwordField
                NoopButton(lookup == nil ? "Sign in and get the key" : "Getting the key…",
                           systemImage: "key.horizontal", kind: .primary, fullWidth: true) { signIn() }
                    .disabled(lookup != nil || trimmedEmail.isEmpty || password.isEmpty)
                note("Your email and password go once, directly to Zepp's servers, only to fetch the key. No health data is sent and NOOP doesn't save your password. Signing in can sign the Zepp app out.")
            }
        }
    }

    private var emailField: some View {
        TextField("Zepp email", text: $email)
            .modifier(KeyFieldStyle())
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            .textContentType(.username)
            #endif
            .accessibilityLabel("Zepp email")
    }

    private var passwordField: some View {
        SecureField("Zepp password", text: $password)
            .modifier(KeyFieldStyle())
            #if os(iOS)
            .textContentType(.password)
            #endif
            .accessibilityLabel("Zepp password")
    }

    /// Shown when the account lists several Helio Straps, or none that Zepp marks as one.
    private var pickCard: some View {
        StrandCard(padding: 18) {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                cardTitle("Which one is your strap?")
                note("Your Zepp account has no single Helio Strap. Pick the one you are setting up. The strap refuses a wrong key, and you can change it later.")
                ForEach(candidates, id: \.macAddress) { device in
                    Button { save(device.authKeyHex) } label: { candidateRow(device) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func candidateRow(_ device: ZeppAccountDevice) -> some View {
        HStack(spacing: NoopMetrics.space3) {
            VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                (device.isHelioStrap ? Text(verbatim: ZeppDeviceModel.helioStrap.rawValue) : Text("Other Amazfit device"))
                    .font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary)
                Text("Address ending \(device.macSuffix)")
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(NoopMetrics.space3)
        .background(StrandPalette.surfaceInset,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var pasteCard: some View {
        StrandCard(padding: 18) {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                cardTitle("I already have the key")
                TextField("0123456789abcdef0123456789abcdef", text: $keyDraft)
                    .modifier(KeyFieldStyle(monospaced: true))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .accessibilityLabel("Strap key, 32 hexadecimal characters")
                if !keyDraft.isEmpty && normalizedDraft == nil {
                    Text("That is not a 32-character hex key.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.statusCritical)
                }
                NoopButton("Save key", kind: .secondary, fullWidth: true) {
                    if let key = normalizedDraft { save(key) }
                }
                .disabled(normalizedDraft == nil || lookup != nil)
                Link(destination: Self.guideURL) {
                    Label("How to find the key on a computer", systemImage: "arrow.up.right.square")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.accent)
                }
            }
        }
    }

    private var keepKeyNote: some View {
        HStack(alignment: .top, spacing: NoopMetrics.space2) {
            Image(systemName: "info.circle")
                .foregroundStyle(StrandPalette.textTertiary)
                .accessibilityHidden(true)
            note("Don't unpair the strap in Zepp and don't reset it: that voids the key. If the strap stays busy, turn off Bluetooth for Zepp in iPhone Settings.")
        }
    }

    private func cardTitle(_ text: LocalizedStringKey) -> some View {
        Text(text).font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(StrandFont.footnote)
            .foregroundStyle(StrandPalette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func errorNote(_ text: String) -> some View {
        HStack(alignment: .top, spacing: NoopMetrics.space2) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(StrandPalette.statusCritical)
                .accessibilityHidden(true)
            Text(text)
                .font(StrandFont.footnote)
                .foregroundStyle(StrandPalette.statusCritical)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var normalizedDraft: String? { HelioKeyStore.normalized(keyDraft) }

    @MainActor private func signIn() {
        errorText = nil
        let (user, secret) = (trimmedEmail, password)
        lookup = Task { @MainActor in
            defer { lookup = nil; password = "" }
            do {
                let devices = try await ZeppAccountKeyLookup().devicesWithKeys(email: user, password: secret)
                guard !Task.isCancelled else { return }
                let choices = Self.choices(from: devices)
                if choices.count == 1, choices[0].isHelioStrap {
                    save(choices[0].authKeyHex)
                } else {
                    candidates = choices
                }
            } catch {
                guard !Task.isCancelled else { return }
                errorText = Self.message(for: error)
            }
        }
    }

    @MainActor private func save(_ hex: String) {
        guard HelioKeyStore.save(hex: hex, deviceId: deviceId) else {
            errorText = String(localized: "The key couldn't be saved to the keychain. Try again.")
            return
        }
        keyDraft = ""
        candidates = []
        model.helioKeyChanged(deviceId: deviceId)
        onDone()
    }

    /// The devices the key may come from, one per address. Helio Straps win over anything else, and a
    /// single strap Zepp marks as in use wins over old ones. A lone other device is still returned, but the
    /// caller asks before using it: a watch's key must never go to the strap on its own.
    static func choices(from devices: [ZeppAccountDevice]) -> [ZeppAccountDevice] {
        var unique: [ZeppAccountDevice] = []
        for device in devices where !unique.contains(where: { $0.macAddress == device.macAddress }) {
            unique.append(device)
        }
        let straps = unique.filter(\.isHelioStrap)
        let active = straps.filter(\.isActive)
        if active.count == 1 { return active }
        return straps.isEmpty ? unique : straps
    }

    static func message(for error: Error) -> String {
        switch error as? ZeppAccountError {
        case .credentialsRejected?:
            return String(localized: "Zepp didn't accept that email and password. If you sign in to Zepp with Google or Apple, paste the key instead.")
        case .noKeyOnAccount?:
            return String(localized: "Signed in, but this Zepp account has no device with a key. Pair the strap in the Zepp app first, then try again.")
        case .network?:
            return String(localized: "Couldn't reach Zepp. Check your connection and try again.")
        case .unexpectedResponse?, nil:
            return String(localized: "Zepp sent an answer NOOP doesn't understand. Zepp may have changed its sign-in. Paste the key instead.")
        }
    }
}

/// The inset text-field look shared by the sheet's three fields.
private struct KeyFieldStyle: ViewModifier {
    var monospaced = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(monospaced ? StrandFont.body.monospaced() : StrandFont.body)
            .foregroundStyle(StrandPalette.textPrimary)
            .autocorrectionDisabled(true)
            .padding(NoopMetrics.space3)
            .background(StrandPalette.surfaceInset,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
