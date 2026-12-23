# Yap for Android

Dictation, a full keyboard, notes, home screen widgets, Catch-Up and Mac pairing, in Kotlin and Jetpack Compose with Material 3. It talks to Yap on the Mac with the same `/v1/ping`, `/v1/pair`, `/v1/sync` and `/v1/paste` calls as the iPhone app, encrypted the same way when the Mac can.

Built for and tested on a Pixel 9 Pro with Android 17. It should install on any arm64 phone with Android 10 or later, but nothing else has been tried.

## Build

You need JDK 17 and the Android SDK with platform 37.2.

```sh
cd android
./gradlew :app:assembleDebug          # app/build/outputs/apk/debug/app-debug.apk
./gradlew :app:testDebugUnitTest
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

The first build downloads the speaker recognition library and model (70 MB) from sherpa-onnx's GitHub releases and checks them against the checksums in `app/build.gradle.kts`.

## Where things are

| Folder in `app/src/main/java/com/yapdictate/android` | What it does |
| --- | --- |
| `ime/` | The keyboard: typing, gliding, suggestions, clipboard, dictation |
| `notes/` | The note editor, used by the keyboard's note card and the Notes tab |
| `speech/` | Microphone, recognition, telling speakers apart |
| `service/` | Catch-Up listening in the background, haptics |
| `meeting/` | One meeting shared by two phones |
| `gestures/` | Raise to talk, flip to pause |
| `core/` | Settings, history, and sync with the Mac |
| `widget/`, `ui/` | Widgets and app screens |

`tools/build_next_words.py` rebuilds the keyboard's next-word table.
`tools/import_keyboard_data.py` copies the swipe words, word pairs and emoji that Yap for iPhone keeps in Swift.

## Notes in the keyboard

The note card is a real text field inside the keyboard's own window. A keyboard's window can't have the focus, so `NoteCard` tells the field it does and catches its request for an input connection, and `YapInputMethodService.getCurrentInputConnection()` hands that out in place of the app's. Everything the keyboard can do to an app, it does to the note.

`core/NoteText.kt` holds the rules for formatting as plain functions over text and marks. Lists are characters in the text (`• `, `☐ `, `1. `), so they survive being copied anywhere. Notes stay on the phone in `yap_store/notes.json`; they aren't synced with the Mac.

## Sync with the Mac

`core/SealedSync.kt` is the envelope of `YapPhoneSyncE2EE.swift` and `core/SealedTransport.kt` decides when to use it. Both follow the iPhone's rules: once a Mac has proved it can encrypt, nothing goes to it in the clear again. The phone asks `/v1/ping` first, so its token is never sent to a Mac that can encrypt.

`SealedSyncTest` holds it to the vectors in `src/test/resources/sealed_sync_vectors.txt`, printed by `scripts/phone-sync-e2ee-vectors.mjs`. If those have to change, the wire format did.

Pairing itself is not encrypted, on Android or iPhone: the PIN and the new token cross the network once. Pair on a network you trust.

## Speech and privacy

When a paired Mac is in reach and free, dictations stream to it and its speech model writes them (`core/MacDictation.kt`, the same `/v1/compute/stream` calls as the iPhone). Whether it's ready is asked ahead of time, so starting to talk never waits for the network. If the Mac lets go halfway, the phone reads the same recording itself from the first word the Mac hadn't finished. **Settings → Your Mac → Dictate with your Mac** turns this off.

Otherwise speech is recognized on the phone when Android offers it. If the on-device recognizer is missing or stuck, Yap falls back to the phone's default recognizer, which may send audio to Google.
