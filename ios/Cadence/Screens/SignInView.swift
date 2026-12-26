import CadenceCore
import SwiftUI

struct SignInView: View {
    private enum Field { case server, username, password }

    @Environment(AppModel.self) private var app
    @State private var server = Bundle.main.object(forInfoDictionaryKey: "CadenceDefaultServerURL") as? String ?? ""
    @State private var username = ""
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var problem: String?
    @FocusState private var focus: Field?

    private var isComplete: Bool {
        ![server, username, password].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Cadence")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Sign in to your Cadence or Navidrome server.")
                        .font(.body)
                        .foregroundStyle(Theme.inkSecondary)
                }
                .padding(.top, Theme.Space.xxl)

                field("Server address") {
                    // Verbatim, or the example address is drawn as a link.
                    TextField("Server address", text: $server, prompt: Text(verbatim: "https://music.example.com"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .focused($focus, equals: .server)
                        .submitLabel(.next)
                        .accessibilityIdentifier("signin.server")
                }
                field("Username") {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .focused($focus, equals: .username)
                        .submitLabel(.next)
                        .accessibilityIdentifier("signin.username")
                }
                field("Password") {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .accessibilityIdentifier("signin.password")
                }

                if let problem {
                    Text(problem)
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                        .accessibilityIdentifier("signin.problem")
                }

                Button {
                    signIn()
                } label: {
                    if isSigningIn {
                        ProgressView().tint(.white).accessibilityLabel("Signing in")
                    } else {
                        Text("Sign in")
                    }
                }
                .buttonStyle(.primaryAction)
                .disabled(!isComplete || isSigningIn)
                .accessibilityIdentifier("signin.submit")

                Button("Try the demo") { app.startDemo() }
                    .buttonStyle(.secondaryAction)
                    .disabled(isSigningIn)
                    .accessibilityIdentifier("signin.demo")

                Text("The demo uses made-up music on this iPhone. Nothing is sent anywhere.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkMuted)
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.bottom, Theme.Space.xl)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .pageBackground()
        .onSubmit {
            switch focus {
            case .server: focus = .username
            case .username: focus = .password
            default: signIn()
            }
        }
        .messageHost()
    }

    private func field<Input: View>(_ title: String, @ViewBuilder input: () -> Input) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityHidden(true)
            input()
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, Theme.Space.m)
                .frame(minHeight: 48)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                .accessibilityLabel(title)
        }
    }

    private func signIn() {
        guard isComplete, !isSigningIn else { return }
        isSigningIn = true
        problem = nil
        focus = nil
        Task {
            do {
                try await app.signIn(server: server, username: username, password: password)
            } catch {
                problem = Self.explain(error, server: server)
            }
            isSigningIn = false
        }
    }

    private static func explain(_ error: Error, server: String) -> String {
        switch error as? CadenceAPIError {
        case .unauthorized:
            return "Wrong username or password."
        case .offline:
            return "No connection. Check Wi-Fi or mobile data."
        default:
            let message = error.localizedDescription
            // iOS allows plain http only to servers on the home network.
            if server.lowercased().hasPrefix("http://") {
                return "\(message) Plain http works only for servers on your home network."
            }
            return message
        }
    }
}
