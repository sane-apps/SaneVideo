import AVFoundation
import Foundation
@testable import SaneVideo
import Testing

@Suite("Playback State Tests")
@MainActor
struct PlaybackStateTests {
    @Test("First Play before a project reload keeps the playhead across edits and resets on a switch")
    func firstPlayThenEdit() async throws {
        let directory = try TestMedia.makeTempDirectory("Playhead")
        defer { try? FileManager.default.trashItem(at: directory, resultingItemURL: nil) }
        let url = directory.appendingPathComponent("fixture.mp4")
        try await TestMedia.writeVideo(to: url, width: 320, height: 240, fps: 30, frameCount: 120)
        let state = PlaybackState()
        defer { state.reset() }
        let clip = VideoClip(url: url, duration: CMTime(seconds: 4, preferredTimescale: 600), startTime: .zero)
        var project = VideoProject(name: "First")
        project.timeline.tracks = [Track(name: "Video", type: .video, clips: [clip], zIndex: 0)]
        let projects = ServiceContainer.shared.appState.projectState
        func play(_ project: VideoProject) {
            let previous = projects.currentProject
            defer { projects.currentProject = previous }
            projects.currentProject = project
            state.play()
        }
        func waitForPlayer(replacing previous: AVPlayer?) async throws {
            for _ in 0..<200 {
                if let player = state.player, player !== previous, player.currentItem?.status == .readyToPlay {
                    try await Task.sleep(for: .milliseconds(200))
                    return
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            Issue.record("Timed out waiting for the replacement player")
        }
        play(project)
        try await waitForPlayer(replacing: nil)
        state.pause()
        let two = CMTime(seconds: 2, preferredTimescale: 600)
        state.seek(to: two)
        try await Task.sleep(for: .milliseconds(200))
        let original = state.player
        var left = clip
        left.trimEnd = two
        var right = clip.copy(trimStart: two, trimEnd: clip.trimEnd)
        right.startTime = two
        project.timeline.tracks[0].clips = [left, right]
        state.loadProject(project)
        try await waitForPlayer(replacing: original)
        #expect(abs(state.currentTime.seconds - 2) < 0.1)
        let split = state.player
        project.timeline.tracks[0].clips = [clip]
        state.loadProject(project)
        play(project)
        try await waitForPlayer(replacing: split)
        #expect(state.isPlaying)
        #expect(state.currentTime.seconds >= 1.95)
        state.pause()
        let edited = state.player
        var other = VideoProject(name: "Second")
        other.timeline.tracks = project.timeline.tracks
        state.loadProject(other)
        try await waitForPlayer(replacing: edited)
        #expect(state.currentTime == .zero)
    }

    @Test("Play/pause toggles are ignored when no player is loaded")
    func togglePlayPauseWithNoPlayer() {
        let playbackState = PlaybackState()
        playbackState.play()
        #expect(!playbackState.isPlaying)
        playbackState.togglePlayPause()
        #expect(!playbackState.isPlaying)
    }

    @Test("Seek without a player still moves the playhead")
    func seekWithNoPlayerMovesPlayhead() {
        let playbackState = PlaybackState()
        let seekTime = CMTime(seconds: 5, preferredTimescale: 600)
        playbackState.seek(to: seekTime)
        #expect(playbackState.currentTime == seekTime)
    }

    @Test("Rewind past the start clamps to zero")
    func rewindClampsAtZero() {
        let playbackState = PlaybackState()
        playbackState.duration = CMTime(seconds: 10, preferredTimescale: 600)
        playbackState.currentTime = CMTime(seconds: 2, preferredTimescale: 600)
        playbackState.rewind(by: 5.0)
        #expect(playbackState.currentTime.seconds == 0)
    }

    @Test("Forward past the end clamps to the duration")
    func forwardClampsAtDuration() {
        let playbackState = PlaybackState()
        playbackState.duration = CMTime(seconds: 10, preferredTimescale: 600)
        playbackState.currentTime = CMTime(seconds: 8, preferredTimescale: 600)
        playbackState.forward(by: 5.0)
        #expect(abs(playbackState.currentTime.seconds - 10.0) < 0.001)
    }

    @Test("Unload resets all states")
    func unloadResetsState() {
        let playbackState = PlaybackState()
        playbackState.isPlaying = true
        playbackState.currentTime = CMTime(seconds: 5, preferredTimescale: 600)
        playbackState.duration = CMTime(seconds: 10, preferredTimescale: 600)

        playbackState.unload()

        #expect(!playbackState.isPlaying)
        #expect(playbackState.currentTime == .zero)
        #expect(playbackState.duration == .zero)
        #expect(playbackState.player == nil)
    }
}
