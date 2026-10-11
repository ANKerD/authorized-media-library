@preconcurrency import AVFoundation
import UniformTypeIdentifiers
import Synchronization

enum AirPlaySpeedAsset {
    @MainActor static func prepare(source: URL, rate: Double, sourceRange: CMTimeRange) async throws -> URL {
        guard (0.5...2).contains(rate), rate.isFinite else { throw URLError(.badURL) }
        let asset = AVURLAsset(url: source)
        let assetDuration = try await asset.load(.duration)
        let duration = sourceRange.duration
        guard duration.seconds.isFinite, duration.seconds > 0 else { throw URLError(.cannotDecodeContentData) }
        guard duration.seconds <= 10, sourceRange.start >= .zero, sourceRange.end <= assetDuration else { throw URLError(.badURL) }
        let tracks = try await asset.load(.tracks)
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: duration)
        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            try Task.checkCancellation()
            guard let copy = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw URLError(.cannotDecodeContentData)
            }
            try copy.insertTimeRange(sourceRange, of: track, at: .zero)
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
        do {
            try await withTaskCancellationHandler {
                try await export.export(to: output, as: video ? .mp4 : .m4a)
                try Task.checkCancellation()
            } onCancel: { export.cancelExport() }
            let result = AVURLAsset(url: output)
            let resultDuration = try await result.load(.duration).seconds
            guard resultDuration.isFinite, abs(resultDuration - duration.seconds / rate) < 0.5 else { throw URLError(.cannotDecodeContentData) }
            let exportedTracks = try await result.load(.tracks)
            for type in [AVMediaType.audio, .video] {
                guard exportedTracks.filter({ $0.mediaType == type }).count == tracks.filter({ $0.mediaType == type }).count else {
                    throw URLError(.cannotDecodeContentData)
                }
            }
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}

