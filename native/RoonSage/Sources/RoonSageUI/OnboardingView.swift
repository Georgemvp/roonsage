import SwiftUI
import RoonSageCore

/// First start: three calm pages.
///
/// 1. Welcome, one sentence.
/// 2. "Where is your music?": a Plex account, or RoonSage on a Mac or server.
/// 3. Connecting to the server (search, found, waiting for approval, connected).
///
/// Plex first, server second (user, 2026-08-23: the app asks for Plex on first start and then works; the analyzer is
/// optional). Signing in to Plex flips `plexStandalone`, which lets `ContentView` through; the server only adds
/// features, and the screens that need it show a connect notice instead.
///
/// Gating lives in `ContentView` (`plexOnboardingDone`), so anybody who has been through this never sees it again.
@MainActor
struct OnboardingView: View {
    /// Called when the server is connected. On a Mac talking to Roon directly it is called right after the choice.
    let onContinue: () -> Void

    private enum Page { case welcome, choice, connect }

    @Environment(RoonClient.self) private var client
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = Page.welcome
    @State private var plexCode: String?
    @State private var plexBusy = false
    @State private var plexError: String?
    @State private var plexTask: Task<Void, Never>?

    private var pageNumber: Int {
        switch page {
        case .welcome: 1
        case .choice: 2
        case .connect: 3
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case .welcome: welcome
                case .choice: choice
                case .connect:
                    ServerConnectFlow(followSaved: false, onDone: { onContinue() },
                                      onCancel: { go(.choice) })
                }
            }
            .transition(.opacity.combined(with: .move(edge: .trailing)))
            .id(page)

            dots
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { plexTask?.cancel() }
    }

    private func go(_ next: Page) {
        withAnimation(reduceMotion ? nil : Motion.standard) { page = next }
    }

    private var dots: some View {
        HStack(spacing: Spacing.sm) {
            ForEach(1...3, id: \.self) { i in
                Capsule()
                    .fill(i == pageNumber ? Color.roonGold : Color.secondary.opacity(0.3))
                    .frame(width: i == pageNumber ? 22 : 8, height: 8)
            }
        }
        .animation(reduceMotion ? nil : Motion.quick, value: pageNumber)
        .padding(.vertical, Spacing.lg)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: LS("onboarding.pageOf"), pageNumber, 3))
    }

    // MARK: - Page 1

    private var welcome: some View {
        VStack(spacing: Spacing.xl) {
            Spacer(minLength: Spacing.xl)
            WelcomeArt()
            VStack(spacing: Spacing.md) {
                Text(LS("onboarding.stepIntroTitle"))
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(LS("onboarding.welcome.sentence"))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: Spacing.xl)
            Button {
                Haptics.tap()
                go(.choice)
            } label: {
                Text(LS("onboarding.start")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("onboarding.start")
        }
        .padding(.horizontal, Spacing.xl)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Page 2

    private var choice: some View {
        ScrollView {
            VStack(spacing: Spacing.xl) {
                Text(LS("onboarding.where.title"))
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, Spacing.xl)

                if let plexCode {
                    plexCodeCard(plexCode)
                } else {
                    VStack(spacing: Spacing.md) {
                        ChoiceCard(icon: "person.crop.circle.badge.checkmark",
                                   title: LS("onboarding.where.plex.title"),
                                   text: LS("onboarding.where.plex.text"),
                                   busy: plexBusy) { startPlex() }
                        ChoiceCard(icon: "server.rack",
                                   title: LS("onboarding.where.server.title"),
                                   text: LS("onboarding.where.server.text"),
                                   busy: false) { chooseServer() }
                    }
                    if let plexError {
                        VStack(spacing: Spacing.sm) {
                            Label(plexError, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(Color.roonDanger)
                                .multilineTextAlignment(.center)
                            Button(LS("state.retry")) { startPlex() }
                                .buttonStyle(.bordered)
                                .controlSize(.large)
                        }
                    }
                    Text(LS("onboarding.where.footnote"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button {
                    plexTask?.cancel()
                    plexCode = nil
                    go(.welcome)
                } label: {
                    Label(LS("onboarding.back"), systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .tappable44()
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.lg)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func plexCodeCard(_ code: String) -> some View {
        Card {
            VStack(spacing: Spacing.md) {
                Text(LS("onboarding.plexEnterCode"))
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Text(code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                    .tracking(6)
                    .textSelection(.enabled)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                Link(destination: PlexAuth.linkURL) {
                    Label(LS("onboarding.plex.open"), systemImage: "safari").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                HStack(spacing: Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(LS("onboarding.plex.waiting")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func chooseServer() {
        Haptics.tap()
        if client.controlMode == .server {
            go(.connect)
        } else {
            // The Mac talking to Roon directly has no pairing: the connect screen handles it.
            client.completeOnboarding()
            onContinue()
        }
    }

    private func startPlex() {
        Haptics.tap()
        plexBusy = true
        plexError = nil
        plexTask?.cancel()
        plexTask = Task {
            defer { plexBusy = false; plexCode = nil }
            do {
                let token = try await PlexAuth.signIn { pin in
                    Task { @MainActor in plexCode = pin.code }
                }
                if Task.isCancelled { return }
                if token != nil {
                    Haptics.success()
                    // Flips plexStandalone, so ContentView lets the person through to a working app.
                    client.refreshPlexLinkState()
                    client.completeOnboarding()
                } else {
                    plexError = LS("onboarding.plex.expired")
                }
            } catch {
                if Task.isCancelled { return }
                plexError = LS("onboarding.plex.failed")
            }
        }
    }
}

// MARK: - Pieces

/// Soft rings that breathe around the logo. Still when Reduce Motion is on.
private struct WelcomeArt: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var size: CGFloat = 150

    var body: some View {
        ZStack {
            if reduceMotion {
                rings(on: false)
            } else {
                PhaseAnimator([false, true]) { on in
                    rings(on: on)
                } animation: { _ in
                    .easeInOut(duration: 2.2)
                }
            }
            Image(systemName: "music.note.house.fill")
                .font(.system(size: size * 0.42))
                .foregroundStyle(Color.roonGold)
        }
        .frame(width: size * 1.4, height: size * 1.4)
        .accessibilityHidden(true)
    }

    private func rings(on: Bool) -> some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .stroke(Color.roonGold.opacity(0.25 - Double(i) * 0.06), lineWidth: 2)
                    .frame(width: size * (0.8 + CGFloat(i) * 0.25))
                    .scaleEffect(on ? 1.06 + CGFloat(i) * 0.02 : 0.96)
            }
        }
    }
}

/// One of the two big choices on page 2.
private struct ChoiceCard: View {
    let icon: String
    let title: String
    let text: String
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.lg) {
                Image(systemName: icon)
                    .font(.title)
                    .foregroundStyle(Color.roonGold)
                    .frame(width: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(title).font(.headline)
                    Text(text).font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if busy {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(Spacing.lg)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Radius.lg))
            .contentShape(RoundedRectangle(cornerRadius: Radius.lg))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}
