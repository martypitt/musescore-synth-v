# MuseScore to Synthesizer V live sync

Edit a vocal line in MuseScore Studio and have Synthesizer V Studio follow along as you type: notes, lyrics,
tempo, time signatures and inserted or deleted bars. Changes arrive in about half a second, without saving.
Work you do in Synthesizer V (phonemes, pitch curves, parameters, hand-corrected lyrics) is kept.

The sync is one way, MuseScore to Synthesizer V.

## Requirements

- macOS. Windows is not supported yet.
- MuseScore Studio 4.6 or later (developed on 4.7.7).
- Synthesizer V Studio 2 Pro, 2.1.2 or later (developed on 2.3.0). Scripting needs the Pro edition.

## Install

Download the zip from the [releases page](https://github.com/martypitt/musescore-synth-v/releases) and unzip it.

**Quick way:** open Terminal in the unzipped folder and run `./install.sh`.

**By hand:**

1. Copy the `musescore/synthv_sync` folder into `~/Documents/MuseScore4/Plugins/`.
2. Copy `synthv/MuseScoreSync.lua` into Synthesizer V's scripts folder (in Synthesizer V: Scripts > Open Scripts Folder).
3. Create the folder `~/Documents/MuseScore4/SynthVSync`.

Then:

1. Restart MuseScore, open Plugins > Manage plugins, and enable **SynthV Sync**.
2. In Synthesizer V, choose Scripts > Rescan.

## Use

Both halves need starting each session.

**In MuseScore**

1. Open your score and run Plugins > **SynthV Sync**.
2. Tick the staves to sync. Staves with lyrics are ticked for you.
3. Leave the window open. Closing it stops the sync.

**In Synthesizer V**

1. Run Scripts > MuseScore Sync > **MuseScore Sync**.
2. The first time, it asks whether to link the project to your score. Click OK.
3. A track appears for each ticked staff. Assign a voice to it.

From then on, edit in MuseScore and Synthesizer V follows. To stop the script, use Scripts > Abort All Running Scripts.

**Hearing it when MuseScore plays.** Load Synthesizer V as the instrument for the vocal staff in MuseScore's mixer,
open it from there, and run the script in that instance. A separately opened Synthesizer V app syncs too, but is
not connected to MuseScore's playback.

## How lyrics are sent

- A hyphenated word goes on its first note as a whole word, with `+` on the following notes, so Synthesizer V
  splits the syllables itself. There is a checkbox to send syllables as written instead.
- A note with no syllable that continues the previous one gets `-`.
- Tied notes become one note.
- Punctuation is removed and curly apostrophes are straightened.

## What is kept in Synthesizer V

MuseScore controls each note's position, length, pitch and lyric, plus tempo and time signatures. Everything else
is left alone. A value is only overwritten when that same value changes in MuseScore, so if you correct a lyric or
nudge a note in Synthesizer V, it stays until you change that note's lyric or position in MuseScore.

When bars are inserted or deleted, notes move and their pitch curves and parameter automation move with them.

Tracks you add yourself in Synthesizer V are never touched.

## Limits

- Repeats and voltas are not expanded; the score is synced as written.
- Voice 1 and verse 1 only. Where a staff has a chord, the top note is used.
- Gradual tempo changes (rit., accel.) are ignored; tempo markings are synced.
- Tempo or time-signature changes made in Synthesizer V are replaced the next time either changes in MuseScore.
- Unticking a staff leaves its track in Synthesizer V.
- An abbreviated hyphenated lyric such as "fin-'lly" arrives as "finlly". Correct it in Synthesizer V and the correction stays.
- The MuseScore user folder is assumed to be `~/Documents/MuseScore4`.

## Troubleshooting

- **Nothing reaches Synthesizer V:** check the SynthV Sync window is open in MuseScore, and that the script is
  running in the Synthesizer V instance you are looking at.
- **The window says Synthesizer V is behind:** run the script again in Synthesizer V.
- **The window is blank after updating:** restart MuseScore; it keeps the old plugin in memory.

## A note on trust

Synthesizer V scripts are not sandboxed: any script you install can read and write files on your computer. This
one reads and writes only `~/Documents/MuseScore4/SynthVSync`. The source is short; read it if you want to check.

## Development

```sh
node test/core_test.js && lua test/sync_test.lua   # tests (needs node and lua)
./install.sh                                        # install into MuseScore and Synthesizer V
./package.sh                                        # build dist/musescore-synth-v-<version>.zip
./tag-release.sh -p 1.2.3                           # release: tests, version bump, tag, push
```

Pushing a version tag (no `v` prefix) makes GitHub Actions run the tests, build the zip and publish a GitHub
release with it attached. Pushes to `main` and pull requests run the tests only.

`CLAUDE.md` has the design notes and what is known about both applications' scripting APIs.

## License

MIT
