import SwiftUI
import UniformTypeIdentifiers

/// Import Spotify history, the way the web does it: Spotify mails you an
/// "Extended streaming history" ZIP, you unzip it in Files, then pick one of
/// the Streaming_History_*.json files here and THEMIS merges it in.
struct SpotifyHistoryImportView: View {
    @State private var showPicker = false
    @State private var result: String?
    @State private var importing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        step(number: "1", text: "In Spotify, go to Account → Privacy → download your Extended streaming history. Spotify mails you a ZIP.")
                        step(number: "2", text: "Open the ZIP in the Files app — it unzips into Streaming_History_Audio_*.json files.")
                        step(number: "3", text: "Pick one of those .json files below. THEMIS merges every play into your account, so the recommendations and your Recap learn from your Spotify years.")
                    }

                    Button {
                        showPicker = true
                    } label: {
                        HStack {
                            WebIcon(name: .document_text_outline, size: 18)
                            Text("Choose a Streaming_History file")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .foregroundStyle(Theme.bg)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Theme.text, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(PlainHit())
                    .disabled(importing)

                    if importing {
                        ProgressView("Importing…")
                            .tint(Theme.text)
                    }
                    if let result {
                        Text(result)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.text)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
                    }
                }
                .padding(18)
            }
            .screenBackground()
            .navigationTitle("Import Spotify history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showPicker) {
                DocumentPicker { url in
                    Task { await importFile(url) }
                }
            }
        }
    }

    private func step(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.bg)
                .frame(width: 24, height: 24)
                .background(Theme.text, in: Circle())
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(Theme.text)
        }
    }

    private func importFile(_ url: URL) async {
        importing = true
        result = nil
        defer { importing = false }
        guard url.startAccessingSecurityScopedResource() else {
            result = "Could not open that file."
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try Data(contentsOf: url)
            guard let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                result = "That file is not a Spotify history list."
                return
            }
            try await API.shared.importSpotifyHistory(entries: entries)
            result = "Imported \(entries.count) Spotify plays. Your recommendations and Recap now know them."
        } catch {
            result = "Import failed: \(error.localizedDescription)"
        }
    }
}

private struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.json], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}
