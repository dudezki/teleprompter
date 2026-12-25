import SwiftData
import SwiftUI

struct ScriptsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Script.updatedAt, order: .reverse) private var scripts: [Script]
    @AppStorage(Settings.speedKey) private var speed = ReadingTime.defaultWordsPerMinute
    @State private var path: [Script] = []
    @State private var scriptToDelete: Script?
    @State private var recoveredTake: Take?

    var body: some View {
        NavigationStack(path: $path) {
            List(scripts) { script in
                NavigationLink(value: script) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(script.displayTitle).lineLimit(1)
                        Text(readingTime(script))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Delete") { scriptToDelete = script }.tint(.red)
                }
            }
            .listStyle(.plain)
            .overlay { if scripts.isEmpty { EmptyScriptsView(create: create) } }
            .navigationTitle("Scripts")
            .toolbar {
                if !scripts.isEmpty {
                    Button("New script", systemImage: "plus", action: create)
                }
            }
            .navigationDestination(for: Script.self) { ScriptEditorView(script: $0) }
            .confirmationDialog("Delete this script?", isPresented: .init(
                get: { scriptToDelete != nil }, set: { if !$0 { scriptToDelete = nil } }
            ), presenting: scriptToDelete) { script in
                Button("Delete “\(script.displayTitle)”", role: .destructive) { context.delete(script) }
            }
        }
        .task { recoveredTake = Take.unfinished() }
        .fullScreenCover(item: $recoveredTake) { take in
            ReviewView(take: take, retake: nil) { recoveredTake = nil }
        }
    }

    private func readingTime(_ script: Script) -> String {
        ReadingTime.label(seconds: ReadingTime.seconds(
            words: ReadingTime.wordCount(script.body), wordsPerMinute: speed))
    }

    private func create() {
        let script = Script()
        context.insert(script)
        path.append(script)
    }
}

private struct EmptyScriptsView: View {
    let create: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 10).fill(Color.action)
                    RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.5))
                    RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.25))
                }
                .frame(width: 210, height: 176)
                .accessibilityHidden(true)
                Text("Write your first script").font(.title3.weight(.semibold)).padding(.top, 28)
                Text("It scrolls beside the lens while you record.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        .safeAreaInset(edge: .bottom) {
            Button("New script", action: create)
                .buttonStyle(ActionButtonStyle())
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
        }
        .background(Color(.systemBackground))
    }
}
