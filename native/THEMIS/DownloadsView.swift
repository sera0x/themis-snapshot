import SwiftUI
import Network

/// Posted when the system Low Data Mode state (NWPath.isConstrained)
/// changes, so Player can stop animated art at once without a restart.
extension Notification.Name {
    static let themisLowDataModeChanged = Notification.Name("themis.lowDataModeChanged")
    /// Posted when the Audio quality setting changes, so Player can
    /// re-run the motion load on the track already playing (1.17dp).
    static let themisDataSaverChanged = Notification.Name("themis.dataSaverChanged")
    /// Posted when the app's own Low Data toggle flips, so Player can
    /// re-run the motion load (1.17dr MotionGate -- before this the
    /// toggle had no observer, so flipping it did nothing until the
    /// next song).
    static let themisLowDataChanged = Notification.Name("themis.lowDataChanged")
}

/// Reachability, so the app can stop retrying a dead connection and
/// show the downloads instead.
@MainActor
@Observable
final class Connectivity {
    static let shared = Connectivity()
    var isOffline = false
    /// True on cellular / personal hotspot (a metered connection). Auto
    /// audio quality uses this to pick the data-saver stream.
    var isExpensive = false
    /// iOS system Low Data Mode (Settings -> Mobile Data -> Low Data
    /// Mode), from NWPath.isConstrained. This is the SYSTEM switch --
    /// not the app's own manual themis.lowData toggle (Player.lowDataOn).
    /// Player gates animated art on this, live.
    var isConstrained = false
    private let monitor = NWPathMonitor()
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.isOffline = path.status != .satisfied
                self?.isExpensive = path.isExpensive
                if self?.isConstrained != path.isConstrained {
                    self?.isConstrained = path.isConstrained
                    NotificationCenter.default.post(name: .themisLowDataModeChanged, object: nil)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "themis.connectivity"))
    }
}

/// The downloaded songs, as a playlist: playable from the local file,
/// no network needed. Shown from the Library card and from the offline
/// banner.
struct DownloadsView: View {
    @State private var downloads = DownloadStore.shared
    @State private var player = Player.shared
    @Environment(\.dismiss) private var dismiss

    private var tracks: [Track] {
        downloads.downloaded.map { item in
            Track(id: item.videoId, videoId: item.videoId, title: item.title,
                  artist: item.artist, album: nil, durationMs: item.durationMs,
                  thumbnail: nil, thumbnailHD: nil, reason: nil)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if tracks.isEmpty {
                    VStack(spacing: 12) {
                        WebIcon(name: .download_outline, size: 44)
                            .foregroundStyle(Theme.dim)
                        Text("No downloads yet")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text("Download a song from its … menu and it will be here, ready when you have no internet.")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.dim)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section(header: Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s") on this iPhone")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.dim)) {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, track in
                                Button {
                                    player.play(tracks, startAt: offset)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Text(track.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.text)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(track.artist)
                                            .font(.system(size: 13))
                                            .foregroundStyle(Theme.dim)
                                            .lineLimit(1)
                                        WebIcon(name: .download_outline, size: 16)
                                            .foregroundStyle(Theme.dim)
                                    }
                                }
                                .buttonStyle(PlainHit())
                                .trackMenu(track)
                            }
                            .onDelete { indexSet in
                                for idx in indexSet { downloads.remove(tracks[idx].videoId ?? "") }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .screenBackground()
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        WebIcon(name: .chevron_back, size: 20)
                            .foregroundStyle(Theme.text)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.white.opacity(0.06)))
                            .overlay(Circle().stroke(Theme.glassLine, lineWidth: 1))
                    }
                    .buttonStyle(PressScale(scale: 0.9))
                    .accessibilityLabel("Back")
                }
            }
            .navigationBarBackButtonHidden(true)
        }
    }
}
