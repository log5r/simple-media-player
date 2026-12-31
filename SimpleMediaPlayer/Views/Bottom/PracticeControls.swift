import SwiftUI

struct PracticeControls: View {
    let player: PlayerViewModel
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Label("Practice", systemImage: player.practice.active == nil ? "repeat.circle" : "repeat.circle.fill")
        }
        .accessibilityIdentifier("practiceButton")
        .accessibilityValue(player.practice.active == nil ? "" : L10n.string("Looping"))
        .help("Practice")
        .disabled(!player.canPractice)
        .reportsNestedPresentation(isPresented)
        .sheet(isPresented: $isPresented) { PracticeView(player: player) }
    }
}

struct PracticeView: View {
    let player: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SeekBarView(player: player, drawsOnPanel: true)
                    Button(action: player.togglePlayPause) {
                        if player.canPause {
                            Label("Pause", systemImage: "pause.fill")
                        } else {
                            Label("Play", systemImage: "play.fill")
                        }
                    }
                } header: {
                    Text(player.currentItem?.title ?? "")
                }
                loopControls
                PracticeSelection(player: player)
                CuePointSection(player: player)
                    .id(player.playbackGeneration)
            }
            .formStyle(.grouped)
            .labelStyle(.titleAndIcon)
            .navigationTitle("Practice")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 480, minHeight: 430, idealHeight: 620)
        #endif
        .onChange(of: player.canPractice) { _, ready in if !ready { dismiss() } }
    }

    private var loopControls: some View {
        @Bindable var player = player
        let loop = player.practice
        let valid = loop.range(duration: player.duration) != nil
        return Section {
            markButton(.start, time: loop.start)
            markButton(.end, time: loop.end)
            HStack {
                if loop.active == nil {
                    Button("Start Loop") { player.startPracticeLoop() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!valid)
                } else {
                    Button("End Loop") { player.endPracticeLoop() }.buttonStyle(.borderedProminent)
                }
                Button("Reset") { player.endPracticeLoop(clear: true) }
                    .buttonStyle(.bordered)
                    .disabled(loop.start == nil && loop.end == nil)
            }
            Toggle("Snap to Beat", isOn: $player.practice.snapToBeat)
                .accessibilityIdentifier("practiceSnap")
                .disabled(player.musicAnalysis.result?.beats.isEmpty != false)
        } header: {
            HStack {
                Text("A–B Loop")
                if let selection = loop.selection {
                    Text(selection.name)
                }
            }
        } footer: {
            if !valid {
                Text("Set B at least half a second after A.")
            } else if loop.active != nil {
                Text("Seeking outside the loop ends it.")
            }
        }
    }

    private func markButton(_ endpoint: PracticeLoop.Endpoint, time: TimeInterval?) -> some View {
        let start = endpoint == .start
        return Button {
            player.markPracticePoint(endpoint)
        } label: {
            HStack {
                Text(start ? L10n.string("Set A") : L10n.string("Set B"))
                Spacer()
                Text(time.map(practiceTime) ?? "—").monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier(start ? "practiceSetA" : "practiceSetB")
        .accessibilityLabel(start ? L10n.string("Set A") : L10n.string("Set B"))
        .accessibilityValue(time.map(spokenPracticeTime) ?? L10n.string("Not Set"))
    }
}

private struct PracticeSelection: View {
    let player: PlayerViewModel

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))]) {
                ForEach([1, 2, 4, 8], id: \.self) { count in
                    button(.bars(count))
                }
            }
            button(.section)
        } header: {
            Text("Loop from Analysis")
        } footer: {
            Text("Use A and B when there are no reliable boundaries. Snapping uses beats within 0.25 seconds.")
        }
    }

    private func button(_ selection: PracticeLoop.Selection) -> some View {
        let range = player.musicAnalysis.result?.practiceRange(selection, at: player.currentTime)
        return Button(selection.name) { player.startPracticeLoop(selection) }
            .buttonStyle(.bordered)
            .disabled(range == nil || (range?.upperBound ?? 0) > player.duration)
            .accessibilityValue(range.map {
                spokenPracticeTime($0.lowerBound) + " – " + spokenPracticeTime($0.upperBound)
            } ?? L10n.string("Unavailable"))
    }
}

private extension PracticeLoop.Selection {
    var name: String {
        switch self {
        case .bars(1): L10n.string("1 Bar")
        case .bars(let count): L10n.format("%d Bars", count)
        case .section: L10n.string("Current Section")
        }
    }
}

private struct CuePointSection: View {
    let player: PlayerViewModel
    @State private var cues: CuePoints?
    @State private var original: CuePoint?
    @State private var draft = CuePoint(time: 0)
    @State private var editing = false
    @State private var failure: String?

    var body: some View {
        Section("Cue Points") {
            if player.currentItem?.isInLibrary != true || player.isPlayingTransientItem {
                Text("Save this track to the library to add cue points.")
            } else if let cues, cues.isCurrent(for: player) {
                AddCuePointButton(player: player) {
                    original = nil
                    draft = CuePoint(time: player.currentTime)
                    editing = true
                }
                ForEach(cues.points(for: player)) { point in row(point, cues: cues) }
            } else if failure == nil {
                ProgressView()
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .task {
            guard player.currentItem?.isInLibrary == true, !player.isPlayingTransientItem else { return }
            do {
                cues = try await CuePoints.load(for: player)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .alert("Cue Point", isPresented: $editing) {
            TextField("Name", text: $draft.name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                do {
                    try cues?.save(draft, in: player, replacing: original)
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
            }
            .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text(practiceTime(draft.time))
        }
    }

    private func row(_ point: CuePoint, cues: CuePoints) -> some View {
        HStack {
            Button {
                cues.jump(to: point, in: player)
            } label: {
                VStack(alignment: .leading) {
                    Text(point.name)
                    Text(practiceTime(point.time)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.format("Jump to %@", point.name))
            .accessibilityValue(spokenPracticeTime(point.time))
            Spacer()
            Menu {
                Button("Rename") {
                    original = point
                    draft = point
                    editing = true
                }
                Button("Delete", role: .destructive) {
                    do {
                        try cues.delete(point, in: player)
                        failure = nil
                    } catch {
                        failure = error.localizedDescription
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(L10n.format("Edit cue point %@", point.name))
        }
    }
}

private struct AddCuePointButton: View {
    let player: PlayerViewModel
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("Add Cue Point", systemImage: "plus") }
            .accessibilityIdentifier("addCuePoint")
            .disabled(player.currentTime >= player.duration)
    }
}

private func practiceTime(_ time: TimeInterval) -> String {
    Duration.seconds(time).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2, fractionalSecondsLength: 3)))
}

private func spokenPracticeTime(_ time: TimeInterval) -> String {
    Duration.seconds(time).formatted(.units(allowed: [.hours, .minutes, .seconds, .milliseconds], width: .wide))
}
