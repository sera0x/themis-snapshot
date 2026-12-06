import SwiftUI
import Observation

/// One place for what the floating top bar shows, so the tabs and the bar
/// never disagree about the current tab or the search text.
@Observable
final class Navigation {
    static let shared = Navigation()

    enum Tab: Hashable { case home, discover, search, library, you }

    var tab: Tab = .home
    var query = ""
    /// The Search tab's navigation path. The search field only shows on the
    /// Search page itself (the root); once an artist or album page is pushed
    /// on top of it, the field hides.
    var searchPath = NavigationPath()
    /// The Home tab's pushed detail pages (a Mix, a shelf). HomeView binds
    /// its NavigationStack to this, so the top bar knows when a detail is
    /// open and can show a back button instead of the settings gear.
    var homePath: [String] = []
    var showSettings = false
    /// Bumped when settings closes, so Library picks up imports and likes.
    var libraryVersion = 0
    /// A playlist (or other detail) is pushed on top of the Library tab.
    /// Set by the pushed page itself, on appear and disappear.
    var libraryPushed = false
    /// True when the current tab has a page pushed on top of it, so the
    /// floating top bar's gear would sit on the navigation back button.
    var isPushed: Bool {
        switch tab {
        case .home: return !homePath.isEmpty
        case .search: return !searchPath.isEmpty
        case .library: return libraryPushed
        default: return false
        }
    }

    /// Pop the current tab's pushed page. The top bar's back button calls
    /// this; it is the same height and position as the settings gear, so
    /// every pushed page gets a back button where the gear was.
    func goBack() {
        switch tab {
        case .home:
            if !homePath.isEmpty { homePath.removeLast() }
        case .search:
            if !searchPath.isEmpty { searchPath.removeLast() }
        default:
            break
        }
    }
}

/// The web player's fixed glass pill, rebuilt for the phone: settings on the
/// left, the global search in the middle, sync state and the profile on the
/// right. It floats over the page instead of taking a full navigation bar,
/// which is what the web does and what keeps the screen tall.
struct GlassTopBar: View {
    @State private var nav = Navigation.shared
    @State private var actions = ActionCenter.shared
    @State private var session = Session.shared
    @FocusState private var searchFocused: Bool

    // The web's top nav at phone width is a plain row, not a capsule:
    // the search field only on the Search page itself — not on an artist or
    // album page opened from the search results — the avatar on the right,
    // and the settings gear on the Home tab alone. The gear used to float
    // over every tab, where on a pushed page it sat right on the navigation
    // back button. The gradient scrim behind it is TopScrim.
    var body: some View {
        HStack(spacing: 8) {
            if nav.tab == .search && nav.searchPath.isEmpty && ActionCenter.shared.artist == nil {
                searchField
            } else if nav.isPushed {
                // A detail page is open: a BACK button, same 44pt circle
                // and same height as the settings gear, in its place.
                // The gear lives on the Home root page alone; it never
                // sits on top of a back button again.
                Button {
                    nav.goBack()
                } label: {
                    WebIcon(name: .chevron_back, size: 24)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .liquidGlass(Circle())
                        .modifier(PrismWarpGlass(shape: Circle(), wash: false))
                        .overlay { if !Theme.glass { Circle().stroke(Color.white.opacity(0.35), lineWidth: 1) } }
                        .contentShape(Circle())
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel("Back")
                Spacer(minLength: 0)
            } else if nav.tab == .home {
                Button {
                    searchFocused = false
                    nav.showSettings = true
                } label: {
                    WebIcon(name: .settings_outline, size: 24)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .liquidGlass(Circle())
                        .modifier(PrismWarpGlass(shape: Circle(), wash: false))
                        .overlay { if !Theme.glass { Circle().stroke(Color.white.opacity(0.35), lineWidth: 1) } }
                        .contentShape(Circle())
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel("Settings")
                Spacer(minLength: 0)
            } else {
                // No settings gear here: it lives on Home alone.
                Spacer(minLength: 0)
            }

            if nav.tab == .search && searchFocused {
                Button {
                    nav.query = ""
                    searchFocused = false
                    hideKeyboard()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.text)
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel("Cancel search")
            } else {
                Button {
                    nav.showSettings = true
                } label: {
                    avatar
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel("Your profile")
            }
        }
        .padding(.horizontal, 14)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            WebIcon(name: .search_outline, size: 18)
                .foregroundStyle(Theme.dim)
            TextField("Artists, Songs, Lyrics, and...", text: $nav.query)
                .focused($searchFocused)
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { searchFocused = false }
                    }
                }
                .onChange(of: actions.artist) { _, new in if new != nil { searchFocused = false } }
                .onChange(of: nav.searchPath) { _, _ in searchFocused = false }
                .font(.system(size: 14))
                .foregroundStyle(Theme.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onChange(of: nav.query) { _, _ in
                    if nav.tab != .search { nav.tab = .search }
                }
                .onSubmit {
                    if nav.tab != .search { nav.tab = .search }
                    searchFocused = false
                }
            if !nav.query.isEmpty {
                Button {
                    nav.query = ""
                    searchFocused = false
                    hideKeyboard()
                } label: {
                    WebIcon(name: .close_circle_outline, size: 18)
                        .foregroundStyle(Theme.dim)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .liquidGlass(Capsule())
        .modifier(PrismWarpGlass(shape: Capsule(), wash: false))
        .contentShape(Capsule())
        .onTapGesture {
            nav.tab = .search
            searchFocused = true
        }
    }

    private var avatar: some View {
        ZStack {
            Circle().fill(Color(red: 0x23 / 255, green: 0x23 / 255, blue: 0x26 / 255))
            if let picture = session.me?.picture, let url = URL(string: picture), !picture.isEmpty {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    initial
                }
            } else {
                initial
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.1), lineWidth: 1))
    }

    private var initial: some View {
        Text(String((session.me?.displayName ?? "?").prefix(1)).uppercased())
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Theme.text)
    }
}

/// The scrim behind the bar: page content dims out under the status bar
/// instead of running through the search text.
struct TopScrim: View {
    var body: some View {
        LinearGradient(
            colors: [Theme.bg, Theme.bg.opacity(0.94), Theme.bg.opacity(0.72), Theme.bg.opacity(0)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 118)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }
}
