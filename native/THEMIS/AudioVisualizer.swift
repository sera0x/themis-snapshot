import AVFoundation
import CoreMedia
import Foundation

/// Live audio levels for the visualizer (from the spoti.pw / taurus mod:
/// the player background pulses with the bass, mids and highs).
///
/// Fed by the ONE combined tap in AudioTap.swift, which runs the
/// effects DSP and then calls `analyse` here on the processed buffer.
/// The buffer is split into three bands with one-pole filters (bass
/// < 250 Hz, mid 250 Hz–2 kHz, treble > 2 kHz). Levels are smoothed
/// (fast attack, slow release) and read by the UI on a timer. All work
/// in the tap callback is allocation-free: it runs on the real-time
/// audio thread.
final class AudioVisualizer: ObservableObject {
    static let shared = AudioVisualizer()

    /// Smoothed band levels 0...1, [bass, mid, treble]. Updated on the
    /// main thread by `tick()`; the tap only writes `pending`.
    @Published private(set) var bands: [Float] = [0, 0, 0]
    @Published private(set) var level: Float = 0

    private let lock = NSLock()
    private var pending: (Float, Float, Float, Float) = (0, 0, 0, 0)
    private var sampleRate: Double = 44100
    private var lp250: Double = 0
    private var lp2000: Double = 0
    private var timer: Timer?

    private init() {}

    /// Called by AudioTap when the combined tap's format is known:
    /// the band split below needs the real sample rate, and the
    /// one-pole filters start from silence on every track.
    func prepareTap(sampleRate: Double) {
        self.sampleRate = sampleRate
        lp250 = 0
        lp2000 = 0
    }

    func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    /// Publish the latest tap levels (main thread). Smoothing lives
    /// here, not in the audio callback.
    private func tick() {
        lock.lock()
        let (b, m, t, l) = pending
        lock.unlock()
        let attack: Float = 0.55
        let release: Float = 0.12
        var next = bands
        for (i, v) in [b, m, t].enumerated() {
            next[i] = v > next[i] ? next[i] + (v - next[i]) * attack : next[i] + (v - next[i]) * release
        }
        bands = next
        level = l > level ? level + (l - level) * attack : level + (l - level) * release
    }

    /// Split one buffer into bass / mid / treble energies. Runs on the
    /// audio thread: no allocation, no UI, just arithmetic. Called by
    /// AudioTap's combined tap, on the buffer AFTER the effects DSP.
    func analyse(bufferList: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard frames > 0 else { return }
        let sr = max(8000, sampleRate)
        let a250 = 1 - exp(-2 * Double.pi * 250 / sr)
        let a2000 = 1 - exp(-2 * Double.pi * 2000 / sr)
        var eLow: Double = 0, eMid: Double = 0, eHigh: Double = 0, eAll: Double = 0
        var count = 0
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let n = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            let samples = data.assumingMemoryBound(to: Float.self)
            for i in 0..<n {
                let x = Double(samples[i])
                lp250 += a250 * (x - lp250)
                lp2000 += a2000 * (x - lp2000)
                let low = lp250
                let mid = lp2000 - lp250
                let high = x - lp2000
                eLow += low * low
                eMid += mid * mid
                eHigh += high * high
                eAll += x * x
                count += 1
            }
            // Mono is enough for a visualizer; one channel drives it.
            break
        }
        guard count > 0 else { return }
        func norm(_ e: Double) -> Float {
            let rms = sqrt(e / Double(count))
            return Float(min(1, rms * 6))
        }
        lock.lock()
        pending = (norm(eLow), norm(eMid), norm(eHigh), norm(eAll))
        lock.unlock()
    }
}
