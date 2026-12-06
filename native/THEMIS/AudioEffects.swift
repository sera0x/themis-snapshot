import AVFoundation
import CoreMedia

/// Audio effects for THEMIS, via MTAudioProcessingTap -- the ONLY way to
/// touch AVPlayer samples in real time. The tap is attached to the item's
/// AVMutableAudioMix BEFORE play; attaching it to a playing item rebuilds
/// the render chain and causes ~1s of audible dropout.
///
/// Installed by AudioTap (AudioTap.swift): ONE combined tap per item,
/// shared with the visualizer. An item has a single audioMix, so the
/// old installer here and the visualizer's installer overwrote each
/// other and the effects tap never ran (1.17df). The DSP itself
/// (TapState, below) is unchanged.
///
/// Effects (all in one tap, in order):
///  1. Crossfeed: a little of the other channel mixed in at a 1ms delay,
///     so headphones sound less hard-panned. Amount 0.3.
/// (du/151) Sing (vocal removal) and Reverb were REMOVED entirely: the
/// vocal pull-out was too weak on chopped/screwed vocals and the reverb
/// bled into every track.
///
/// The process callback is real-time: no allocation, no locks, no ARC.
/// State lives in a plain class allocated in the tap init, freed in the
/// finalize callback.
struct AudioEffectSettings {
    var crossfeed: Bool = false
    var crossfeedAmount: Float = 0.3

    static let defaultsKey = "themis.audioEffects"

    static func load() -> AudioEffectSettings {
        guard let d = UserDefaults.standard.dictionary(forKey: defaultsKey) else { return AudioEffectSettings() }
        var s = AudioEffectSettings()
        s.crossfeed = d["crossfeed"] as? Bool ?? false
        return s
    }

    func save() {
        UserDefaults.standard.set([
            "crossfeed": crossfeed,
        ], forKey: Self.defaultsKey)
    }

    var anyOn: Bool { crossfeed }
}

final class AudioEffects {
    static let shared = AudioEffects()
    var settings = AudioEffectSettings.load() {
        didSet { settings.save() }
    }

    /// NOTE (1.17df): the tap installer used to live here
    /// (`audioMix(for:)`), but an item has ONE audioMix and this
    /// installer and the visualizer's overwrote each other. The
    /// single combined installer is AudioTap (AudioTap.swift).

    /// Per-tap mutable state. The process callback touches only these
    /// fields, so it never allocates or locks.
    final class TapState {
        var settings: AudioEffectSettings
        var sampleRate: Double = 44100
        var channels: Int = 2
        // Crossfeed: 1ms delay line per channel.
        var xfeed: [[Float]] = []
        var xfeedPos: [Int] = []
        var xfeedLen: Int = 0

        init(settings: AudioEffectSettings) {
            self.settings = settings
        }

        func prepare(sampleRate: Double, channels: Int) {
            self.sampleRate = sampleRate
            self.channels = max(1, channels)
            xfeedLen = max(1, Int(0.001 * sampleRate))
            xfeed = (0..<self.channels).map { _ in [Float](repeating: 0, count: xfeedLen) }
            xfeedPos = [Int](repeating: 0, count: self.channels)
        }

        func process(_ ablPtr: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
            // (du/151) Live settings: refresh the snapshot from the shared
            // settings every buffer, so the crossfeed toggle moves the
            // sound mid-song instead of waiting for the next track. A
            // struct copy, no allocation, safe on the real-time thread
            // (the didSet only fires on write).
            settings = AudioEffects.shared.settings
            guard channels >= 1, frames > 0 else { return }
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            guard abl.count >= 1 else { return }
            let buf = abl[0]
            guard let mData = buf.mData else { return }
            let p = mData.assumingMemoryBound(to: Float.self)
            let isInterleaved = channels >= 2 && buf.mNumberChannels >= 2
            for f in 0..<frames {
                var l: Float, r: Float
                if isInterleaved {
                    l = p[f * 2]; r = p[f * 2 + 1]
                } else {
                    l = p[f]; r = l
                }
                // Crossfeed: a little of the other channel, 1ms late.
                if settings.crossfeed, channels >= 2 {
                    let a = settings.crossfeedAmount
                    let dl = xfeed[0][xfeedPos[0]]
                    let dr = xfeed[1][xfeedPos[1]]
                    xfeed[0][xfeedPos[0]] = l
                    xfeed[1][xfeedPos[1]] = r
                    xfeedPos[0] = (xfeedPos[0] + 1) % xfeedLen
                    xfeedPos[1] = (xfeedPos[1] + 1) % xfeedLen
                    l = l * (1 - a) + dr * a
                    r = r * (1 - a) + dl * a
                }
                if isInterleaved {
                    p[f * 2] = l; p[f * 2 + 1] = r
                } else {
                    p[f] = l
                }
            }
        }

    }
}
