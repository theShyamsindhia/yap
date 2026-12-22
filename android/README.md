# Yap for Android

Dictation, a full keyboard, home screen widgets, Catch-Up and Mac pairing, in Kotlin and Jetpack Compose with Material 3. It talks to Yap on the Mac with the same `/v1/ping`, `/v1/pair`, `/v1/sync` and `/v1/paste` calls as the iPhone app.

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
| `speech/` | Microphone, recognition, telling speakers apart |
| `service/` | Catch-Up listening in the background, haptics |
| `meeting/` | One meeting shared by two phones |
| `gestures/` | Raise to talk, flip to pause |
| `core/` | Settings, history, and sync with the Mac |
| `widget/`, `ui/` | Widgets and app screens |

`tools/build_next_words.py` rebuilds the keyboard's next-word table.
`tools/import_keyboard_data.py` copies the swipe words, word pairs and emoji that Yap for iPhone keeps in Swift.

## Speech and privacy

Speech is recognized on the phone when Android offers it. If the on-device recognizer is missing or stuck, Yap falls back to the phone's default recognizer, which may send audio to Google.
