import SwiftUI
import AuthenticationServices

/// Same three doors as the web sign-in page (auth.html): a one-time code by
/// email (the default), Google, and the older username/password form tucked
/// away for accounts that still have one — plus the web's Sign in / Create
/// account tabs, its "Forgot password?" reset flow, and the same words:
/// "Your taste. Your frequency." / "No ads · No autoplay · Your plays stay
/// yours". Same endpoints as the web: POST /auth/email/start,
/// POST /auth/email/verify, /auth/google, POST /auth/password.
struct LoginView: View {
    @State private var session = Session.shared
    @State private var config: AuthConfig?
    @State private var mode: Mode = .login
    @State private var email = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var googleBusy = false
    @State private var sendingCode = false
    @State private var usePassword = false
    @State private var username = ""
    @State private var password = ""
    @State private var notice: String?
    @State private var showReset = false
    @State private var resetEmail = ""
    @State private var resetCode = ""
    @State private var resetPassword = ""
    @State private var resetCodeSent = false
    @State private var resetting = false
    @FocusState private var focus: Field?

    private enum Mode { case login, signup }
    private enum Field { case email, code, user, pass, resetEmail, resetCode, resetPass }

    private var busy: Bool { session.signingIn || googleBusy || sendingCode || resetting }

    private var purpose: String { mode == .signup ? "signup" : "login" }