// Segments are generated only for HTTP requests, never by walking the whole asset.
actor AirPlaySpeedStream {
    let source: URL
    let rate: Double
    let duration: Double
    let video: Bool
    let audioLanguages: [String]
    let subtitleLanguages: [String]
    private let sourceDuration: CMTime
    private let segmentSeconds = 2.0
    private var position: Double
    private var stopped = false
    private var cached: [Int: [String: Data]] = [:]
    private var work: (Int, Task<[String: Data], Error>)?

    init(source: URL, rate: Double, position: Double) async throws {
        guard rate.isFinite, (0.5...2).contains(rate), position.isFinite, position >= 0 else { throw URLError(.badURL) }
        let asset = AVURLAsset(url: source)
        let sourceDuration = try await asset.load(.duration)
        let duration = sourceDuration.seconds
        let tracks = try await asset.load(.tracks)
        guard duration.isFinite, duration > 0 else { throw URLError(.cannotDecodeContentData) }
        self.source = source
        self.rate = rate
        self.duration = duration
        self.sourceDuration = sourceDuration
        self.position = position < duration - 0.5 ? position : 0
        video = tracks.contains { $0.mediaType == .video }
        var audioLanguages: [String] = [], subtitleLanguages: [String] = []
        for track in tracks where track.mediaType != .video {
            let tag = try await track.load(.extendedLanguageTag)
            let code = try await track.load(.languageCode)
            let language = tag ?? code ?? "und"
            if track.mediaType == .audio { audioLanguages.append(language) }
            else { subtitleLanguages.append(language) }
        }
        self.audioLanguages = audioLanguages
        self.subtitleLanguages = subtitleLanguages
    }

    func update(position: Double) {
        guard position.isFinite else { return }
        self.position = max(0, min(position, duration))
        cached = cached.filter { abs(Double($0.key) * segmentSeconds - self.position) <= 10 }
        if let work, Double(work.0 + 1) * segmentSeconds > self.position + 10 || Double(work.0 + 1) * segmentSeconds < self.position - segmentSeconds { work.1.cancel() }
    }

    func stop() { stopped = true; work?.1.cancel(); cached.removeAll() }

    func masterPlaylist() -> Data {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7"]
        for (index, language) in audioLanguages.enumerated() {
            lines.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"\(label(language, index: index))\",LANGUAGE=\"\(safe(language))\",DEFAULT=\(index == 0 ? "YES" : "NO"),AUTOSELECT=YES,URI=\"audio\(index)/media.m3u8\"")
        }
        for (index, language) in subtitleLanguages.enumerated() {
            lines.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"text\",NAME=\"\(label(language, index: index))\",LANGUAGE=\"\(safe(language))\",DEFAULT=NO,AUTOSELECT=YES,URI=\"text\(index)/media.m3u8\"")
        }
        lines.append("#EXT-X-STREAM-INF:BANDWIDTH=16000000" + (audioLanguages.isEmpty ? "" : ",AUDIO=\"audio\"") + (subtitleLanguages.isEmpty ? "" : ",SUBTITLES=\"text\""))
        lines.append(video ? "video/media.m3u8" : "audio0/media.m3u8")
        return Data(lines.joined(separator: "\n").utf8)
    }

    private func safe(_ value: String) -> String { value.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "") }
    private func label(_ language: String, index: Int) -> String { safe("\(Locale.current.localizedString(forLanguageCode: language) ?? language) (\(index + 1))") }

    func playlist(_ rendition: String) throws -> Data {
        guard isRendition(rendition) else { throw URLError(.badURL) }
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(Int(ceil(segmentSeconds / rate)))", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MEDIA-SEQUENCE:0"]
        for index in 0..<Int(ceil(duration / segmentSeconds)) {
            if index > 0 { lines.append("#EXT-X-DISCONTINUITY") }
            if !rendition.hasPrefix("text") { lines.append("#EXT-X-MAP:URI=\"init/\(index).mp4\"") }
            lines.append("#EXTINF:\(min(segmentSeconds, duration - Double(index) * segmentSeconds) / rate),")
            lines.append("segment/\(index).\(rendition.hasPrefix("text") ? "vtt" : "m4s")")
        }
        lines.append("#EXT-X-ENDLIST")
        return Data(lines.joined(separator: "\n").utf8)
    }

    private func isRendition(_ value: String) -> Bool {
        (video && value == "video") || audioLanguages.indices.contains(where: { value == "audio\($0)" }) || subtitleLanguages.indices.contains(where: { value == "text\($0)" })
    }

    func segment(_ index: Int, rendition: String, initialization: Bool) async throws -> Data {
        guard isRendition(rendition), !initialization || !rendition.hasPrefix("text"), index >= 0, Double(index) * segmentSeconds < duration else { throw URLError(.badURL) }
        let key = rendition + (initialization ? "/init" : "/segment")
        while true {
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            if let value = cached[index]?[key] { return value }
            let start = Double(index) * segmentSeconds
            let length = min(segmentSeconds, duration - start)
            // Include the segment end, not just its start, in the 10-second budget.
            if start + length > position + 10 {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            if let work {
                _ = try? await work.1.value
                try await Task.sleep(for: .milliseconds(1))
                continue
            }
            let source = source, rate = rate, sourceDuration = sourceDuration
            let next = Task {
                let startTime = CMTime(seconds: start, preferredTimescale: 60000)
                let endTime = CMTimeMinimum(sourceDuration, CMTime(seconds: start + length, preferredTimescale: 60000))
                let range = CMTimeRange(start: startTime, duration: CMTimeSubtract(endTime, startTime))
                let file = try await AirPlaySpeedAsset.prepare(source: source, rate: rate, sourceRange: range)
                defer { try? FileManager.default.removeItem(at: file) }
                var result = try await AirPlayFragment.make(file)
                let original = AVURLAsset(url: source)
                let textTracks = try await original.load(.tracks).filter { $0.mediaType != .video && $0.mediaType != .audio }
                for (index, track) in textTracks.enumerated() {
                    result["text\(index)/segment"] = try await AirPlayFragment.subtitles(original, track: track, range: range, rate: rate)
                }
                try Task.checkCancellation()
                return result
            }
            work = (index, next)
            do {
                let value = try await next.value
                work = nil
                guard !stopped else { throw CancellationError() }
                cached[index] = value
                print("Bjorn AirPlay segment: source=\(start)...\(start + length) playhead=\(position) ahead=\(max(0, start + length - position)) rate=\(rate)")
            } catch { work = nil; throw error }
        }
    }
}

