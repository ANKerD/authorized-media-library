import AVFoundation

enum AirPlaySpeedAsset {
    static func prepare(source: URL, rate: Double) async throws -> URL {
        guard (0.5...2).contains(rate), rate.isFinite else { throw URLError(.badURL) }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, duration.seconds > 0 else { throw URLError(.cannotDecodeContentData) }
        let tracks = try await asset.load(.tracks)
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: duration)
        let timedText = tracks.filter { $0.mediaType != .video && $0.mediaType != .audio }
        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            try Task.checkCancellation()
            guard let copy = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw URLError(.cannotDecodeContentData)
            }
            try copy.insertTimeRange(range, of: track, at: .zero)
            copy.preferredTransform = try await track.load(.preferredTransform)
            copy.extendedLanguageTag = try await track.load(.extendedLanguageTag)
        }
        composition.scaleTimeRange(range, toDuration: CMTimeMultiplyByFloat64(duration, multiplier: 1 / rate))
        let video = tracks.contains { $0.mediaType == .video }
        guard let export = AVAssetExportSession(asset: composition, presetName: video ? AVAssetExportPresetHighestQuality : AVAssetExportPresetAppleM4A) else {
            throw URLError(.cannotDecodeContentData)
        }
        export.audioTimePitchAlgorithm = .spectral
        export.shouldOptimizeForNetworkUse = true
        if let track = tracks.first(where: { $0.mediaType == .video }) {
            // Retiming must not double the frame rate beyond the source H.264 level.
            let frameRate = try await track.load(.nominalFrameRate)
            let videoComposition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: composition)
            videoComposition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            videoComposition.frameDuration = CMTime(seconds: 1 / Double(frameRate.isFinite && frameRate > 0 ? frameRate : 30), preferredTimescale: 60000)
            export.videoComposition = videoComposition
        }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("bjorn-airplay-\(UUID().uuidString)").appendingPathExtension(video ? "mp4" : "m4a")
        let muxed = output.deletingPathExtension().appendingPathExtension("subtitles.mp4")
        var resultURL = output
        do {
            try await withTaskCancellationHandler {
                try await export.export(to: output, as: video ? .mp4 : .m4a)
                try Task.checkCancellation()
            } onCancel: { export.cancelExport() }
            if !timedText.isEmpty {
                // The encoding presets discard timed text; passthrough preserves its retimed samples.
                let encoded = AVURLAsset(url: output)
                let encodedDuration = try await encoded.load(.duration)
                let mux = AVMutableComposition()
                for track in try await encoded.load(.tracks) {
                    guard let copy = mux.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw URLError(.cannotDecodeContentData) }
                    try copy.insertTimeRange(CMTimeRange(start: .zero, duration: encodedDuration), of: track, at: .zero)
                    copy.preferredTransform = try await track.load(.preferredTransform)
                    copy.extendedLanguageTag = try await track.load(.extendedLanguageTag)
                }
                for track in timedText {
                    guard let copy = mux.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw URLError(.cannotDecodeContentData) }
                    try copy.insertTimeRange(range, of: track, at: .zero)
                    copy.extendedLanguageTag = try await track.load(.extendedLanguageTag)
                    copy.scaleTimeRange(range, toDuration: CMTimeMultiplyByFloat64(duration, multiplier: 1 / rate))
                }
                guard let remux = AVAssetExportSession(asset: mux, presetName: AVAssetExportPresetPassthrough) else { throw URLError(.cannotDecodeContentData) }
                remux.shouldOptimizeForNetworkUse = true
                try await withTaskCancellationHandler {
                    try await remux.export(to: muxed, as: .mp4)
                    try Task.checkCancellation()
                } onCancel: { remux.cancelExport() }
                resultURL = muxed
                try? FileManager.default.removeItem(at: output)
            }
            let result = AVURLAsset(url: resultURL)
            let resultDuration = try await result.load(.duration).seconds
            guard resultDuration.isFinite, abs(resultDuration - duration.seconds / rate) < 0.5 else { throw URLError(.cannotDecodeContentData) }
            let exportedTracks = try await result.load(.tracks)
            for type in [AVMediaType.audio, .video, .subtitle, .text, .closedCaption] {
                guard exportedTracks.filter({ $0.mediaType == type }).count == tracks.filter({ $0.mediaType == type }).count else {
                    throw URLError(.cannotDecodeContentData)
                }
            }
            try Task.checkCancellation()
            return resultURL
        } catch {
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.removeItem(at: muxed)
            throw error
        }
    }
}
