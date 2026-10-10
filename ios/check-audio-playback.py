"""Exercise the production audio tap with a local file, without a server."""
import pathlib
import math
import struct
import subprocess
import sys
import tempfile
import wave

source = (pathlib.Path(__file__).parent / "Bjorn Client/Bjorn Client/ContentView.swift").read_text()
meter = source[source.index("private final class AudioLevelMeter"):source.index("private struct PendingBulkDownload")]
install = source[source.index("    private func installAudioMeter"):source.index("    private func savePosition")]
install = install.replace("private func", "func", 1)
harness = """
import Foundation
import AVFoundation
import MediaToolbox
import Combine
""" + meter + """
@MainActor private final class Host {
    let audioMeter = AudioLevelMeter()
""" + install + """
}
@main struct Check {
    @MainActor static func main() async throws {
        let item = AVPlayerItem(url: URL(fileURLWithPath: CommandLine.arguments[1]))
        var host: Host? = Host()
        host!.installAudioMeter(on: item)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            if finished { player.play() }
        }
        for _ in 0..<100 where item.audioMix == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let tap = item.audioMix?.inputParameters.first?.audioTapProcessor else {
            fatalError("Audio tap was not installed")
        }
        precondition(Int(bitPattern: MTAudioProcessingTapGetStorage(tap)) != 0, "Audio tap storage was never initialized")
        host = nil // The tap must own its meter until finalization.
        for _ in 0..<200 where player.currentTime().seconds < 1 {
            precondition(item.status != .failed, "Local playback failed")
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(player.currentTime().seconds >= 1, "Local audio did not advance")
        player.pause()
        player.replaceCurrentItem(with: nil)
        print("PASS local audio advances with production visualizer tap; tap storage survives view lifetime")
    }
}
"""
if len(sys.argv) > 2:
    raise SystemExit("Usage: python3 ios/check-audio-playback.py [/path/to/local/audio.m4a]")
with tempfile.TemporaryDirectory(prefix="bjorn-audio-check-") as directory:
    swift = pathlib.Path(directory) / "Check.swift"
    binary = pathlib.Path(directory) / "check"
    swift.write_text(harness)
    subprocess.run(["swiftc", "-parse-as-library", str(swift), "-o", str(binary)], check=True)
    audio = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else pathlib.Path(directory) / "tone.wav"
    if len(sys.argv) == 1:
        with wave.open(str(audio), "wb") as output:
            output.setparams((1, 2, 44100, 0, "NONE", "not compressed"))
            output.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * n / 44100))) for n in range(44100 * 3)))
    subprocess.run([str(binary), str(audio)], check=True)
