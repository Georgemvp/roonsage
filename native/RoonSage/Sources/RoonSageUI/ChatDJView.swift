import RoonSageCore
import SwiftUI

/// Chat-DJ — talk to Roon in plain language ("zet iets rustigs op in de
/// woonkamer, volume 30"). The conversation and the tool loop live in
/// `ChatDJSession` (Core); this view only renders the transcript and the input.
@MainActor
public struct ChatDJView: View {
    public init() {}
    @Environment(RoonClient.self) private var client

    @State private var session: ChatDJSession?
    @State private var draft = ""

    private var lines: [ChatDJSession.Line] { session?.transcript ?? [] }
    private var isWorking: Bool { session?.isWorking ?? false }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                LT("chatDJ.playOn")
                Spacer()
                ZonePicker()
            }
            .padding(.horizontal)
            .padding(.vertical, Spacing.sm)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Spacing.sm) {
                        if lines.isEmpty { intro }
                        ForEach(lines) { line in
                            bubble(line).id(line.id)
                        }
                        if isWorking {
                            ProgressView()
                                .padding(.vertical, Spacing.sm)
                                .accessibilityLabel(LS("chatDJ.working"))
                        }
                    }
                    .padding()
                }
                .onChange(of: lines.count) { _, _ in
                    guard let last = lines.last?.id else { return }
                    withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            Divider()
            inputBar
        }
        .task { if session == nil { session = ChatDJSession(client: client) } }
        .screenTitle(LS("nav.chatDJ"))
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            LT("chatDJ.introTitle").font(.headline)
            LT("chatDJ.introBody")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach([LS("chatDJ.example1"), LS("chatDJ.example2"), LS("chatDJ.example3")], id: \.self) { example in
                Button { submit(example) } label: {
                    Label(example, systemImage: "text.bubble")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
            }
        }
        .padding(.bottom, Spacing.md)
    }

    @ViewBuilder
    private func bubble(_ line: ChatDJSession.Line) -> some View {
        switch line.speaker {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(line.text)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: Radius.lg))
                    .textSelection(.enabled)
            }
        case .dj:
            HStack {
                Text(line.text)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: Radius.lg))
                    .textSelection(.enabled)
                Spacer(minLength: 40)
            }
        case .action:
            Label(line.text, systemImage: "music.note")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .error:
            Label(line.text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Color.roonDanger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var inputBar: some View {
        HStack(spacing: Spacing.sm) {
            Button { session?.reset() } label: {
                Image(systemName: "arrow.counterclockwise").tappable44()
            }
            .buttonStyle(.borderless)
            .disabled(isWorking || lines.isEmpty)
            .accessibilityLabel(LS("chatDJ.reset"))

            TextField(LS("chatDJ.placeholder"), text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit { submit(draft) }

            Button { submit(draft) } label: {
                Image(systemName: "paperplane.fill").tappable44()
            }
            .buttonStyle(.borderless)
            .disabled(isWorking || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(LS("chatDJ.send"))
        }
        .padding(.horizontal)
        .padding(.vertical, Spacing.sm)
    }

    private func submit(_ text: String) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isWorking, let session else { return }
        draft = ""
        Haptics.tap()
        Task { await session.send(request) }
    }
}
