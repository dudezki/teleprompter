import PhotosUI
import SwiftUI

/// Recording and review share one full-screen flow.
struct RecorderFlow: View {
    let script: String
    @State private var model: RecorderModel
    @Environment(\.dismiss) private var dismiss

    init(script: String) {
        let script = script.trimmingCharacters(in: .whitespacesAndNewlines)
        self.script = script
        _model = State(initialValue: RecorderModel(script: script))
    }

    var body: some View {
        if let take = model.take {
            ReviewView(take: take, retake: model.discardTake) { dismiss() }
        } else {
            RecorderView(script: script, model: model)
        }
    }
}

private struct RecorderView: View {
    let script: String
    @Bindable var model: RecorderModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Settings.speedKey) private var speed = ReadingTime.defaultWordsPerMinute
    @AppStorage(Settings.textSizeKey) private var textSize = Settings.defaultTextSize
    @AppStorage(Settings.frontCameraKey) private var usesFrontCamera = true
    @AppStorage(Settings.backgroundKey) private var chosenBackground = BackgroundStyle.initial
    @AppStorage(Settings.blurKey) private var blur = Settings.defaultBlur
    @AppStorage(Settings.backgroundColorKey) private var backgroundColor = 0
    @AppStorage(Settings.smoothSkinKey) private var smoothSkin = 0.0
    @AppStorage(Settings.lipColorKey) private var lipColor = 0.0
    @State private var photo = BackgroundPhoto.load()
    @State private var picksPhoto = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var photoFailed = false
    @AppStorage(Settings.eyeContactKey) private var prefersEyeContact = true
    @State private var adjustment = Adjustment.speed
    @State private var lensIsTrailing = false

    private enum Adjustment: String, CaseIterable {
        case speed = "Speed", size = "Text size", background = "Background", face = "Face filter"

        var symbol: String {
            switch self {
            case .speed: "gauge.with.needle"
            case .size: "textformat.size"
            case .background: "person.crop.square"
            case .face: "face.smiling"
            }
        }
    }

    /// Reading beside the lens only matters when the lens is on this side of the phone.
    private var usesEyeContact: Bool { prefersEyeContact && usesFrontCamera }
    private var shownTextSize: Double { usesEyeContact ? min(textSize, Settings.eyeContactMaxTextSize) : textSize }
    private var lineHeight: CGFloat { PrompterUITextView.lineHeight(size: shownTextSize) }

    private var background: BackgroundStyle { chosenBackground == .photo && photo == nil ? .off : chosenBackground }
    private var blurStrength: Double { max(blur, Settings.blurRange.lowerBound) }

    private var backdrop: Backdrop? {
        switch background {
        case .off: return nil
        case .blur: return .blur(blurStrength)
        case .plain:
            let color = BackgroundColor.with(id: backgroundColor)
            return .plain(CIColor(red: color.red, green: color.green, blue: color.blue))
        case .photo: return photo.map { .photo(CIImage(cgImage: $0)) }
        }
    }

    private var faceFilter: FaceFilter { FaceFilter(skin: smoothSkin, lips: lipColor) }

    /// Nothing is drawn into the picture when this is nil. Opening the face controls already switches over,
    /// so the camera doesn't restart in the middle of moving a slider.
    private var look: Look? {
        guard background != .off || faceFilter.isOn || adjustment == .face else { return nil }
        return Look(backdrop: backdrop, face: faceFilter)
    }

    var body: some View {
        GeometryReader { proxy in
            let isLandscape = proxy.size.width > proxy.size.height
            ZStack {
                preview.ignoresSafeArea()
                LensSideReader(lensIsTrailing: $lensIsTrailing).allowsHitTesting(false)
                switch model.phase {
                case .preparing:
                    VStack { HStack { closeButton; Spacer() }; Spacer() }.padding(.horizontal, 8)
                case let .denied(title):
                    CameraMessage(title: title, detail: "Turn on access in Settings to record.", close: { dismiss() }) {
                        Button("Open Settings") {
                            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                        }
                    }
                case let .unavailable(message):
                    CameraMessage(title: "Camera unavailable", detail: message, close: { dismiss() }) {
                        Button("Try again") { Task { await prepare() } }
                    }
                default:
                    if model.isInterrupted, !model.isBusy {
                        CameraMessage(title: "Camera paused", detail: "It resumes when the other app is done with it.", close: { dismiss() }) {
                            Button("Try again") { Task { await prepare() } }
                        }
                    } else if isLandscape {
                        landscape(width: proxy.size.width)
                    } else {
                        portrait(height: proxy.size.height, topInset: proxy.safeAreaInsets.top)
                    }
                }
                if case let .countdown(number) = model.phase {
                    Text("\(number)")
                        .font(.system(size: 120, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Recording in \(number)")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(model.isRecording ? .hidden : .automatic)
        .task(id: [usesFrontCamera, look != nil]) { await prepare() }
        .onAppear(perform: updateSpeed)
        .onChange(of: speed, updateSpeed)
        .onChange(of: background, updateLook)
        .onChange(of: faceFilter, updateLook)
        .onChange(of: blur, updateLook)
        .onChange(of: backgroundColor, updateLook)
        .onChange(of: photo, updateLook)
        .photosPicker(isPresented: $picksPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { Task { await usePickedPhoto() } }
        .alert("That photo couldn’t be used", isPresented: $photoFailed) {} message: { Text("Choose another one.") }
        .onChange(of: scenePhase) {
            // Coming back from Settings: check permission again.
            if scenePhase == .active, case .denied = model.phase {
                Task { await prepare() }
            }
        }
        .onDisappear { model.close() }
        .sensoryFeedback(.impact, trigger: model.isRecording)
        .alert("Recording stopped", isPresented: .init(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }
        )) {} message: { Text(model.errorMessage ?? "") }
    }

    private func prepare() async { await model.prepare(front: usesFrontCamera, look: look) }

    private func updateLook() {
        if let look { model.setLook(look) }
    }

    private func usePickedPhoto() async {
        guard let item = pickedPhoto else { return }
        pickedPhoto = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw BackgroundPhoto.Failure.unreadable }
            photo = try BackgroundPhoto.save(data)
            chosenBackground = .photo
        } catch {
            photoFailed = true
        }
    }

    private func updateSpeed() {
        model.scroll.setSpeed(wordsPerMinute: speed, words: model.words, at: .now)
    }

    @ViewBuilder private var preview: some View {
        #if targetEnvironment(simulator)
        SimulatedCamera(background: background, blur: blurStrength, color: .with(id: backgroundColor), photo: photo)
        #else
        if look == nil {
            CameraPreview(session: model.session, device: model.device)
        } else {
            ComposedPreview(model: model, device: model.device, frameAngle: model.frameAngle)
        }
        #endif
    }

    // MARK: Layouts

    private func portrait(height: CGFloat, topInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            prompter(lensIsBeside: false)
                .frame(maxWidth: usesEyeContact ? 240 : .infinity)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                // Phones without a notch have no free corner for the close button.
                .padding(.top, topInset < 44 ? 48 : 0)
                // As tall as fits above the largest control panel, with room left for the scroll zones.
                .frame(height: height * 0.62)
                .background(Shade(from: .top).padding(.bottom, -64).ignoresSafeArea(edges: .top))
                .overlay(alignment: .topLeading) {
                    if !model.isBusy {
                        closeButton.offset(x: 12, y: topInset < 44 ? 0 : -48)
                    }
                }
            HStack(spacing: 0) { scrollZone; Spacer(minLength: 0); scrollZone }
                .frame(maxHeight: .infinity, alignment: .bottom)
            VStack(spacing: 10) {
                if !model.isBusy { adjustmentPanel(iconSpacing: 8) }
                HStack {
                    leadingControl.frame(maxWidth: .infinity, alignment: .leading)
                    recordButton
                    trailingControl.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            // The scroll zones give way to the controls, never the other way round.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Shade(from: .bottom).padding(.top, -48).ignoresSafeArea(edges: .bottom))
        }
    }

    private func landscape(width: CGFloat) -> some View {
        let lensEdge: Edge = lensIsTrailing ? .trailing : .leading
        return HStack(spacing: 0) {
            if lensIsTrailing { controlColumn(at: .leading); landscapeZone(at: .bottomLeading) }
            VStack(spacing: 12) {
                prompter(lensIsBeside: true)
                    .overlay(alignment: lensIsTrailing ? .bottomTrailing : .bottomLeading) { scrollZone }
                if !model.isBusy { adjustmentPanel(iconSpacing: 0) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(width: usesEyeContact ? 300 : width * 0.48)
            .background(Shade(from: lensEdge).padding(lensIsTrailing ? .leading : .trailing, -120)
                .ignoresSafeArea(edges: [.vertical, lensIsTrailing ? .trailing : .leading]))
            if !lensIsTrailing { landscapeZone(at: .bottomTrailing); controlColumn(at: .trailing) }
        }
    }

    private func controlColumn(at edge: Edge) -> some View {
        VStack {
            if model.isBusy { leadingControl } else { closeButton }
            Spacer()
            recordButton
            Spacer()
            if model.isBusy {
                trailingControl
            } else {
                HStack(spacing: 4) { leadingControl; trailingControl }
            }
        }
        .padding(12)
        .background(Shade(from: edge).padding(edge == .leading ? .trailing : .leading, -40).ignoresSafeArea())
    }

    // MARK: Parts

    private func prompter(lensIsBeside: Bool) -> some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height, 1)
            let readingLine = max(lineHeight * (usesEyeContact ? 1 : 1.2), lensIsBeside ? height * 0.5 : 0)
            PrompterTextView(text: script, textSize: shownTextSize, readingLine: readingLine,
                             isCentered: usesEyeContact && !lensIsBeside, model: model)
                .mask {
                    // Only the line being read is at full strength; what comes later fades into the picture.
                    let start = readingLine / height
                    let end = min(0.9, (readingLine + lineHeight) / height)
                    let fade = lineHeight * 0.3 / height
                    let next = usesEyeContact ? 0.75 : 1
                    LinearGradient(stops: [
                        .init(color: .black.opacity(lensIsBeside ? 0.4 : 1), location: 0),
                        .init(color: .black.opacity(lensIsBeside ? 0.55 : 1), location: max(0, start - lineHeight / height - fade)),
                        .init(color: .black, location: max(0, start - lineHeight / height)),
                        .init(color: .black, location: min(0.9, end - fade)),
                        .init(color: .black.opacity(next), location: end),
                        .init(color: .black.opacity(next), location: max(end, 0.85)),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .clipped()
    }

    /// Sits above the controls at both sides, where the thumbs rest.
    private var scrollZone: some View {
        ScrollZone(model: model).frame(width: 120).frame(maxHeight: 240)
    }

    private func landscapeZone(at corner: Alignment) -> some View {
        Color.clear.allowsHitTesting(false).overlay(alignment: corner) { scrollZone }
    }

    private var closeButton: some View {
        IconButton(title: "Close", symbol: "xmark") { dismiss() }
    }

    private func adjustmentPanel(iconSpacing: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: iconSpacing) {
                ForEach(Adjustment.allCases, id: \.self) { choice in
                    let isSelected = choice == adjustment
                    Button { adjustment = choice } label: {
                        Image(systemName: choice.symbol)
                            .font(.title3)
                            .foregroundStyle(.white.opacity(isSelected ? 1 : 0.8))
                            .frame(width: 32, height: 32)
                            .overlay(alignment: .bottom) { if isSelected { Rectangle().frame(height: 2) } }
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.rawValue)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                Spacer(minLength: 0)
                Text(adjustmentValue).monospacedDigit().minimumScaleFactor(0.7).accessibilityHidden(true)
            }
            // Lines the first icon up with the controls below it.
            .padding(.leading, -6)
            .font(.subheadline)
            .lineLimit(1)
            Group {
                switch adjustment {
                case .speed:
                    Slider(value: $speed.snapped(to: 5), in: Settings.speedRange) { Text("Speed") }
                case .size:
                    Slider(value: .init(get: { shownTextSize }, set: { textSize = $0 }).snapped(to: 2),
                           in: Settings.textSizeRange.lowerBound...(usesEyeContact ? Settings.eyeContactMaxTextSize : Settings.textSizeRange.upperBound)) { Text("Text size") }
                case .background:
                    backgroundControls
                case .face:
                    VStack(spacing: 0) {
                        faceControl("Smooth skin", value: $smoothSkin)
                        faceControl("Lip color", value: $lipColor)
                    }
                }
            }
            .accessibilityValue(adjustment == .speed || adjustment == .size ? adjustmentValue : "")
            .tint(.white)
            .frame(minHeight: 44)
        }
    }

    private func faceControl(_ title: String, value: Binding<Double>) -> some View {
        let amount = value.wrappedValue > 0 ? "\(Int((value.wrappedValue * 100).rounded()))%" : "Off"
        return HStack(spacing: 12) {
            Text(title).frame(width: 92, alignment: .leading).accessibilityHidden(true)
            Slider(value: value.snapped(to: 0.05), in: 0...1) { Text(title) }.accessibilityValue(amount)
            Text(amount).monospacedDigit().frame(width: 44, alignment: .trailing).accessibilityHidden(true)
        }
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(minHeight: 44)
    }

    private var backgroundControls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(BackgroundStyle.allCases, id: \.self) { style in
                    BackgroundTile(style: style, isSelected: style == background, photo: photo) {
                        if style == .photo, photo == nil { picksPhoto = true } else { chosenBackground = style }
                    }
                }
            }
            switch background {
            case .off: EmptyView()
            case .blur:
                Slider(value: Binding { blurStrength } set: { blur = $0 }.snapped(to: 0.05), in: Settings.blurRange) { Text("Blur strength") }
                    .accessibilityValue(adjustmentValue)
                    .frame(minHeight: 44)
            case .plain:
                HStack(spacing: 0) {
                    ForEach(BackgroundColor.all) { choice in
                        let isSelected = choice.id == backgroundColor
                        Button { backgroundColor = choice.id } label: {
                            Circle().fill(choice.color)
                                .strokeBorder(.white.opacity(0.4))
                                .frame(width: 24, height: 24)
                                .padding(3)
                                .overlay { if isSelected { Circle().strokeBorder(.white, lineWidth: 2) } }
                                .frame(width: 48, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.name)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    Spacer(minLength: 0)
                }
            case .photo:
                Button("Choose another photo") { picksPhoto = true }
                    .font(.subheadline.weight(.medium))
                    .underline()
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
    }

    private var adjustmentValue: String {
        switch adjustment {
        case .speed: "\(Int(speed)) words/min"
        case .size: "Size \(Int(shownTextSize))"
        case .background:
            background == .blur ? "Background: Blur \(Int((blurStrength * 100).rounded()))%" : "Background: \(background.title)"
        case .face: faceFilter.isOn && !model.hasFace ? "No face found" : adjustment.rawValue
        }
    }

    @ViewBuilder private var leadingControl: some View {
        switch model.phase {
        case let .recording(since):
            TimelineView(.periodic(from: since ?? .now, by: 1)) { context in
                Text(ReadingTime.clock(since.map { context.date.timeIntervalSince($0) } ?? 0))
                    .font(.title3.monospacedDigit().weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minHeight: 48)
            }
        case .ready:
            if usesFrontCamera {
                IconButton(title: "Eye contact layout", symbol: "eye",
                           tint: prefersEyeContact ? .action : .white) { prefersEyeContact.toggle() }
                    .accessibilityAddTraits(prefersEyeContact ? .isSelected : [])
            } else {
                Color.clear.frame(width: 48, height: 48)
            }
        default:
            Color.clear.frame(width: 48, height: 48)
        }
    }

    @ViewBuilder private var trailingControl: some View {
        switch model.phase {
        case .recording:
            IconButton(title: model.scroll.isRunning ? "Pause script" : "Resume script",
                       symbol: model.scroll.isRunning ? "pause.fill" : "play.fill", action: model.toggleScroll)
        case .ready:
            IconButton(title: "Switch camera", symbol: "arrow.triangle.2.circlepath.camera") {
                usesFrontCamera.toggle()
            }
        default:
            Color.clear.frame(width: 48, height: 48)
        }
    }

    private var recordButton: some View {
        Button { model.isBusy ? model.stop() : model.record() } label: {
            ZStack {
                Circle().strokeBorder(.white, lineWidth: 4)
                if model.phase == .finishing {
                    ProgressView().tint(.white)
                } else {
                    RoundedRectangle(cornerRadius: model.isBusy ? 7 : 29)
                        .fill(Color.action)
                        .frame(width: model.isBusy ? 30 : 58, height: model.isBusy ? 30 : 58)
                }
            }
            .frame(width: 74, height: 74)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.isRecording ? "Stop recording" : model.isBusy ? "Cancel" : "Record")
    }
}

private extension Binding<Double> {
    /// Rounds to whole steps without the tick marks a stepped slider draws.
    func snapped(to step: Double) -> Binding<Double> {
        Binding { wrappedValue } set: { wrappedValue = ($0 / step).rounded() * step }
    }
}

private struct BackgroundTile: View {
    let style: BackgroundStyle
    let isSelected: Bool
    let photo: CGImage?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            picture
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .clipShape(.rect(cornerRadius: 6))
                .padding(4)
                .overlay {
                    if isSelected { RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 2) }
                }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style == .off ? "No background change" : "\(style.title) background")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var picture: some View {
        switch style {
        case .off:
            RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.5))
                .overlay { Image(systemName: "nosign") }
        case .blur:
            Color(white: 0.37).overlay { Image(systemName: "drop.halffull") }
        case .plain:
            BackgroundColor.all[0].color
        case .photo:
            if let photo {
                Color.clear.overlay { Image(decorative: photo, scale: 1).resizable().scaledToFill() }
            } else {
                Color(white: 0.27).overlay { Image(systemName: "photo") }
            }
        }
    }
}

/// Shown in place of the camera when it can't be used.
private struct CameraMessage<Action: View>: View {
    let title: String
    let detail: String
    let close: () -> Void
    @ViewBuilder let action: Action

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 6) {
                Text(title).font(.title3.weight(.semibold))
                Text(detail).foregroundStyle(.white.opacity(0.75))
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
            VStack {
                HStack { IconButton(title: "Close", symbol: "xmark", action: close); Spacer() }
                Spacer()
                action.buttonStyle(ActionButtonStyle())
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }
}
