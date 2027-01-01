import AudioToolbox
import CryptoKit
import Foundation
import SwiftData

nonisolated struct CuePoint: Identifiable, Equatable, Codable {
    let id: UUID
    let time: TimeInterval
    var name: String

    init(time: TimeInterval, name: String = "") {
        id = UUID()
        self.time = time
        self.name = name
    }
}

/// The sheet belongs to the item. A source check keeps a replacement at the same URL from
/// inheriting marks. Hash the encoded audio because tags move and change, and AAC decoders can differ
/// slightly in the least significant bits of Float PCM on successive reads.
nonisolated private struct CueSheet: Codable {
    let source: Data
    var points: [CuePoint]
}

@MainActor
struct CuePoints {
    private let target: MediaFileTarget
    private let generation: UInt64
    private let source: Data
    private let initialData: Data?

    private static let limiter = FileSystemWorkLimiter(limit: 2)

    static func load(for player: PlayerViewModel) async throws -> CuePoints {
        guard player.canPractice, let target = player.playbackTarget, target.item.isInLibrary,
              !player.isPlayingTransientItem else { throw CancellationError() }
        let generation = player.playbackGeneration
        let initialData = target.item.cuePointData
        let url = try await player.libraryService.playbackURL(for: target)
        let stop = FileWorkStopSignal()
        let source = try await withTaskCancellationHandler {
            try await FileSystemWorkQueue.runCancellable(limiter: limiter) { [ref = target.reference] in
                Result { try signature(url: url, reference: ref, stop: stop) }
            }.get()
        } onCancel: {
            stop.request()
        }
        let cues = CuePoints(target: target, generation: generation, source: source, initialData: initialData)
        guard !Task.isCancelled, cues.isCurrent(for: player) else { throw CancellationError() }
        return cues
    }

    private nonisolated static func signature(
        url: URL, reference: MediaFileReference, stop: FileWorkStopSignal
    ) throws -> Data {
        guard !stop.isRequested else { throw CancellationError() }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let version = AudioFileVersion(url) else { throw CocoaError(.fileReadNoSuchFile) }
        let readable = try ExtendedAudioSource.readableFile(for: url)
        defer { readable.release() }
        var handle: AudioFileID?
        guard AudioFileOpenURL(readable.url as CFURL, .readPermission, 0, &handle) == noErr,
              let file = handle else { throw CocoaError(.fileReadCorruptFile) }
        defer { AudioFileClose(file) }
        var length: UInt64 = 0
        var size = UInt32(MemoryLayout.size(ofValue: length))
        guard AudioFileGetProperty(file, kAudioFilePropertyAudioDataByteCount, &size, &length) == noErr,
              length > 0, length <= Int64.max else { throw CocoaError(.fileReadCorruptFile) }
        var hash = SHA256()
        hash.update(data: reference.bookmarkData)
        hash.update(data: Data("\(reference.id)|\(reference.fileName)|\(length)".utf8))
        var format = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout.size(ofValue: format))
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &format) == noErr else {
            throw CocoaError(.fileReadCorruptFile)
        }
        hash.update(data: Data("|\(format.mSampleRate)|\(format.mFormatID)|\(format.mFormatFlags)|".utf8))
        hash.update(data: Data("\(format.mChannelsPerFrame)|\(format.mBitsPerChannel)|".utf8))
        try hashPayload(file: file, length: Int64(length), hash: &hash, stop: stop)
        guard version == AudioFileVersion(url) else { throw CocoaError(.fileReadUnknown) }
        return Data(hash.finalize())
    }

    private nonisolated static func hashPayload(
        file: AudioFileID, length: Int64, hash: inout SHA256, stop: FileWorkStopSignal
    ) throws {
        var buffer = [UInt8](repeating: 0, count: Int(min(256 * 1024, length)))
        var offset: Int64 = 0
        while offset < length {
            guard !stop.isRequested else { throw CancellationError() }
            let requested = UInt32(min(length - offset, Int64(buffer.count)))
            var bytes = requested
            let status = AudioFileReadBytes(file, false, offset, &bytes, &buffer)
            guard status == noErr || status == kAudioFileEndOfFileError, bytes > 0, bytes <= requested else {
                throw CocoaError(.fileReadCorruptFile)
            }
            buffer.withUnsafeBytes {
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(Int(bytes))))
            }
            offset += Int64(bytes)
        }
    }

    func isCurrent(for player: PlayerViewModel) -> Bool {
        player.playbackGeneration == generation && player.currentItem === target.item &&
            target.matchesItem && target.item.isInLibrary && player.canPractice
    }

    private func read() throws -> [CuePoint] {
        guard let data = target.item.cuePointData else { return [] }
        let sheet = try JSONDecoder().decode(CueSheet.self, from: data)
        if sheet.source == source { return sheet.points }
        // A replacement may supersede the original sheet, but never one saved by a newer editor.
        guard data == initialData else { throw CancellationError() }
        return []
    }

    func points(for player: PlayerViewModel) -> [CuePoint] {
        guard isCurrent(for: player) else { return [] }
        return ((try? read()) ?? []).filter { $0.time >= 0 && $0.time < player.duration }
    }

    func jump(to point: CuePoint, in player: PlayerViewModel) {
        guard points(for: player).contains(point) else { return }
        player.seek(to: point.time)
    }

    func save(_ point: CuePoint, in player: PlayerViewModel, replacing old: CuePoint? = nil) throws {
        var point = point
        point.name = point.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !point.name.isEmpty, point.time >= 0, point.time < player.duration else {
            throw CocoaError(.coderInvalidValue)
        }
        try update(player) { points in
            if let old {
                guard old.id == point.id, let index = points.firstIndex(of: old) else { throw CancellationError() }
                points[index] = point
            } else if !points.contains(where: { $0.id == point.id }) {
                points.append(point)
                points.sort { $0.time < $1.time }
            }
        }
    }

    func delete(_ point: CuePoint, in player: PlayerViewModel) throws {
        try update(player) { points in
            guard let index = points.firstIndex(of: point) else { throw CancellationError() }
            points.remove(at: index)
        }
    }

    private func update(_ player: PlayerViewModel, change: (inout [CuePoint]) throws -> Void) throws {
        guard isCurrent(for: player), let context = target.item.modelContext else { throw CancellationError() }
        var points = try read()
        try change(&points)
        let previous = target.item.cuePointData
        target.item.cuePointData = points.isEmpty ? nil : try JSONEncoder().encode(
            CueSheet(source: source, points: points)
        )
        do {
            try context.save()
        } catch {
            target.item.cuePointData = previous
            throw error
        }
    }
}