    private static func looksLikeEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.firstIndex(of: "@"), at != trimmed.startIndex else { return false }
        let host = trimmed[trimmed.index(after: at)...]
        return host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
    }

    private var emailLooksValid: Bool { Self.looksLikeEmail(email) }
    private var resetEmailLooksValid: Bool { Self.looksLikeEmail(resetEmail) }

    private var codeDigits: String { code.filter(\.isNumber) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 48)

                // The web brand block: TH mark + "THEMIS · personal radio",
                // then "Your taste. Your frequency."
                HStack(spacing: 10) {
                    Text("TH")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(Color.black)
                        .frame(width: 34, height: 34)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    Text("THEMIS · PERSONAL RADIO")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(Theme.dim)
                }
                .padding(.bottom, 18)

                Text("Your taste.\nYour frequency.")
                    .font(.system(size: 34, weight: .semibold))
                    .tracking(-1.5)
                    .lineSpacing(2)
                    .foregroundStyle(Theme.text)
                    .padding(.bottom, 10)
                Text("A private listening room that learns from what you actually play. Sign in once and your library, likes and queue follow you.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.dim)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 24)

                // The web card: glass panel, "account access" tag, tabs.
                VStack(spacing: 0) {
                    Text("ACCOUNT ACCESS")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .tracking(1.6)
                        .foregroundStyle(Theme.dim)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.bottom, 16)

                    if !showReset {
                        modeTabs
                            .padding(.bottom, 20)
                    }

                    if showReset {
                        resetPane
                    } else {
                        Text(mode == .signup ? "Create your account" : "Welcome back")
                            .font(.system(size: 26, weight: .semibold))
                            .tracking(-0.5)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.bottom, 8)
                        Text(mode == .signup
                             ? "Start with a one-time code. You can pick your artists next."
                             : "Sign in with a one-time code. No password to remember.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.dim)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 18)

                        if let notice, !notice.isEmpty {
                            Text(notice)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.dim)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.bottom, 16)
                        }

                        if config?.google == true {
                            googleButton
                                .padding(.bottom, 4)
                            orDivider
                        }

                        if usePassword {
                            passwordForm
                        } else {
                            emailForm
                        }

                        if let error = session.error, !error.isEmpty {
                            Text(error)
                                .font(.system(size: 13))
                                .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.39))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 14)
                        }

                        HStack(spacing: 18) {
                            Button("Forgot password?", action: showResetPane)
                                .disabled(busy)
                            Button(action: toggleMode) {
                                Text(usePassword ? "Use an email code instead" : "Use username & password")
                            }
                            .disabled(busy)
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.dim)
                        .buttonStyle(PlainHit())
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 20)
                    }

                    Text("NO ADS  ·  NO AUTOPLAY  ·  YOUR PLAYS STAY YOURS")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(Theme.dim)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 20)
                }
                .padding(22)
                .liquidGlass(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))

                Spacer(minLength: 32)
            }
            .padding(.horizontal, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .task {
            if config == nil { config = try? await API.shared.authConfig() }
        }
    }

    // MARK: - Tabs (web: Sign in / Create account)

    private var modeTabs: some View {
        HStack(spacing: 4) {
            tabButton("Sign in", selected: mode == .login) { setMode(.login) }
            tabButton("Create account", selected: mode == .signup) { setMode(.signup) }
        }
        .padding(4)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
    }

    private func tabButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Theme.bg : Theme.dim)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(selected ? Theme.accent : Color.clear, in: Capsule())
        }
        .buttonStyle(PlainHit())
        .disabled(busy)
    }

    private func setMode(_ next: Mode) {
        guard next != mode else { return }
        mode = next
        session.error = nil
        notice = nil
        codeSent = false
        code = ""
        usePassword = false
        focus = .email
    }

    // MARK: - "or" divider

    private var orDivider: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Text("OR")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .tracking(1.4)
                .foregroundStyle(Theme.dim)
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .padding(.vertical, 18)
    }

    // MARK: - Email code

    @ViewBuilder
    private var emailForm: some View {
        if codeSent {
            Text("We sent a 6-digit code to \(email.trimmingCharacters(in: .whitespaces)).")
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 16)
                .fixedSize(horizontal: false, vertical: true)

            field("Verification code", text: $code, secure: false, keyboard: .numberPad, contentType: .oneTimeCode)
                .focused($focus, equals: .code)
                .submitLabel(.go)
                .onSubmit(verify)
                .onChange(of: code) { _, newValue in
                    let digits = newValue.filter(\.isNumber).prefix(6)
                    if String(digits) != newValue { code = String(digits) }
                    if digits.count == 6 { verify() }
                }

            primaryButton("Verify", enabled: codeDigits.count == 6, action: verify)

            Text("Codes expire in 10 minutes.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.dim)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 14)

            HStack(spacing: 18) {
                Button("Send a new code", action: sendCode)
                    .disabled(busy)
                Button("Back", action: clearCodeForm)
                    .disabled(busy)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.dim)
            .buttonStyle(PlainHit())
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 12)
        } else {
            field("Email", text: $email, secure: false, keyboard: .emailAddress, contentType: .emailAddress)
                .focused($focus, equals: .email)
                .submitLabel(.send)
                .onSubmit(sendCode)

            primaryButton("Email me a code", enabled: emailLooksValid, action: sendCode)
        }
    }

    private func sendCode() {
        guard emailLooksValid, !busy else { return }
        focus = nil
        notice = nil
        session.error = nil
        sendingCode = true
        Task {
            defer { sendingCode = false }
            do {
                try await API.shared.startEmailCode(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    purpose: purpose)
                codeSent = true
                code = ""
                focus = .code
            } catch {
                session.error = error.localizedDescription
            }
        }
    }

    private func verify() {
        guard !busy, codeDigits.count == 6 else { return }
        focus = nil
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await session.signIn(email: address, code: codeDigits, purpose: purpose) }
    }

    private func clearCodeForm() {
        session.error = nil
        notice = nil
        codeSent = false
        code = ""
        focus = .email
    }

    // MARK: - Forgot password (web: reset pane)

    @ViewBuilder
    private var resetPane: some View {
        Text("Reset your password")
            .font(.system(size: 26, weight: .semibold))
            .tracking(-0.5)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.bottom, 8)
        Text("We’ll email you a code, then you can choose a new password.")
            .font(.system(size: 13.5))
            .foregroundStyle(Theme.dim)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 18)

        if let notice, !notice.isEmpty {
            Text(notice)
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 16)
        }

        if resetCodeSent {
            Text("We sent a 6-digit code to \(resetEmail.trimmingCharacters(in: .whitespaces)).")
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 16)
                .fixedSize(horizontal: false, vertical: true)

            field("Code", text: $resetCode, secure: false, keyboard: .numberPad, contentType: .oneTimeCode)
                .focused($focus, equals: .resetCode)
                .submitLabel(.next)
                .onSubmit { focus = .resetPass }
                .onChange(of: resetCode) { _, newValue in
                    let digits = newValue.filter(\.isNumber).prefix(6)
                    if String(digits) != newValue { resetCode = String(digits) }
                }

            field("New password", text: $resetPassword, secure: true, keyboard: .default, contentType: .newPassword)
                .focused($focus, equals: .resetPass)
                .submitLabel(.go)
                .onSubmit(submitReset)

            primaryButton("Update password",
                          enabled: resetCode.filter(\.isNumber).count == 6 && resetPassword.count >= 8,
                          action: submitReset)
        } else {
            field("Email", text: $resetEmail, secure: false, keyboard: .emailAddress, contentType: .emailAddress)
                .focused($focus, equals: .resetEmail)
                .submitLabel(.send)
                .onSubmit(sendResetCode)

            primaryButton("Email me a reset code", enabled: resetEmailLooksValid, action: sendResetCode)
        }

        if let error = session.error, !error.isEmpty {
            Text(error)
                .font(.system(size: 13))
                .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.39))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 14)
        }

        Button("Back to sign in", action: hideResetPane)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.dim)
            .buttonStyle(PlainHit())
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 20)
            .disabled(busy)
    }

    private func showResetPane() {
        session.error = nil
        notice = nil
        resetEmail = email
        resetCode = ""
        resetPassword = ""
        resetCodeSent = false
        showReset = true
        focus = .resetEmail
    }

    private func hideResetPane() {
        session.error = nil
        notice = nil
        showReset = false
        resetCodeSent = false
        resetCode = ""
        resetPassword = ""
        focus = .email
    }

    private func sendResetCode() {
        guard resetEmailLooksValid, !busy else { return }
        focus = nil
        notice = nil
        session.error = nil
        resetting = true
        Task {
            defer { resetting = false }
            do {
                try await API.shared.startEmailCode(email: resetEmail.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    purpose: "reset")
                resetCodeSent = true
                resetCode = ""
                notice = "If that email has an account, a reset code is on its way."
                focus = .resetCode
            } catch {
                session.error = error.localizedDescription
            }
        }
    }

    private func submitReset() {
        guard !busy,
              resetCode.filter(\.isNumber).count == 6,
              resetPassword.count >= 8 else { return }
        focus = nil
        let address = resetEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await session.resetPassword(email: address,
                                        code: resetCode.filter(\.isNumber),
                                        password: resetPassword)
        }
    }

    // MARK: - Password fallback

    @ViewBuilder
    private var passwordForm: some View {
        field("Username", text: $username, secure: false, keyboard: .default, contentType: .username)
            .focused($focus, equals: .user)
            .submitLabel(.next)
            .onSubmit { focus = .pass }
        field("Password", text: $password, secure: true, keyboard: .default, contentType: .password)
            .focused($focus, equals: .pass)
            .submitLabel(.go)
            .onSubmit(submitPassword)

        primaryButton("Sign in",
                      enabled: !username.isEmpty && !password.isEmpty,
                      action: submitPassword)
    }

    private func submitPassword() {
        guard !username.isEmpty, !password.isEmpty, !busy else { return }
        focus = nil
        Task { await session.signIn(username: username, password: password) }
    }

    private func toggleMode() {
        session.error = nil
        notice = nil
        usePassword.toggle()
        focus = usePassword ? .user : (codeSent ? .code : .email)
    }

    // MARK: - Google

    /// The web's white pill: white fill, black text, Google "G".
    private var googleButton: some View {
        Button(action: startGoogle) {
            HStack(spacing: 11) {
                if googleBusy {
                    EqBars(color: Color.black, height: 12)
                } else {
                    Text("G")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color(red: 66 / 255, green: 133 / 255, blue: 244 / 255))
                }
                Text(googleBusy ? "Opening Google" : "Continue with Google")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.black)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(Color.white, in: Capsule())
        }
        .buttonStyle(PlainHit())
        .disabled(busy)
    }

    private func startGoogle() {
        guard !busy else { return }
        session.error = nil
        notice = nil
        googleBusy = true
        GoogleSignIn.shared.start { result in
            Task { @MainActor in
                googleBusy = false
                switch result {
                case .success(let token):
                    await session.completeGoogle(token: token)
                case .failure(let failure):
                    if !failure.message.isEmpty { notice = failure.message }
                }
            }
        }
    }

    // MARK: - Bits

    private func primaryButton(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Capsule()
                    .fill(Theme.accent)
                if busy {
                    EqBars(color: Theme.bg, height: 12)
                } else {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.bg)
                }
            }
            .frame(height: 50)
        }
        .disabled(!enabled || busy)
        .opacity(enabled ? 1 : 0.5)
        .padding(.top, 20)
    }

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, secure: Bool,
                       keyboard: UIKeyboardType, contentType: UITextContentType) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(Theme.dim)
            Group {
                if secure {
                    SecureField("", text: text)
                } else {
                    TextField("", text: text)
                        .keyboardType(keyboard)
                        .textInputAutocapitalization(keyboard == .emailAddress ? .never : .sentences)
                }
            }
            .textContentType(contentType)
            .autocorrectionDisabled()
            .font(.system(size: 16))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
        }
        .padding(.bottom, 14)
    }
}

