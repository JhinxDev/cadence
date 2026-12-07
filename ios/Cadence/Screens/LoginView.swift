import SwiftUI
import CadenceCore

private enum ServerProbeState: Equatable {
    case idle
    case probing
    case companion(ServerCapabilities)
    case directNavidrome
    case unreachable
}

struct LoginView: View {
    private enum Field: Hashable {
        case serverURL
        case username
        case password
    }

    @Environment(AppState.self) private var appState
    @FocusState private var focusedField: Field?
    @State private var serverURL: String = (Bundle.main.object(forInfoDictionaryKey: "CadenceDefaultServerURL") as? String) ?? ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var probeState: ServerProbeState = .idle
    @State private var probeTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            AmbientObsidianBackdrop(tint: activeBackdropTint)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "waveform.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(CadencePalette.accentPrimary)
                            Text("Cadence")
                                .font(.system(size: 34, weight: .bold))
                                .tracking(-0.5)
                                .foregroundStyle(CadencePalette.inkPrimary)
                        }

                        Text("Stream your self-hosted Navidrome library directly, or pair with a Cadence Companion server for mood mixes and infinite radio.")
                            .font(.system(size: 15))
                            .foregroundStyle(CadencePalette.inkSecondary)
                    }
                    .padding(.top, 24)

                    VStack(spacing: 14) {
                        fieldBlock(title: "SERVER URL") {
                            TextField("https://music.example.com", text: $serverURL)
                                .focused($focusedField, equals: .serverURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .submitLabel(.next)
                                .onSubmit {
                                    triggerProbe(immediate: true)
                                    focusedField = .username
                                }
                        }

                        probeStatusRow

                        fieldBlock(title: "USERNAME") {
                            TextField("Navidrome username", text: $username)
                                .focused($focusedField, equals: .username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.username)
                                .submitLabel(.next)
                                .onSubmit {
                                    focusedField = .password
                                }
                        }

                        fieldBlock(title: "PASSWORD") {
                            SecureField("Navidrome password", text: $password)
                                .focused($focusedField, equals: .password)
                                .textContentType(.password)
                                .submitLabel(.go)
                                .onSubmit {
                                    submitLogin()
                                }
                        }
                    }

                    if let authError = appState.authError {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(CadencePalette.accentPrimary)
                                .padding(.top, 1)
                            Text(authError)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(CadencePalette.inkPrimary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CadencePalette.accentPrimary.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(CadencePalette.accentPrimary.opacity(0.35), lineWidth: 1)
                        )
                    }

                    VStack(spacing: 12) {
                        Button {
                            submitLogin()
                        } label: {
                            HStack(spacing: 8) {
                                if appState.isCheckingAuth {
                                    ProgressView().tint(.white)
                                } else {
                                    Text(connectButtonTitle)
                                        .font(.system(size: 16, weight: .bold))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(CadencePalette.accentPrimary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.98))
                        .disabled(isConnectDisabled)
                        .opacity(isConnectDisabled ? 0.55 : 1.0)

                        Button {
                            focusedField = nil
                            appState.loadDemoSession()
                        } label: {
                            Text("Try Demo Mode")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(CadencePalette.inkPrimary)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
                                )
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.98))
                    }

                    modeSummaryCard
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .task {
            if !trimmedServerURL.isEmpty {
                await runProbe(for: serverURL)
            }
        }
        .onChange(of: serverURL) { _, newValue in
            appState.authError = nil
            scheduleDebouncedProbe(for: newValue)
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue == .serverURL && newValue != .serverURL {
                triggerProbe(immediate: true)
            }
        }
        .onDisappear {
            probeTask?.cancel()
            probeTask = nil
        }
    }

    private var activeBackdropTint: Color {
        if case .companion = probeState {
            return CadencePalette.accentDiscovery
        }
        if case .directNavidrome = probeState {
            return CadencePalette.accentSuccess
        }
        return CadencePalette.accentPrimary
    }

    private var trimmedServerURL: String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isConnectDisabled: Bool {
        appState.isCheckingAuth
            || trimmedServerURL.isEmpty
            || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || password.isEmpty
    }

    private var connectButtonTitle: String {
        switch probeState {
        case .companion:
            return "Connect with Companion"
        case .directNavidrome:
            return "Connect to Navidrome"
        default:
            return "Connect Library"
        }
    }

    @ViewBuilder
    private var probeStatusRow: some View {
        switch probeState {
        case .idle:
            EmptyView()
        case .probing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(CadencePalette.inkSecondary)
                Text("Checking server capabilities...")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CadencePalette.inkSecondary)
            }
            .accessibilityElement(children: .combine)
        case .companion(let caps):
            let detail = caps.fullDiscoveryStreaming ? "Full discovery & save enabled" : "Catalog preview & library mode"
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(CadencePalette.accentDiscovery)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Cadence Discovery Companion v\(caps.version) detected")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CadencePalette.accentSuccess)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(CadencePalette.inkSecondary)
                }
            }
            .accessibilityElement(children: .combine)
        case .directNavidrome:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(CadencePalette.accentSuccess)
                Text("Direct Navidrome / OpenSubsonic server detected")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CadencePalette.accentSuccess)
            }
            .accessibilityElement(children: .combine)
        case .unreachable:
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(CadencePalette.inkSecondary)
                Text("Server did not respond to probe yet. Verify the URL or try connecting.")
                    .font(.system(size: 12))
                    .foregroundStyle(CadencePalette.inkSecondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var modeSummaryCard: some View {
        let isCompanionDetected: Bool = {
            if case .companion = probeState { return true }
            return false
        }()
        let isDirectDetected: Bool = probeState == .directNavidrome

        return VStack(alignment: .leading, spacing: 12) {
            Text("HOW CADENCE CONNECTS")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(CadencePalette.inkSecondary)

            modeRow(
                icon: "music.note.house.fill",
                iconColor: CadencePalette.accentSuccess,
                title: "Direct Navidrome",
                badge: isDirectDetected ? "DETECTED" : "OUT OF THE BOX",
                badgeColor: isDirectDetected ? CadencePalette.accentSuccess : CadencePalette.inkSecondary,
                isHighlighted: isDirectDetected,
                description: "Works immediately with any Navidrome or OpenSubsonic URL. Stream your library, playlists, albums, liked songs, offline downloads, lyrics, and CarPlay."
            )

            Divider()
                .overlay(CadencePalette.surfaceStroke)

            modeRow(
                icon: "sparkles",
                iconColor: CadencePalette.accentDiscovery,
                title: "Discovery Companion",
                badge: isCompanionDetected ? "DETECTED" : "OPTIONAL",
                badgeColor: isCompanionDetected ? CadencePalette.accentDiscovery : CadencePalette.inkSecondary,
                isHighlighted: isCompanionDetected,
                description: "Point to your self-hosted Cadence Companion server to unlock mood-based mixes, infinite outside-library radio, search suggestions, and library saving."
            )
        }
        .padding(16)
        .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
        )
    }

    private func modeRow(
        icon: String,
        iconColor: Color,
        title: String,
        badge: String,
        badgeColor: Color,
        isHighlighted: Bool,
        description: String
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 28, height: 28)
                .background(iconColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(CadencePalette.inkPrimary)

                    Text(badge)
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.6)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (isHighlighted ? badgeColor : CadencePalette.inkMuted).opacity(0.22),
                            in: Capsule()
                        )
                        .foregroundStyle(isHighlighted ? badgeColor : CadencePalette.inkSecondary)
                }

                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(CadencePalette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func submitLogin() {
        guard !isConnectDisabled else { return }
        focusedField = nil
        Task {
            await appState.signIn(
                serverURL: trimmedServerURL,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
        }
    }

    private func scheduleDebouncedProbe(for raw: String) {
        probeTask?.cancel()
        guard canProbe(raw) else {
            probeState = .idle
            return
        }
        probeTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await runProbe(for: raw)
        }
    }

    private func triggerProbe(immediate: Bool) {
        probeTask?.cancel()
        guard canProbe(serverURL) else {
            probeState = .idle
            return
        }
        if immediate {
            probeTask = Task {
                await runProbe(for: serverURL)
            }
        }
    }

    private func canProbe(_ raw: String) -> Bool {
        let base = CadenceAPIClient.normalizedBaseURL(raw)
        guard !base.isEmpty,
              let url = URL(string: base),
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return host == "localhost" || host.contains(".") || url.port != nil
    }

    private func runProbe(for raw: String) async {
        let normalizedTarget = CadenceAPIClient.normalizedBaseURL(raw)
        guard canProbe(raw) else {
            probeState = .idle
            return
        }
        probeState = .probing
        async let companionTask = appState.apiClient.probeCapabilities(serverURL: normalizedTarget)
        async let subsonicTask = appState.subsonicClient.probeServer(serverURL: normalizedTarget)
        let (companionCaps, subsonicReachable) = await (companionTask, subsonicTask)

        guard !Task.isCancelled,
              CadenceAPIClient.normalizedBaseURL(serverURL) == normalizedTarget else {
            return
        }
        if let companionCaps {
            probeState = .companion(companionCaps)
        } else if subsonicReachable {
            probeState = .directNavidrome
        } else {
            probeState = .unreachable
        }
    }

    private func fieldBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(CadencePalette.inkSecondary)
            content()
                .font(.system(size: 15))
                .foregroundStyle(CadencePalette.inkPrimary)
                .padding(14)
                .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
                )
        }
    }
}