private final class AirPlayFragment: NSObject, AVAssetWriterDelegate, Sendable {
    private let chunks = Mutex((Data(), Data()))

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType) {
        chunks.withLock { if segmentType == .initialization { $0.0.append(data) } else { $0.1.append(data) } }
    }

    static func make(_ file: URL) async throws -> [String: Data] {
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.load(.tracks)
        var result: [String: Data] = [:]
        var groups: [(String, [AVAssetTrack])] = []
        let videos = tracks.filter { $0.mediaType == .video }
        if !videos.isEmpty { groups.append(("video", videos)) }
        for (index, track) in tracks.filter({ $0.mediaType == .audio }).enumerated() { groups.append(("audio\(index)", [track])) }
        for (name, tracks) in groups {
            let (initialization, media) = try await fragment(asset, tracks: tracks)
            result[name + "/init"] = initialization
            result[name + "/segment"] = media
        }
        return result
    }

    private static func fragment(_ asset: AVAsset, tracks: [AVAssetTrack]) async throws -> (Data, Data) {
        let reader = try AVAssetReader(asset: asset)
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        let delegate = AirPlayFragment()
        writer.delegate = delegate
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = .indefinite
        var channels: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in tracks {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let format = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: format)
            input.transform = try await track.load(.preferredTransform)
            input.extendedLanguageTag = try await track.load(.extendedLanguageTag)
            guard reader.canAdd(output), writer.canAdd(input) else { throw URLError(.cannotDecodeContentData) }
            reader.add(output); writer.add(input); channels.append((output, input))
        }
        guard writer.startWriting(), reader.startReading() else { throw writer.error ?? reader.error ?? URLError(.cannotDecodeContentData) }
        writer.startSession(atSourceTime: .zero)
        do {
            while !channels.isEmpty {
                try Task.checkCancellation()
                for index in channels.indices.reversed() {
                    let (output, input) = channels[index]
                    guard input.isReadyForMoreMediaData else { continue }
                    if let sample = output.copyNextSampleBuffer() {
                        guard input.append(sample) else { throw writer.error ?? URLError(.cannotDecodeContentData) }
                    } else { input.markAsFinished(); channels.remove(at: index) }
                }
                guard writer.status != .failed, reader.status != .failed else { throw writer.error ?? reader.error ?? URLError(.cannotDecodeContentData) }
                await Task.yield()
            }
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? URLError(.cannotDecodeContentData) }
            return try delegate.chunks.withLock {
                guard !$0.0.isEmpty, !$0.1.isEmpty else { throw URLError(.cannotDecodeContentData) }
                return $0
            }
        } catch { reader.cancelReading(); writer.cancelWriting(); throw error }
    }

    static func subtitles(_ asset: AVAsset, track: AVAssetTrack, range: CMTimeRange, rate: Double) async throws -> Data {
        let formats = try await track.load(.formatDescriptions)
        guard let format = formats.first, CMFormatDescriptionGetMediaSubType(format) == kCMTextFormatType_3GText else {
            throw NSError(domain: "BjornAirPlay", code: 1, userInfo: [NSLocalizedDescriptionKey: "Formato de legenda não suportado no processamento local."])
        }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? URLError(.cannotDecodeContentData) }
        var text = "WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0\n\n"
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes) == noErr, bytes.count >= 2 else { throw URLError(.cannotDecodeContentData) }
            let length = Int(bytes[0]) * 256 + Int(bytes[1])
            guard length <= bytes.count - 2 else { throw URLError(.cannotDecodeContentData) }
            guard length > 0 else { continue }
            let payload = Data(bytes[2..<2 + length])
            let utf16 = payload.starts(with: [0xfe, 0xff]) || payload.starts(with: [0xff, 0xfe])
            guard let cue = String(data: payload, encoding: utf16 ? .utf16 : .utf8) else { throw URLError(.cannotDecodeContentData) }
            let originalStart = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let originalEnd = originalStart + CMSampleBufferGetDuration(sample).seconds
            let start = max(0, originalStart - range.start.seconds) / rate
            let end = min(range.duration.seconds, originalEnd - range.start.seconds) / rate
            guard start.isFinite, end.isFinite, end > start else { continue }
            text += "\(timestamp(start)) --> \(timestamp(end))\n\(cue)\n\n"
        }
        guard reader.status == .completed else { throw reader.error ?? URLError(.cannotDecodeContentData) }
        return Data(text.utf8)
    }

    private static func timestamp(_ seconds: Double) -> String {
        let ms = max(0, Int((seconds * 1000).rounded()))
        return String(format: "%02d:%02d:%02d.%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
