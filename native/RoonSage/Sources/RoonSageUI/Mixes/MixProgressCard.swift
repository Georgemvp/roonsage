import RoonSageCore
import SwiftUI

/// Says what is happening while a mix is made, or in plain words what went wrong.
struct MixProgressCard: View {
    private let studio = MixStudio.shared
    /// Null until the server said whether an AI is set up; without one the third step reads differently.
    @State private var aiReady: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let problem = studio.problem {
                problemView(problem)
            } else {
                makingView
            }
        }
        .cardStyle()
        .task { aiReady = try? await UnifiedServerClient.shared.fetchAIReady() }
    }

    // MARK: Making

    private var makingView: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: "waveform")
                    .font(.title3)
                    .foregroundStyle(Color.roonGold)
                    .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                    .accessibilityHidden(true)
                Text(studio.isCatchingUp ? LS("mixes.progress.catchingUp") : LS("mixes.progress.title"))
                    .font(.headline)
                Spacer(minLength: Spacing.sm)
                // Once a second is all a clock needs.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(clock(context.date))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(timeLine(elapsed: context.date.timeIntervalSince(studio.startedAt)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: Spacing.sm) {
                ForEach(Array(MixStudio.Step.allCases.enumerated()), id: \.element) { index, step in
                    stepLine(step, index: index)
                }
            }

            Text(LS("mixes.progress.mayLeave"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }

    private func stepLine(_ step: MixStudio.Step, index: Int) -> some View {
        let current = MixStudio.Step.allCases.firstIndex(of: studio.step) ?? 0
        let done = index < current
        let now = index == current
        return HStack(alignment: .top, spacing: Spacing.md) {
            Group {
                if done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.roonSuccess)
                } else if now {
                    Image(systemName: "waveform.circle.fill")
                        .foregroundStyle(Color.roonGold)
                        .symbolEffect(.pulse, isActive: !reduceMotion)
                } else {
                    Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .font(.title3)
            .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(step))
                    .font(.body.weight(now ? .semibold : .regular))
                    .foregroundStyle(done || now ? .primary : .secondary)
                if now {
                    Text(about(step)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? LS("mixes.progress.done") : now ? LS("mixes.progress.now") : LS("mixes.progress.later"))
    }

    private func title(_ step: MixStudio.Step) -> String {
        switch step {
        case .fetching: LS("mixes.step.fetching")
        case .searching: LS("mixes.step.searching")
        case .choosing: LS("mixes.step.choosing")
        case .matching: LS("mixes.step.matching")
        case .narrative: LS("mixes.step.narrative")
        }
    }

    private func about(_ step: MixStudio.Step) -> String {
        switch step {
        case .fetching: LS("mixes.step.fetching.about")
        case .searching: LS("mixes.step.searching.about")
        case .choosing: aiReady == false ? LS("mixes.step.choosing.plain") : LS("mixes.step.choosing.about")
        case .matching: LS("mixes.step.matching.about")
        case .narrative: LS("mixes.step.narrative.about")
        }
    }

    private func clock(_ now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(studio.startedAt)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// The expected time, or that it takes longer than usual once it does.
    private func timeLine(elapsed: TimeInterval) -> String {
        guard let usual = studio.usual, aiReady != false else {
            if elapsed > 180 { return LS("mixes.time.slow") }
            return aiReady == false ? LS("mixes.time.short") : LS("mixes.time.unknown")
        }
        if elapsed > max(60, usual.upperBound * 1.25) { return LS("mixes.time.slow") }
        if usual.upperBound < 60 { return LS("mixes.time.short") }
        // Whole and half minutes read better than exact seconds.
        func half(_ s: Double) -> Double { max(0.5, (s / 30).rounded() / 2) }
        let to = half(usual.upperBound)
        let from = min(half(usual.lowerBound), to - 0.5)
        return String(format: LS("mixes.time.range"), minutes(from), minutes(to))
    }

    private func minutes(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }

    // MARK: Problem

    private func problemView(_ problem: MixStudio.Problem) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.roonWarning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(LS("mixes.problem.title")).font(.headline)
                    Text(message(problem)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { studio.dismissProblem() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).tappable44()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LS("mixes.problem.close"))
            }
            if studio.canRetry {
                Button { studio.retry() } label: {
                    Label(LS("state.retry"), systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.roonGold)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func message(_ problem: MixStudio.Problem) -> String {
        switch problem {
        case .lost: LS("mixes.problem.lost")
        case .noTracks: LS("mixes.problem.noTracks")
        case .server(let text): text.isEmpty ? LS("mixes.problem.generic") : text
        }
    }
}
