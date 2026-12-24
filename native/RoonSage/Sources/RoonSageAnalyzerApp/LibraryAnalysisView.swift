import AnalyzerCore
import AppKit
import RoonSageUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryAnalysisView: View {
    @Environment(AnalyzerModel.self) private var model
    @State private var tab: Tab = .pipeline
    @State private var showPicker = false
    @State private var confirmReanalyze = false
    @State private var searchText = ""

    enum Tab: String, CaseIterable, Identifiable {
        case pipeline, problems
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text(LS("analyzer.analysis.tabPipeline")).tag(Tab.pipeline)
                    Text(String(format: LS("analyzer.analysis.tabProblems"), model.stats.unreadableCount)).tag(Tab.problems)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Divider()

            if tab == .pipeline {
                pipelineContent
            } else {
                problemsContent
            }
        }
        .navigationTitle(LS("analyzer.nav.analysis"))
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.musicPath = url.path
            }
        }
        .confirmationDialog(LS("analyzer.analysis.reanalyzeTitle"), isPresented: $confirmReanalyze) {
            Button(String(format: LS("analyzer.analysis.reanalyzeConfirm"), model.stats.total), role: .destructive) {
                model.reanalyzeAll()
            }
        } message: {
            Text(LS("analyzer.analysis.reanalyzeMessage"))
        }
        .onAppear {
            model.refresh()
            model.refreshUnreadableFiles()
        }
        .onChange(of: tab) { _, new in
            if new == .problems { model.refreshUnreadableFiles() }
        }
    }

    private var pipelineContent: some View {
        @Bindable var model = model
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Music folder & primary actions
                AnalyzerCard(
                    title: LS("analyzer.library.folderCard"),
                    icon: "folder.fill",
                    tint: model.volumeMissing ? .red : .accentColor,
                    trailingBadge: model.volumeMissing ? LS("analyzer.state.volumeMissing") : (model.isWatchingFolder ? LS("analyzer.card.liveWatch") : nil),
                    trailingColor: model.volumeMissing ? .red : .green
                ) {
                    HStack(spacing: 10) {
                        Text(model.musicPath.isEmpty ? LS("analyzer.library.noFolder") : model.musicPath)
                            .font(.callout)
                            .foregroundStyle(model.musicPath.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .textSelection(.enabled)
                        Spacer()
                        if !model.musicPath.isEmpty && !model.volumeMissing {
                            Button(LS("analyzer.action.revealFinder")) {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: model.musicPath)
                            }
                            .controlSize(.small)
                        }
                        Button(LS("analyzer.library.choose")) { showPicker = true }
                            .controlSize(.small)
                    }

                    Toggle(LS("analyzer.library.autoWatch"), isOn: $model.watchMusicFolder)
                        .font(.caption)

                    Divider()

                    HStack(spacing: 10) {
                        if model.isAnyWorkerActive && !model.isPausedAll {
                            Button {
                                model.pauseAll()
                            } label: {
                                Label(LS("analyzer.action.pauseAll"), systemImage: "pause.fill")
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button {
                                model.runFullPipeline()
                            } label: {
                                Label(model.trackCount > 0 ? LS("analyzer.action.resumePipeline") : LS("analyzer.action.startPipeline"),
                                      systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.musicPath.isEmpty)
                        }

                        if model.stats.total > 0 {
                            Button(LS("analyzer.analysis.reanalyzeButton")) { confirmReanalyze = true }
                                .disabled(model.musicPath.isEmpty || model.isAnalyzing)
                        }

                        Spacer()

                        if !model.status.isEmpty {
                            Text(model.status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                // Unified 9-stage pipeline list
                VStack(spacing: 10) {
                    PipelineRow(
                        icon: "waveform.path.ecg",
                        title: LS("analyzer.stage.audio"),
                        subtitle: walkSubtitle,
                        done: model.isAnalyzing ? (model.analyze.map { $0.done + $0.failed } ?? 0) : model.stats.total,
                        total: model.isAnalyzing ? (model.analyze?.total ?? model.stats.total) : model.stats.total,
                        isActive: model.isAnalyzing,
                        actionLabel: model.isAnalyzing ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: model.musicPath.isEmpty,
                        action: { model.isAnalyzing ? model.cancelAnalyze() : model.startAnalyze() }
                    )

                    PipelineRow(
                        icon: "brain.head.profile",
                        title: LS("analyzer.stage.embeddings"),
                        subtitle: LS("analyzer.stage.embeddingsDesc"),
                        done: model.stats.clapV3,
                        total: model.stats.total,
                        isActive: model.isAnalyzing && model.clapReady
                    )

                    PipelineRow(
                        icon: "dial.medium",
                        title: LS("analyzer.stage.loudness"),
                        subtitle: LS("analyzer.stage.loudnessDesc"),
                        done: model.stats.loudness,
                        total: model.stats.total,
                        isActive: model.isLoudnessBackfilling,
                        actionLabel: model.isLoudnessBackfilling ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: model.stats.total == 0,
                        action: { model.isLoudnessBackfilling ? model.cancelLoudness() : model.startLoudness() },
                        toggleTitle: LS("analyzer.stage.autoRun"),
                        toggleBinding: $model.autoLoudness
                    )

                    PipelineRow(
                        icon: "tuningfork",
                        title: LS("analyzer.stage.keys"),
                        subtitle: LS("analyzer.stage.keysDesc"),
                        done: model.stats.currentKey,
                        total: model.stats.total,
                        isActive: model.isKeyBackfilling
                    )

                    PipelineRow(
                        icon: "slider.horizontal.3",
                        title: LS("analyzer.stage.attributes"),
                        subtitle: LS("analyzer.stage.attributesDesc"),
                        done: max(0, model.stats.embedded - model.stats.missingAttributes),
                        total: model.stats.embedded,
                        isActive: model.isBackfilling,
                        actionLabel: LS("analyzer.action.run"),
                        actionDisabled: !model.clapReady || model.isBackfilling || model.stats.missingAttributes == 0,
                        action: { model.startAttributeBackfill() }
                    )

                    PipelineRow(
                        icon: "tag.fill",
                        title: LS("analyzer.stage.tags"),
                        subtitle: LS("analyzer.stage.tagsDesc"),
                        done: model.stats.clapTagged,
                        total: model.stats.embedded,
                        isActive: model.isTagging,
                        actionLabel: model.isTagging ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: !model.clapReady || model.stats.embedded == 0,
                        action: { model.isTagging ? model.cancelTag() : model.startTag() }
                    )

                    PipelineRow(
                        icon: "number.square",
                        title: LS("analyzer.stage.identity"),
                        subtitle: LS("analyzer.stage.identityDesc"),
                        done: model.stats.hardIdentity,
                        total: model.stats.total,
                        isActive: model.isIdentityBackfilling,
                        actionLabel: model.isIdentityBackfilling ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: model.stats.total == 0,
                        action: { model.isIdentityBackfilling ? model.cancelIdentity() : model.startIdentity() },
                        toggleTitle: LS("analyzer.stage.autoRun"),
                        toggleBinding: $model.autoIdentity
                    )

                    PipelineRow(
                        icon: "text.quote",
                        title: LS("analyzer.stage.lyrics"),
                        subtitle: String(format: LS("analyzer.stage.lyricsDesc"), model.stats.lyricsFound),
                        done: model.stats.lyricsChecked,
                        total: model.stats.total,
                        isActive: model.isLyricsBackfilling,
                        actionLabel: model.isLyricsBackfilling ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: model.stats.total == 0,
                        action: { model.isLyricsBackfilling ? model.cancelLyrics() : model.startLyrics() },
                        toggleTitle: LS("analyzer.stage.autoRun"),
                        toggleBinding: $model.autoLyrics
                    )

                    PipelineRow(
                        icon: "music.quarternote.3",
                        title: LS("analyzer.stage.mbGenres"),
                        subtitle: LS("analyzer.stage.mbGenresDesc"),
                        done: model.stats.mbGenres,
                        total: model.stats.total,
                        isActive: model.isEnriching,
                        actionLabel: model.isEnriching ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: model.stats.total == 0,
                        action: { model.isEnriching ? model.cancelEnrich() : model.startEnrich() },
                        toggleTitle: LS("analyzer.stage.autoRun"),
                        toggleBinding: $model.autoEnrich
                    )

                    PipelineRow(
                        icon: "guitars",
                        title: LS("analyzer.stage.deezerGenres"),
                        subtitle: LS("analyzer.stage.deezerGenresDesc"),
                        done: model.stats.deezerGenres,
                        total: model.stats.total,
                        isActive: model.isDeezerGenreEnriching,
                        actionLabel: model.isDeezerGenreEnriching ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: model.stats.total == 0,
                        action: { model.isDeezerGenreEnriching ? model.cancelDeezerGenre() : model.startDeezerGenre() },
                        toggleTitle: LS("analyzer.stage.autoRun"),
                        toggleBinding: $model.autoDeezerGenre
                    )

                    PipelineRow(
                        icon: "chart.line.uptrend.xyaxis",
                        title: LS("analyzer.stage.popularity"),
                        subtitle: LS("analyzer.stage.popularityDesc"),
                        done: model.stats.popularity,
                        total: model.stats.total,
                        isActive: model.isPopularityEnriching,
                        actionLabel: model.isPopularityEnriching ? LS("analyzer.action.pause") : LS("analyzer.action.run"),
                        actionDisabled: model.stats.total == 0,
                        action: { model.isPopularityEnriching ? model.cancelPopularity() : model.startPopularity() },
                        toggleTitle: LS("analyzer.stage.autoRun"),
                        toggleBinding: $model.autoPopularity
                    )
                }
            }
            .padding(24)
        }
    }

    private var walkSubtitle: String {
        if model.isAnalyzing, let p = model.analyze {
            return String(format: LS("analyzer.progress.walk"),
                          p.done + p.failed, p.total, AnalyzerFormatters.tracksPerHour(p.rate),
                          AnalyzerFormatters.eta(p.etaSeconds), p.failed)
        }
        return LS("analyzer.stage.audioDesc")
    }

    // MARK: - Problem Files Tab

    private var filteredUnreadable: [FeatureStore.UnreadableFile] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return model.unreadableFiles }
        return model.unreadableFiles.filter { $0.path.lowercased().contains(q) }
    }

    private var problemsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField(LS("analyzer.problems.search"), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Button(LS("analyzer.problems.retryAll")) {
                    model.retryAllUnreadable()
                }
                .disabled(model.unreadableFiles.isEmpty)
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)

            if filteredUnreadable.isEmpty {
                ContentUnavailableView(
                    LS("analyzer.problems.emptyTitle"),
                    systemImage: "checkmark.circle",
                    description: Text(LS("analyzer.problems.emptyBody"))
                )
            } else {
                List(filteredUnreadable) { item in
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text((item.path as NSString).lastPathComponent)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(item.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                            Text(String(format: LS("analyzer.problems.meta"), item.attempts, item.lastAt))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            if let reason = item.lastError, !reason.isEmpty {
                                Text(reason)
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                        } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(LS("analyzer.action.revealFinder"))

                        Button(LS("analyzer.problems.retry")) {
                            model.retryUnreadable(path: item.path)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
    }
}
