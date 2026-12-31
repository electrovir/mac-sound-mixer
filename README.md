# Mac Sound Mixer

A macOS menu bar app for per-app volume, per-app output devices, and equalizers. It installs no audio driver: it uses Core Audio process taps (macOS 14.4 and later), so if it quits or crashes, every app goes back to playing normally on its own.

<img src="docs/mixer.png" width="632" alt="Mac Sound Mixer showing the 10-band equalizer, Music routed to AirPods Pro, Safari using the system output, and Podcasts muted.">

## Features

- Volume and mute for each app.
- Send any app to a different output device while everything else stays on the system output.
- A 10-band equalizer for all audio, with the same presets as Apple's Music app.
- Pickers for the system output, input, and sound-effects devices, each with its volume and mute.
- A volume for outputs that have none of their own, such as most displays.
- Pin apps to keep them listed while they're quiet or not running.
- Launch at login.

Helper processes are grouped under their app (Chrome's helpers count as Chrome, WebKit's audio process counts as the Safari or app that opened it), and `avconferenced` is shown as FaceTime.

## Install and set up

Requires macOS 15 or later, on Apple silicon or Intel.

1. Download `Mac-Sound-Mixer.zip` from the [latest release](https://github.com/electrovir/mac-sound-mixer/releases/latest), and unzip it if your browser didn't already.
2. Move `Mac Sound Mixer.app` to `/Applications`.
3. Open it. The app isn't notarized by Apple, so macOS refuses the first time. Click Done.
4. Open System Settings → Privacy & Security, scroll down, click Open Anyway next to Mac Sound Mixer, and confirm.
5. The app has no window or Dock icon. It adds a speaker icon to the menu bar, next to the clock. Click it to open the mixer.
6. Allow the System Audio Recording permission when macOS asks. If you missed the prompt, click Allow in the yellow banner at the top of the mixer. If you denied it, click Open System Settings in that banner and turn on Mac Sound Mixer under Screen & System Audio Recording.
7. Turn on Launch at login at the bottom of the mixer to keep it running after a restart.

To uninstall, click Quit in the mixer and move the app to the Trash. Every app plays normally again as soon as the mixer quits.

## Update

Mac Sound Mixer checks GitHub for a new release when it starts and once a day after that. When one is out, the mixer shows an Update button. Click it to download the new version, replace the app, and reopen it.

If the app can't replace itself, for example because it runs from a folder you can't write to, the button says Download and opens the release page instead. Then update by hand:

1. Download `Mac-Sound-Mixer.zip` from the [latest release](https://github.com/electrovir/mac-sound-mixer/releases/latest) and unzip it if needed.
2. Click Quit in the mixer.
3. Drag the new `Mac Sound Mixer.app` into `/Applications` and choose Replace.
4. Open the app again. If macOS blocks it, follow the [setup instructions](#install-and-set-up) above.

Your mixer settings carry over either way. macOS may ask for System Audio Recording permission again after an update, because every build has a new ad-hoc signature.

## How it works

An app you haven't changed is never touched. Once you change an app's volume or device, the mixer creates a private tap on that app's processes. The tap mutes the app at its source and hands its audio to a private aggregate device on the chosen output, where its volume and the all-audio equalizer are applied. Once tapped, an app keeps its tap until it goes quiet, even if you set it back to default, because each switch between the app's own path and the tap's path can click. Drift compensation on the aggregate keeps an app in sync when its device runs on a different clock from the system output.

The all-audio equalizer, and the volume of an output that has none of its own, tap the system output's mix, minus this app, apps that already have their own tap (their tap applies both itself), and calls. Calls are excluded because tapping call audio has silenced calls in other tap-based mixers.

The taps run in a child process of the app. Core Audio removes a dead process's taps, but if that process died while a tap's audio was running, the tapped app stays silent until it restarts its own audio. So the child stops every tap before it exits: when the app quits, crashes, or is force quit, the child's input pipe closes and it shuts down cleanly, and if the child itself crashes, a signal handler stops the audio first.

## Building

Requires macOS 15 and Xcode 16 or later.

```sh
./scripts/build.sh          # release build at dist/Mac Sound Mixer.app
./scripts/build.sh debug
swift test
./scripts/publish.sh        # test, bump the version, push, and let GitHub Actions publish a release
```

The build is signed ad hoc. An ad-hoc signature changes with every build, so macOS may ask for the System Audio Recording permission again after a rebuild (System Settings → Privacy & Security → Screen & System Audio Recording).

## Self-test

The app has a command-line self-test for checking a tap without the UI. Start it through `open` so macOS attributes the permission to the app rather than to your terminal:

```sh
open -n "dist/Mac Sound Mixer.app" --stdout /tmp/msm.txt --stderr /tmp/msm.txt \
    --args --self-test --command tap --pids <pid> --gain 0.5 --seconds 30 [--device <uid>] [--eq <10 gains>] [--sine <Hz>]
```

It prints one line of counters per second: input and output levels, gaps in the tapped audio, the largest sample-to-sample step, and (with `--sine`, when the tapped app plays a pure tone of that frequency) how far the output strays from a clean sine, which exposes clicks and dropped samples. Other commands: `devices`, `processes`, `permission`.

## Permission

The app needs the System Audio Recording permission. Without it, a tap returns silence while still muting the app, so the mixer creates no taps until the permission is granted.

## Attribution

`Sources/MixerCore/AudioCapturePermission.swift` is adapted from [Fader](https://github.com/Pama-Lee/Fader) (MIT License, Copyright (c) 2026 Fader contributors). Fader also showed the approach for disabling the output device's own input streams in a tap aggregate, exempting the aggregate from call ducking, and finding the app responsible for a helper process.
