import SwiftUI

struct ReviewView: View {
    let take: Take
    /// Nil when the take was recovered after the app closed, so there is no recorder to return to.
    let retake: (() -> Void)?
    let close: () -> Void

    private enum SaveState { case unsaved, saving, saved }
    private enum Leaving: Identifiable { case close, retake; var id: Self { self } }

    /// Everything that decides whether the controls may hide; a change restarts the wait.
    private struct Activity: Equatable {
        let isPlaying, isTouching, needsControls: Bool
        let touches: Int
    }

    private static let hideDelay = Duration.seconds(3)

    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var usesVoiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var usesSwitchControl
    @GestureState private var isTouching = false
    @State private var touches = 0
    @State private var showsControls = true
    @State private var showsWholeFrame = false
    @State private var playback: Playback
    @State private var saveState = SaveState.unsaved
    @State private var leaving: Leaving?
    @State private var needsPhotosAccess = false
    @State private var saveFailed = false

    init(take: Take, retake: (() -> Void)?, close: @escaping () -> Void) {
        self.take = take
        self.retake = retake
        self.close = close
        _playback = State(initialValue: Playback(url: take.url))
    }

    var body: some View {
        ZStack {
            video
            VStack(spacing: 0) {
                topBar.background(Shade(from: .top).padding(.bottom, -32).ignoresSafeArea())
                Spacer(minLength: 0)
                controls.background(Shade(from: .bottom).padding(.top, -48).ignoresSafeArea())
            }
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($isTouching) { _, state, _ in state = true })
            .opacity(showsControls ? 1 : 0)
            .allowsHitTesting(showsControls)
        }
        .foregroundStyle(.white)
        .background(.black)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .task(id: activity) { await hideWhenIdle() }
        .onChange(of: playback.isPlaying) { if !playback.isPlaying { setControls(shown: true) } }
        .task { await playback.load() }
        .onDisappear { playback.stop() }
        .sensoryFeedback(.success, trigger: saveState) { $1 == .saved }
        .alert("This take isn’t saved", isPresented: .init(
            get: { leaving != nil }, set: { if !$0 { leaving = nil } }
        ), presenting: leaving) { choice in
            Button(choice == .retake ? "Delete take and record again" : "Delete take", role: .destructive) {
                finish(choice)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Photos access is off", isPresented: $needsPhotosAccess) {
            Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Turn it on in Settings, or use Share to keep the video somewhere else.") }
        .alert("The video wasn’t saved", isPresented: $saveFailed) {} message: {
            Text("Check your iPhone’s storage and try again. The take is still here.")
        }
    }

    private var topBar: some View {
        HStack {
            IconButton(title: "Close", symbol: "xmark") { leave(.close) }
            Spacer()
            ShareLink(item: take.url) {
                Image(systemName: "square.and.arrow.up").font(.title2).frame(width: 48, height: 48)
            }
            .accessibilityLabel("Share video")
        }
        .padding(.horizontal, 12)
    }

    private var video: some View {
        GeometryReader { proxy in
            // A video held the other way than the phone would lose most of its picture if it filled the screen.
            let isSameWay = (playback.size.width > playback.size.height) == (proxy.size.width > proxy.size.height)
            PlayerView(player: playback.player, fillsScreen: isSameWay && !showsWholeFrame)
        }
        .ignoresSafeArea()
        .contentShape(.rect)
        .onTapGesture(count: 2) { showsWholeFrame.toggle() }
        .onTapGesture { setControls(shown: !showsControls) }
        .accessibilityLabel("Recorded video")
        .overlay {
            if playback.failed { Text("This video can’t be played.") }
        }
    }

    private var activity: Activity {
        Activity(isPlaying: playback.isPlaying, isTouching: isTouching,
                 needsControls: saveState == .saving || leaving != nil || needsPhotosAccess || saveFailed
                     || usesVoiceOver || usesSwitchControl,
                 touches: touches)
    }

    private func hideWhenIdle() async {
        guard activity.isPlaying, !activity.isTouching, !activity.needsControls else { return }
        try? await Task.sleep(for: Self.hideDelay)
        if !Task.isCancelled { setControls(shown: false) }
    }

    private func setControls(shown: Bool) {
        touches += shown ? 1 : 0
        withAnimation(reducesMotion ? nil : .easeOut(duration: 0.2)) { showsControls = shown }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if saveState == .saved {
                Label("Saved to Photos", systemImage: "checkmark").font(.subheadline)
            } else if let note = take.note {
                Text(note).font(.subheadline).multilineTextAlignment(.center)
            }
            HStack(spacing: 8) {
                IconButton(title: playback.isPlaying ? "Pause" : "Play",
                           symbol: playback.isPlaying ? "pause.fill" : "play.fill", action: playback.toggle)
                Slider(value: .init(get: { playback.time }, set: { playback.seek(to: $0) }),
                       in: 0...max(playback.duration, 0.1)) { Text("Position") }
                    .tint(.white)
                Text(ReadingTime.clock(playback.duration)).font(.subheadline.monospacedDigit())
            }
            HStack {
                ZStack(alignment: .leading) {
                    // Holds the space without a Retake button, so the main button stays centered.
                    Color.clear.frame(height: 1)
                    if retake != nil {
                        IconButton(title: saveState == .saved ? "Record another" : "Retake",
                                   symbol: "arrow.counterclockwise") { leave(.retake) }
                            .disabled(saveState == .saving)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                mainButton
                Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var mainButton: some View {
        switch saveState {
        case .unsaved:
            RoundActionButton(title: "Save to Photos", symbol: "square.and.arrow.down", action: save)
        case .saving:
            ProgressView().tint(.white).frame(width: 64, height: 64).accessibilityLabel("Saving")
        case .saved:
            RoundActionButton(title: "Done", symbol: "checkmark") { finish(.close) }
        }
    }

    private func save() {
        saveState = .saving
        Task {
            do {
                try await take.saveToPhotos()
                take.markSaved()
                saveState = .saved
            } catch Take.SaveFailure.notAllowed {
                saveState = .unsaved
                needsPhotosAccess = true
            } catch {
                saveState = .unsaved
                saveFailed = true
            }
        }
    }

    private func leave(_ choice: Leaving) {
        switch saveState {
        case .saved: finish(choice)
        case .saving: break
        case .unsaved: leaving = choice
        }
    }

    private func finish(_ choice: Leaving) {
        playback.stop()
        if choice == .retake, let retake {
            retake()
        } else {
            take.delete()
            close()
        }
    }
}
