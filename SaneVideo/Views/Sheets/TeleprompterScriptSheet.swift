import SwiftUI

/// What has been typed but not saved yet. Quitting with the sheet open keeps it for the next time.
enum TeleprompterDraft {
    private struct Draft: Codable {
        let project: UUID?
        let notes: SpeakerNotes
    }

    private static let key = "TeleprompterDraft"

    static func keep(_ notes: SpeakerNotes, project: UUID?, in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(Draft(project: project, notes: notes)), forKey: key)
    }

    /// The draft, if it belongs to this project or the project has no script it could replace.
    static func notes(project: UUID?, saved: SpeakerNotes, in defaults: UserDefaults = .standard) -> SpeakerNotes? {
        guard let data = defaults.data(forKey: key), let draft = try? JSONDecoder().decode(Draft.self, from: data),
              draft.project == project || !saved.hasContent else { return nil }
        return draft.notes
    }

    static func clear(in defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }
}

/// Edits the project's teleprompter script and how it scrolls.
struct TeleprompterScriptSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var notes = SpeakerNotes()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Teleprompter Script")
                .font(.title2.weight(.semibold))

            TextEditor(text: $notes.text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(.quaternary, in: .rect(cornerRadius: 10))
                .frame(minHeight: 220)
                .overlay(alignment: .topLeading) {
                    if notes.text.isEmpty {
                        Text("Type or paste what you want to read while recording.")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            // The editor's own text starts here: 10 padding plus the text view's 5.
                            .padding(.leading, 15)
                            .padding(.top, 10)
                            .allowsHitTesting(false)
                    }
                }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Text size")
                    Slider(value: $notes.fontSize, in: 18 ... 60)
                }
                GridRow {
                    Text("Scroll speed")
                    Slider(value: $notes.scrollSpeed, in: 5 ... 80)
                }
                GridRow {
                    Text("Mirror")
                    Toggle("Flip text for a mirrored teleprompter", isOn: $notes.isMirrored)
                }
            }

            HStack {
                Button("Cancel", role: .cancel) {
                    TeleprompterDraft.clear()
                    dismiss()
                }
                    .buttonStyle(SaneSheetButtonStyle())
                Spacer()
                Button("Save") { save(show: false) }
                    .buttonStyle(SaneSheetButtonStyle())
                Button("Save and Show") { save(show: true) }
                    .buttonStyle(SaneSheetButtonStyle(kind: .primary, isEnabled: notes.hasContent))
                    .disabled(!notes.hasContent)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear {
            let saved = appState.currentProject?.speakerNotes ?? SpeakerNotes()
            notes = TeleprompterDraft.notes(project: appState.currentProject?.id, saved: saved) ?? saved
        }
        .onChange(of: notes) { TeleprompterDraft.keep(notes, project: appState.currentProject?.id) }
    }

    private func save(show: Bool) {
        appState.setTeleprompterVisible(show, notesOverride: notes)
        TeleprompterDraft.clear()
        dismiss()
    }
}
