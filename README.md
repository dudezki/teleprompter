# Teleprompter

A native iPhone app (SwiftUI, AVFoundation, SwiftData) that scrolls a script beside the front camera while recording video. iOS 18 or later. No third-party code, network use or account.

## Run on an iPhone

1. Open `Teleprompter.xcodeproj` in Xcode.
2. Add an Apple ID in Settings > Accounts.
3. Select the Teleprompter target > Signing & Capabilities and choose your team. If the bundle identifier is refused, change it to one of your own.
4. Connect the iPhone, turn on Developer Mode, select it as the run destination and press Run.

## Layout

- `Scripts/`: script storage, list and editor.
- `Recorder/`: `CaptureEngine` owns the capture session on one serial queue; `RecorderModel` holds screen state; `PrompterScroll` works out how many words should have been spoken and `ScrollMap` turns that into a position.
- `Review/`: playback, saving to Photos, and recovery of unsaved takes. The video fills the screen, and the controls hide 3 seconds after the last touch while it plays. A double-tap shows the whole frame.
- `SimulatedCamera.swift`: a stand-in for the Simulator only, never compiled into an iPhone build.

## Behavior to know

- Video is 1080p where the camera supports it, otherwise the best available.
- A take stays in Application Support/Takes until it is saved or deleted, and is offered again after a crash.
- Interface rotation is locked while recording.
- With a background or the face filter on, sound arrives on its own queue and waits if the file is busy. A piece that is still missing becomes silence, because a movie file plays its sound back to back and later speech would run ahead of the picture (`SoundTrack`).
- While recording, the app asks iOS not to let incoming call alerts interrupt it. Apps can't block other notifications or turn on Do Not Disturb.
- Two invisible zones (`ScrollZone`) sit just above the controls at the left and right. Resting a finger there holds the script still, sliding or flicking moves it, and lifting lets it carry on. A script paused with the button stays paused.
- Recording stops itself when about 200 MB of storage is left.
- The face filter (`FaceRetoucher`) smooths the skin and tints the lips of the largest face, found with Apple's Vision framework. It never changes shapes, is off by default, and is recorded into the video. With no face in view, the picture passes through unfiltered.
- With a background chosen, `BackgroundCompositor` cuts the person out of each frame with Apple's Vision framework, and `ComposedRecorder` shows and records the result. Frames that can't be processed are skipped, so the real room is never recorded. With the background and the face filter both off, the camera's own movie output is used.
- The chosen background photo is copied to Application Support/Background.jpg.
- After recording, `VoiceCleaner` lowers room noise with Apple's voice isolation and brings speech to -16 LUFS. The picture is copied unchanged, and the original recording is kept if this fails.
- The eye contact layout is on by default with the front camera. It only moves the script closer to the lens. It never alters the picture.
