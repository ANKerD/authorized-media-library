"""Exercise production playback startup with local audio, without a server."""
import pathlib
import math
import struct
import subprocess
import sys
import tempfile
import wave

source = (pathlib.Path(__file__).parent / "Bjorn Client/Bjorn Client/ContentView.swift").read_text()
start = source[source.index("    private func startPlayer"):source.index("    private func tracePlayback")].replace("private func", "func", 1)
presentation = source[source.index("@MainActor\nprivate final class PlaybackPresentation"):source.index("\nstruct ContentView: View")]
harness = """
import Foundation
import AVFoundation
import Combine
""" + presentation + """
@MainActor private final class PlaybackWindow {
    var position = 0.0
    func update(position: Double) { self.position = position }
}
@MainActor private final class Host {
    var playbackTimeScale = 1.0
    var pendingSeek: Double?
    let airPlayFileServer = PlaybackWindow()
""" + start + """
}
@main struct Check {
    @MainActor static func main() async throws {
        for scenario in ["fresh", "completed", "interrupted"] {
        let item = AVPlayerItem(url: URL(string: CommandLine.arguments[1])!)
        let host = Host()
        let player = AVPlayer(playerItem: item)
        let presentation = PlaybackPresentation()
        presentation.observe(player)
        player.isMuted = true
        for _ in 0..<200 where item.status != .readyToPlay {
            precondition(item.status != .failed, "Local asset failed to load")
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(item.status == .readyToPlay, "Local asset never became ready")
        host.startPlayer(player, item: item, position: scenario == "completed" ? item.duration.seconds : 0, paused: false)
        if scenario == "interrupted" { player.seek(to: .zero, completionHandler: { _ in }) }
        for _ in 0..<200 where player.currentTime().seconds < 1 {
            precondition(item.status != .failed, "Local playback failed")
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(player.currentTime().seconds >= 1, "Local audio did not advance")
        precondition(player.currentTime().seconds < item.duration.seconds, "Completed media stayed at its end")
        for _ in 0..<100 where !presentation.isPlaying { try await Task.sleep(for: .milliseconds(20)) }
        precondition(presentation.isPlaying, "Playing media is displayed as paused")
        player.pause()
        for _ in 0..<100 where presentation.isPlaying { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!presentation.isPlaying, "Paused media is displayed as playing")
        player.play()
        for _ in 0..<100 where !presentation.isPlaying { try await Task.sleep(for: .milliseconds(20)) }
        precondition(presentation.isPlaying, "Native playback did not update the player controls")
        player.pause()
        if scenario == "fresh" {
            let replacement = AVPlayer(playerItem: AVPlayerItem(url: URL(string: CommandLine.arguments[1])!))
            presentation.observe(replacement)
            player.play()
            try await Task.sleep(for: .milliseconds(250))
            precondition(replacement.rate == 0 && !presentation.isPlaying, "An old player changed the current player state")
            player.pause()
        }
        player.replaceCurrentItem(with: nil)
        print("PASS playback and play/pause state: \(scenario)")
        }
    }
}
"""
if len(sys.argv) > 2:
    raise SystemExit("Usage: python3 ios/check-audio-playback.py [/path/to/local/audio.m4a]")
with tempfile.TemporaryDirectory(prefix="bjorn-audio-check-") as directory:
    swift = pathlib.Path(directory) / "Check.swift"
    binary = pathlib.Path(directory) / "check"
    swift.write_text(harness)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(swift), "-o", str(binary)], check=True)
    audio = sys.argv[1] if len(sys.argv) == 2 and sys.argv[1].startswith(("http://", "https://")) else (pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else pathlib.Path(directory) / "tone.wav").as_uri()
    if len(sys.argv) == 1:
        with wave.open(str(pathlib.Path(directory) / "tone.wav"), "wb") as output:
            output.setparams((1, 2, 44100, 0, "NONE", "not compressed"))
            output.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * n / 44100))) for n in range(44100 * 3)))
    subprocess.run([str(binary), str(audio)], check=True)
