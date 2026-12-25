import SwiftData
import SwiftUI

struct ScriptEditorView: View {
    @Bindable var script: Script
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Settings.speedKey) private var speed = ReadingTime.defaultWordsPerMinute
    @FocusState private var focus: Field?
    @State private var isRecording = false
    @State private var confirmsDelete = false

    private enum Field { case title, body }

    var body: some View {
        let words = ReadingTime.wordCount(script.body)
        VStack(alignment: .leading, spacing: 0) {
            TextField("Title", text: $script.title, axis: .vertical)
                .font(.title2.weight(.semibold))
                .focused($focus, equals: .title)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            TextEditor(text: $script.body)
                .focused($focus, equals: .body)
                .scrollDismissesKeyboard(.interactively)
                .padding(.horizontal, 15)
                .overlay(alignment: .topLeading) {
                    if script.body.isEmpty {
                        Text("Write or paste your script")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Script")
        }
        .safeAreaInset(edge: .bottom) {
            if words > 0 {
                VStack(spacing: 10) {
                    Text("\(words) \(words == 1 ? "word" : "words"), \(ReadingTime.label(seconds: ReadingTime.seconds(words: words, wordsPerMinute: speed)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Record") {
                        focus = nil
                        isRecording = true
                    }
                    .buttonStyle(ActionButtonStyle())
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(Color(.systemBackground))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("More", systemImage: "ellipsis") {
                if words > 0 { ShareLink("Share script", item: script.body) }
                Button("Delete script", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            }
            .confirmationDialog("Delete this script?", isPresented: $confirmsDelete) {
                Button("Delete “\(script.displayTitle)”", role: .destructive) {
                    context.delete(script)
                    dismiss()
                }
            }
        }
        .onAppear { if script.isBlank { focus = .title } }
        .onChange(of: script.title) { script.updatedAt = .now }
        .onChange(of: script.body) { script.updatedAt = .now }
        .onDisappear {
            if !isRecording, !script.isDeleted, script.modelContext != nil, script.isBlank { context.delete(script) }
        }
        .fullScreenCover(isPresented: $isRecording) { RecorderFlow(script: script.body) }
    }
}
