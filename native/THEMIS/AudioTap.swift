import AVFoundation
import CoreMedia
import Foundation

/// The ONE installer of MTAudioProcessingTap for every AVPlayerItem that
/// plays. (1.17df: Sing / reverb / crossfeed never ran.)
///
/// Why one installer: an AVPlayerItem has ONE audioMix. The old code had
/// two installers -- `AudioEffects.audioMix(for:)` set the effects tap on
/// the item, then `AudioVisualizer.attach(to:)` built a NEW mix with only
/// the visualizer tap and overwrote it, so the effects tap was discarded
/// and never ran. The warm-up / crossfade paths never set an audioMix at
/// all. Two taps also cannot coexist on one track: only one
/// MTAudioProcessingTap can be attached per audio-track input parameter.
/// So the effects DSP and the visualizer metering now share ONE tap.
///
/// The tap is installed on EVERY item that plays, in ALL paths
/// (Player.setCurrentItem, the warm-up installs, the fresh item built in
/// beginCrossfade) via `AudioTap.attach(to:on:)`. It is installed ALWAYS
/// -- the visualizer needs it on every track, even when no effect is on.
/// The effects DSP inside the process callback reads the settings
/// snapshotted at tap creation, so toggling an effect takes hold on the
/// NEXT track, not the current one (same as before).
///
/// Staleness: `attach` captures the player's currentItem synchronously.
/// The poll (a fresh URL item has no audio track until its asset loads)
/// can take up to 20s, and the user may have skipped by then, so the
/// install is skipped unless the item is still the player's currentItem
/// -- or the player still holds whatever it held at attach time (the
/// setCurrentItem path attaches BEFORE replaceCurrentItem runs, so the
/// item is not current yet at attach time).
enum AudioTap {
    /// Attach the combined effects + visualizer tap to `item`, which
    /// plays (or will play) on `player`. Pass the concrete AVPlayer
    /// instance, not Player's computed `player` / `idlePlayer`: the
    /// active/idle roles swap at crossfade time, the object does not.
    static func attach(to item: AVPlayerItem, on player: AVPlayer) {
        let itemAtAttach = player.currentItem
        Task { @MainActor in
            var assetTrack: AVAssetTrack?
            // A remote asset on a slow network takes a while to expose
            // its tracks; 10s was not enough on 3G, so the tap never
            // installed and the bars stayed flat. Poll for up to 20s.
            for _ in 0..<200 {
                if let t = item.tracks.first(where: { $0.assetTrack?.mediaType == .audio }) {
                    assetTrack = t.assetTrack
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let assetTrack else { return }
            // Skip a stale item: replaced on this player after attach
            // (skip / resolve-swap). Do NOT skip idle-player items --
            // warm-up items sit on the idle player and need the tap
            // BEFORE they become active via crossfade.
            guard player.currentItem === item || player.currentItem === itemAtAttach else { return }
            install(on: item, track: assetTrack)
            AudioVisualizer.shared.startTimer()
        }
    }

    /// Taps retained here so a tap can never die with its creating
    /// scope: the audio mix is documented to hold the tap, but the old
    /// effects path relied on that alone and never ran, so this is belt
    /// and braces. Bounded: the oldest taps belong to long-dead items.
    private static var liveTaps: [MTAudioProcessingTap] = []

    private static func install(on item: AVPlayerItem, track: AVAssetTrack) {
        // Snapshot the settings at tap creation: a change takes effect
        // on the next track, not the current one.
        let state = AudioEffects.TapState(settings: AudioEffects.shared.settings)
        let clientInfo = UnsafeMutableRawPointer(Unmanaged.passRetained(state).toOpaque())
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: tapUnprepare,
            process: tapProcess
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks,
            kMTAudioProcessingTapCreationFlag_PreEffects, &tap
        )
        guard status == noErr, let tap else {
            Unmanaged<AudioEffects.TapState>.fromOpaque(clientInfo).release()
            return
        }
        liveTaps.append(tap)
        if liveTaps.count > 8 { liveTaps.removeFirst(liveTaps.count - 8) }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
    }

    // MARK: - Tap callbacks (C, no Swift captures; TapState via clientInfo)

    private static let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
        tapStorageOut.pointee = clientInfo
    }

    private static let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
        let info = MTAudioProcessingTapGetStorage(tap)
        Unmanaged<AudioEffects.TapState>.fromOpaque(info).release()
    }

    private static let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
        let state = Unmanaged<AudioEffects.TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        let fmt = format.pointee
        state.prepare(sampleRate: fmt.mSampleRate, channels: Int(fmt.mChannelsPerFrame))
        AudioVisualizer.shared.prepareTap(sampleRate: fmt.mSampleRate)
    }

    private static let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { _ in }

    /// In order: pull the source audio (propagating the framesOut /
    /// flagsOut it returns), apply the effects DSP to those frames,
    /// then run the visualizer analysis on the PROCESSED buffer, so the
    /// bars follow what is actually heard.
    private static let tapProcess: MTAudioProcessingTapProcessCallback = {
        tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
        let state = Unmanaged<AudioEffects.TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        var framesOut = CMItemCount(0)
        var flagsOutValue = MTAudioProcessingTapFlags(0)
        let status = MTAudioProcessingTapGetSourceAudio(
            tap, numberFrames, bufferListInOut, &flagsOutValue, nil, &framesOut
        )
        numberFramesOut.pointee = framesOut
        flagsOut.pointee = flagsOutValue
        guard status == noErr, framesOut > 0 else { return }
        state.process(bufferListInOut, frames: Int(framesOut))
        AudioVisualizer.shared.analyse(bufferList: bufferListInOut, frames: Int(framesOut))
    }
}
