import SwiftUI

/// Equaliser, the way the web has it: presets plus five bands. The gains are
/// saved on the phone; the web player already shapes sound with the same
/// bands, and the iPhone audio engine update wires these gains into playback.
struct EqualiserView: View {
    static let bands = ["60 Hz", "230 Hz", "910 Hz", "3.6 kHz", "14 kHz"]
    static let presets: [(name: String, gains: [Double])] = [
        ("Flat", [0, 0, 0, 0, 0]),
        ("Bass Boost", [5, 3, 0, -1, -2]),
        ("Treble Boost", [-2, -1, 0, 3, 5]),
        ("Vocal", [-2, 0, 4, 3, 0]),
        ("Dance", [4, 2, 0, 2, 4]),
        ("Acoustic", [3, 1, 0, 2, 3]),
    ]

    @State private var preset: String = UserDefaults.standard.string(forKey: "themis.eqPreset") ?? "Flat"
    @State private var gains: [Double] = (UserDefaults.standard.array(forKey: "themis.eqGains") as? [Double]) ?? [0, 0, 0, 0, 0]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Presets")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(Self.presets, id: \.name) { item in
                            Button {
                                preset = item.name
                                gains = item.gains
                                save()
                            } label: {
                                Text(item.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(preset == item.name ? Theme.bg : Theme.text)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(preset == item.name ? Theme.text : Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(PlainHit())
                        }
                    }

                    Text("Bands")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    VStack(spacing: 14) {
                        ForEach(Array(Self.bands.enumerated()), id: \.offset) { index, band in
                            HStack(spacing: 12) {
                                Text(band)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .frame(width: 56, alignment: .leading)
                                Slider(value: Binding(
                                    get: { gains[index] },
                                    set: { value in
                                        gains[index] = value
                                        preset = "Custom"
                                        save()
                                    }
                                ), in: -12...12, step: 1)
                                Text(gains[index] > 0 ? "+\(Int(gains[index]))" : "\(Int(gains[index]))")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.dim)
                                    .frame(width: 32, alignment: .trailing)
                            }
                        }
                    }
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))

                    Text("Saved on this phone. The web player already shapes sound with these bands; on iPhone the gains wire into playback with the audio engine update.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                }
                .padding(18)
            }
            .screenBackground()
            .navigationTitle("Equaliser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func save() {
        UserDefaults.standard.set(preset, forKey: "themis.eqPreset")
        UserDefaults.standard.set(gains, forKey: "themis.eqGains")
    }
}
