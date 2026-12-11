import SwiftUI
import NexioDomain

extension SettingKeys {
    static let accessGranted = "access_granted"
}

/// The one password that opens the app the first time. Only its salted SHA-256 is kept here, never the password itself.
/// This is a gate for the first launch, not protection against someone who has the app binary.
enum AccessGate {
    static let length = 12
    private static let salt = "nexio.access.v1:"
    private static let passwordHash = "37e1df530995246870acd9da1b3871b76b0674a24be890937968e28487b68e3c"

    static func accepts(_ password: String) -> Bool {
        guard password.count == length else { return false }
        return Hashing.sha256(Data((salt + password).utf8)) == passwordHash
    }
}

/// Asks for the access password on the first launch. After one correct entry the app never asks again.
struct AccessGateView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var password = ""
    @State private var wrong = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image("Logo", bundle: .main).resizable().scaledToFit().frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22)).accessibilityHidden(true)
            Text(Brand.product).font(.title2.bold())
            Text(t("Enter the 12-character access password to open the app for the first time.",
                   "Введите пароль доступа из 12 символов, чтобы открыть приложение в первый раз.",
                   "Ilovani birinchi marta ochish uchun 12 belgili kirish parolini kiriting."))
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            SecureField(t("Access password", "Пароль доступа", "Kirish paroli"), text: $password)
                .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused).submitLabel(.go).onSubmit(submit)
                .padding(12).background(Nexio.backgroundSecondary(scheme), in: RoundedRectangle(cornerRadius: 10))
                .onChange(of: password) { _, new in
                    if new.count > AccessGate.length { password = String(new.prefix(AccessGate.length)) }
                    wrong = false
                }
            Text("\(password.count)/\(AccessGate.length)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if wrong {
                Text(t("Wrong password.", "Неверный пароль.", "Parol noto'g'ri.")).font(.footnote).foregroundStyle(.red)
            }
            Button(t("Continue", "Продолжить", "Davom etish"), action: submit)
                .buttonStyle(.nexioProminent).disabled(password.count != AccessGate.length)
        }
        .padding(28)
        .frame(maxWidth: 420, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .background(Nexio.background(scheme))
        .onAppear { focused = true }
    }

    private func submit() {
        guard password.count == AccessGate.length else { return }
        guard AccessGate.accepts(password) else { wrong = true; password = ""; return }
        Task {
            try? await app.settings.set(SettingKeys.accessGranted, "1")
            app.accessGranted = true
        }
    }
}