/// Opens the server's Google flow in the system auth browser. The server sends
/// the finished session back as `themis://auth?t=…`, which this catches before
/// the app's own URL handling ever sees it.
final class GoogleSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleSignIn()

    struct Failure: Error {
        let message: String
    }

    private var session: ASWebAuthenticationSession?

    func start(completion: @escaping (Result<String, Failure>) -> Void) {
        guard let url = API.googleAuthURL() else {
            completion(.failure(Failure(message: "Google sign-in is not available.")))
            return
        }
        let auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "themis") { callback, error in
            GoogleSignIn.shared.session = nil

            if let error = error as NSError?,
               error.domain == ASWebAuthenticationSessionError.errorDomain,
               error.code == ASWebAuthenticationSessionError.Code.canceledLogin.rawValue {
                completion(.failure(Failure(message: "")))
                return
            }
            guard let callback,
                  let components = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
                completion(.failure(Failure(message: "Google sign-in did not finish. Try again.")))
                return
            }
            let items = components.queryItems ?? []
            if let token = items.first(where: { $0.name == "t" })?.value, !token.isEmpty {
                completion(.success(token))
            } else {
                let reason = items.first(where: { $0.name == "error" })?.value ?? ""
                completion(.failure(Failure(message: Self.message(for: reason))))
            }
        }
        auth.presentationContextProvider = self
        auth.prefersEphemeralWebBrowserSession = false
        session = auth
        if !auth.start() {
            completion(.failure(Failure(message: "Could not open Google sign-in.")))
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow) }
            .first ?? ASPresentationAnchor()
    }

    private static func message(for code: String) -> String {
        switch code {
        case "google_denied":
            return "Google sign-in was cancelled."
        case "google_unconfigured":
            return "Google sign-in is not set up on this server."
        case "google_state", "google_code":
            return "Google sign-in expired. Try again."
        case "google_email":
            return "That Google account did not share an email address."
        default:
            return "Google sign-in did not finish. Try again."
        }
    }
}
