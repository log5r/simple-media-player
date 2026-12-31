//
//  SimpleMediaPlayerApp.swift
//  SimpleMediaPlayer
//
//  Created by Judau on 2026/07/04.
//

import Foundation
import SwiftData
import SwiftUI

@main
struct SimpleMediaPlayerApp: App {
    @State private var libraryService: LibraryService
    @State private var player: PlayerViewModel
    // WindowGroup can create multiple scenes. All of them control this one local session.
    private let nowPlaying = NowPlayingPublisher()
    @State private var isImporterPresented = false
    @State private var libraryPreparation: LibraryPreparation
    // Read in the App, this is the aggregate of all scenes: background only when every scene is.
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BundledFontRegistry.registerFonts()
        #if os(macOS)
        TextEditingKeyRouting.install()
        #endif
        #if DEBUG
        let libraryService = MetadataEditabilityUITestFixture.makeLibraryService()
        #else
        let libraryService = LibraryService()
        #endif
        let player = PlayerViewModel(libraryService: libraryService)
        _libraryPreparation = State(initialValue: LibraryPreparation(open: {
            try await Self.openLibrary(using: libraryService)
        }, resumeFileRemovals: { container in
            libraryService.resumePendingFileRemovals(in: container)
            Task(priority: .utility) {
                await libraryService.restoreAnalysisSummaries(in: container)
                // Restored features can change the ranking without changing the song count.
                player.similarityRevision &+= 1
            }
        }))
        _libraryService = State(initialValue: libraryService)
        #if DEBUG && os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-muted-video") { player.setVolume(0) }
        #endif
        _player = State(initialValue: player)
        player.nowPlayingPublisher = nowPlaying
    }

    #if DEBUG
    private static var failNextTestOpen = ProcessInfo.processInfo.arguments.contains("--ui-testing-fail-open-once")
    #endif

    private static func openLibrary(using service: LibraryService) async throws -> ModelContainer {
        let isMultipleSelectionUITest = ProcessInfo.processInfo.arguments.contains("--ui-testing-multiple-selection")
        #if DEBUG
        if isMultipleSelectionUITest && failNextTestOpen {
            failNextTestOpen = false
            throw CocoaError(.fileReadNoPermission)
        }
        #endif
        #if DEBUG && os(iOS)
        let isPhoneLayoutUITest = ProcessInfo.processInfo.arguments.contains("--ui-testing-phone-layout")
        #else
        let isPhoneLayoutUITest = false
        #endif
        let inMemory = isMultipleSelectionUITest || isPhoneLayoutUITest
        let container = try await FileSystemWorkQueue.run(qos: .userInitiated) {
            Result {
                let schema = LibrarySchema.make()
                let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
                let container = try ModelContainer(for: schema, configurations: [configuration])
                if !inMemory {
                    try MetadataBackup.recover(in: service.mediaDirectoryURL(), context: ModelContext(container))
                    MusicLibraryTemporaryFiles.removeLeftoversInBackground()
                }
                return container
            }
        }.get()
        if isMultipleSelectionUITest { try insertTestTracks(in: ModelContext(container)) }
        #if DEBUG && os(iOS)
        if isPhoneLayoutUITest { try PhoneLayoutUITestFixture.insert(into: container.mainContext) }
        #endif
        return container
    }

    private static func insertTestTracks(in context: ModelContext) throws {
        let mediaCountArgument = ProcessInfo.processInfo.arguments.first {
            $0.hasPrefix("--ui-testing-media-count=")
        }
        let requestedMediaCount = mediaCountArgument.flatMap {
            Int($0.dropFirst("--ui-testing-media-count=".count))
        }
        let mediaCount = max(requestedMediaCount ?? 10, 1)

        for index in 1...mediaCount {
            let item = MediaItem(
                title: "UI Test Track \(index)",
                artist: "UI Test Artist",
                album: "UI Test Album",
                duration: TimeInterval(index * 10),
                isVideo: false,
                bookmarkData: Data(),
                addedAt: Date(timeIntervalSince1970: TimeInterval(index)),
                fileName: "ui-test-\(index).mp3"
            )
            #if DEBUG
            try MetadataEditabilityUITestFixture.prepareSaveFile(for: item, index: index)
            #endif
            context.insert(item)
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-artwork") {
            try ArtworkUITestFixture.addArtwork(in: context)
        }
        try context.save()
    }

    var body: some Scene {
        WindowGroup {
            LibraryPreparationView(preparation: libraryPreparation) {
                ContentView(
                    libraryService: libraryService,
                    player: player,
                    isImporterPresented: $isImporterPresented
                )
            }
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 720)
        #endif
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Not `!= .active`: an inactive scene can still be visible, so its visualizer keeps running.
            // A macOS window behind another app stays active; one hidden with the app is in the background.
            player.setInBackground(phase == .background)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Import...") {
                    isImporterPresented = true
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(libraryPreparation.readyContainer == nil)
            }

            MediaInfoCommands()
            AACVersionCommands()
            AppMenuCommands(player: player)
        }

        #if os(macOS)
        WindowGroup("Artwork", id: ArtworkPreviewWindow.sceneID, for: UUID.self) { $itemID in
            LibraryPreparationView(preparation: libraryPreparation) {
                ArtworkPreviewWindow(itemID: itemID)
            }
        }
        .defaultSize(width: 640, height: 640)
        .windowResizability(.contentMinSize)
        #endif
    }
}
