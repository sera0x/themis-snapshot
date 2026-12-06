import SwiftUI

/// The Translate / Meanings switches for the lyrics panel. They used to
/// live as pills on the panel itself; the user asked for them in the
/// Now Playing three-dot (...) pop-up instead, so the state is shared
/// between the panel (which reads it) and the action sheet (which
/// toggles it). Translation is off until asked -- most of the catalogue
/// is already English. Meanings are on by default.
/// The languages Translate lyrics can target. The server takes the
/// language name (Groq `target_lang`, default English) and caches per
/// language, so every name here must be short (the /lyrics `translate`
/// param is max 10 chars -- "Portuguese" is exactly 10). Nigerian
/// languages are in the list because that is where the user listens.
enum TranslateLanguage: String, CaseIterable, Identifiable {
    case english = "English"
    case spanish = "Spanish"
    case french = "French"
    case portuguese = "Portuguese"
    case german = "German"
    case italian = "Italian"
    case japanese = "Japanese"
    case korean = "Korean"
    case yoruba = "Yoruba"
    case igbo = "Igbo"
    case hausa = "Hausa"
    case pidgin = "Pidgin"
    var id: String { rawValue }
}

@MainActor
@Observable
final class LyricsSettings {
    static let shared = LyricsSettings()
    private static let languageKey = "themis.translateLanguage"
    var translateOn = false
    var meaningsOn = true
    /// The language Translate lyrics targets. Remembered in UserDefaults
    /// so the choice survives a force-close and is the default next time.
    /// Stored, not computed: @Observable only publishes changes to
    /// stored properties, so this used to be a computed UserDefaults
    /// wrapper -- tapping a language wrote the value but no view was
    /// told, the chip highlight never moved and the lyrics panel's
    /// onChange only fired on an incidental re-render, so the tap
    /// looked dead for seconds. As a stored property the setter
    /// publishes at once, the highlight moves and the panel reloads
    /// in the new language.
    var translateLanguage: String = UserDefaults.standard.string(forKey: LyricsSettings.languageKey) ?? TranslateLanguage.english.rawValue {
        didSet { UserDefaults.standard.set(translateLanguage, forKey: Self.languageKey) }
    }
}

/// Does this track actually have lyrics? The /lyrics endpoint is the
/// source of truth: a track has lyrics when the payload is available
/// and has timed lines or plain text. The Translate lyrics, Meanings
/// and Share lyrics rows in the three-dot menu consult this, so the
/// user never taps one of them on a track that has none. Results are
/// cached per video id for the session, so opening the sheet twice
/// does not fetch twice; the lyrics panel publishes its own result
/// too, so a track whose lyrics are already on screen is instant.
@MainActor
@Observable
final class LyricsAvailability {
    static let shared = LyricsAvailability()

    enum State {
        case unknown
        case hasLyrics
        case noLyrics
    }

    private var cache: [String: State] = [:]

    func state(for track: Track) -> State {
        guard let vid = track.videoId else { return .noLyrics }
        return cache[vid] ?? .unknown
    }

    func record(videoId: String, hasLyrics: Bool) {
        cache[videoId] = hasLyrics ? .hasLyrics : .noLyrics
    }

    /// Ask the server once per track (cached after). A failed fetch
    /// stays unknown -- the rows show disabled, never a wrong answer.
    func check(track: Track) async {
        guard let vid = track.videoId else { return }
        guard cache[vid] == nil else { return }
        do {
            let payload = try await API.shared.lyrics(
                videoId: vid, title: track.title, artist: track.artist,
                durationMs: track.durationMs ?? 0)
            let text = (payload.plain ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            record(videoId: vid, hasLyrics: payload.available && (!payload.lines.isEmpty || !text.isEmpty))
        } catch {
            // Stay unknown; the menu rows stay disabled.
        }
    }
}
