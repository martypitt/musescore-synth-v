# musescore-synth-v

Live one-way sync from MuseScore Studio 4 to Synthesizer V Studio 2 Pro. As the user
edits notes, lyrics, tempo and bars in MuseScore, the open Synth V project follows
within about half a second, without waiting for a save. Edits made in Synth V
(phonemes, pitch curves, automation, hand-fixed lyrics) must survive.

Target environment: macOS, MuseScore 4.7.7, Synthesizer V Studio 2 Pro 2.3.0 (the
user runs it as a plugin inside a DAW; scripting works there). The user's scores are
cloud-saved; that does not affect anything here.

## Status

First working version written and installed. Logic is tested outside the apps; **the
real plugin and script have not yet been run inside MuseScore / Synth V**. Next step is
the user's first end-to-end try, then fixing whatever breaks. The QML could not be
linted (no `qmllint` here), so load errors are possible: check MuseScore's log.

## Layout

- `musescore/synthv_sync/synthv_sync.qml`: MuseScore dialog plugin. UI, score reading, poll loop.
- `musescore/synthv_sync/core.js`: pure logic (tie merging, lyric mapping, tempo and
  time-signature marks, Lua serialiser). No Qt APIs, so it runs in the plugin and under node.
- `synthv/MuseScoreSync.lua`: Synth V script. Polls the snapshot and reconciles the open project.
- `test/core_test.js`: `node test/core_test.js` (needs `lua` on PATH for one round-trip check).
- `test/sync_test.lua`: `lua test/sync_test.lua` from the repo root. Runs the script against a mock of the Synth V API.
- `install.sh`: copies both halves into place.
- `spikes/`: the feasibility spikes that produced the facts below. Kept for reference; no longer installed.

Not a git repository yet.

## Commands

```sh
node test/core_test.js && lua test/sync_test.lua   # run before installing
./install.sh
```

After installing: **restart MuseScore** (it keeps loaded plugin code in memory;
rescanning or toggling the plugin does not reload it), and Scripts > Rescan in Synth V.
`lua` was installed with Homebrew (5.5 locally; Synth V embeds 5.4, so avoid 5.5-only features).

Installed locations:
- `~/Documents/MuseScore4/Plugins/synthv_sync/`
- `~/Library/Application Support/Dreamtonics/Synthesizer V Studio 2/scripts/MuseScoreSync.lua`
- Sync folder: `~/Documents/MuseScore4/SynthVSync/`
- MuseScore logs: `~/Library/Application Support/MuseScore/MuseScore4/logs/`

## Architecture

```
MuseScore plugin (dialog window, must stay open)
  Timer 250 ms -> read ticked staves -> core.js -> if stable for one poll and changed:
  write <syncId>.snapshot.lua
        |
  ~/Documents/MuseScore4/SynthVSync/     (flat files, no subfolders)
        |
Synth V Lua script (SV:setTimeout loop, 200 ms)
  first line of snapshot changed? -> load -> reconcile project in place
  write <syncId>.status.json  (plugin reads it to show Synth V's state)
```

- **Full snapshots, not deltas.** Initial sync and live sync are the same path; a missed update self-heals.
- **Snapshot is a Lua table literal** (`return {...}`), loaded with `load(src, name, "t", {})`.
  No JSON parser needed in Lua, and it is fast. First line is `-- rev N <timestamp>`,
  used as a cheap change token. `complete = true` marks a fully written file.
- **Pairing.** The plugin stores `{syncId, staves, joinHyphenated, verse}` as JSON in the score's
  `synthvSync` meta tag. `active.lua` in the sync folder names the score currently being watched.
  An unlinked Synth V project is offered that score; on OK the script stores `mssSyncId` in project script data.
- **Track mapping.** One ticked staff -> one library note group (script data `mssTrack` = staff eid)
  referenced from its own track. Other tracks and groups are never touched.

### Reconciliation rules (`M.applyTrack`)

- Each Synth V note carries script data: `mssId` (MuseScore chord eid) and the last pushed
  values `mssOnset`, `mssDur`, `mssPitch`, `mssLyric`.
- **Three-way rule:** a field is written only if the snapshot value differs from the last pushed
  value. So a Synth V edit sticks until the same field of the same note changes in MuseScore; then MuseScore wins.
- **Onset is applied as a delta** (`current + (want - lastPushed)`), so a note nudged by hand keeps its nudge when a bar is inserted.
- **Shifts:** runs of consecutive notes moving by the same amount form regions (`M.shiftRegions`);
  automation points (7 parameters) and pitch controls in a region move with it. Notes added by hand
  in Synth V ride along when the managed notes on both sides move equally.
- Managed notes missing from the snapshot are removed. Notes without `mssId` are left alone.
- Time axis: tempo and measure marks are replaced wholesale, but only when the snapshot's time axis changed (key in project script data `mssTimeAxis`).
- One `project:newUndoRecord()` per applied snapshot.

### Lyric mapping (`core.js buildNotes`)

- MuseScore syllabic values: 0 single, 1 begin, 2 end, 3 middle.
- Hyphenated word -> whole word (syllables concatenated) on the first note, `+` on the rest. Toggle in the UI.
- Note with no syllable -> `-` if it follows a sung note with no rest between, else `la`.
- Tied chords merge into one note that keeps the first chord's eid.
- Punctuation stripped; curly apostrophes straightened (both break Synth V dictionary lookup).
- Chords: top note. Voice 1 and verse 1 only.

## Verified platform facts (do not re-research)

MuseScore 4.7.7 plugin API:
- `onScoreStateChanged` **never fires** in any 4.x (no emitter in source; issue #20290, fix PR #34893 unmerged). Polling is the only option.
- No background or docked plugins. `pluginType: "dialog"` window must stay open. QML `Timer` works.
- `FileIO` writes are **only allowed under `~/Documents/MuseScore4` or the temp dir**. Reads are unrestricted. `write` does not create folders.
- Every chord, note, lyric, measure, staff has a stable `eid`. Confirmed stable across lyric edits, pitch and
  duration changes, bar insert, delete-then-undo, and save on a cloud score. No missing or duplicate eids seen.
- Lyric text changes are visible per keystroke while typing, hence the one-poll debounce.
- Reading all 9 staves x 4 voices (2,572 chords) plus JSON cost about 38 ms.
- Tempo text annotations appear duplicated and can conflict at one tick; the plugin reads `cursor.tempo` at those ticks instead.
- Chord `duration` is nominal; `actualDuration` differs inside tuplets (plugin uses `actualDuration`; not yet verified against real tuplets).
- `division` is 480. `api.websocket` / `api.websocketserver` exist but are unused. `Qt.labs.settings` and QML `QtWebSockets` are not bundled.
- MuseScore source for 4.4.4 / 4.6.5 / 4.7.8 was checked out under the session scratchpad (may be gone); API headers are in `src/engraving/api/v1/`.

Synthesizer V Studio 2 Pro 2.3.0 scripting:
- Lua is unsandboxed: `io.open`, `io.popen`, `os.execute`, `load` all work. JavaScript scripts have no file access, so the script must be Lua.
- `SV:setTimeout` loops run indefinitely and honour 50 to 250 ms intervals. No event hooks for outside data.
- `setScriptData` / `getScriptData` work on Note, NoteGroup and Project and persist. **Notes have no `getUUID`** (groups do), so `mssId` script data is the only note identity.
- `setOnset` keeps a note's phonemes, detune and script data. **Automation points and pitch controls do not move with the note**; the script shifts them.
- `SV.QUARTER` = 705600000 blicks. Pitch control type is the field `pc.type`, not a method. `PitchControlCurve:setPoints` takes `{{time, value}, ...}`.
- Lyric conventions: `+` next syllable of the previous word, `-` sustain, `br` breath.
- Project files (`.svp`) are JSON but Synth V does not reload them from disk; import only replaces or appends. Hence the script approach.

## Known limits and open items

- **Repeats and voltas are not unrolled.** The plugin API does not expose playback order; the score syncs as written.
- Gradual tempo changes (rit., accel.) ignored; only tempo markings sync.
- Tempo or time-signature edits made in Synth V are replaced when either changes in MuseScore.
- Unticking a staff leaves its Synth V track in place.
- A joined word is plain concatenation, so abbreviated syllables ("fin-'lly" -> "finlly") need fixing in Synth V (the fix sticks).
- Unverified in the real apps: removing/re-adding the tempo and measure mark at position 0; whether `setMetaTag` inside
  `startCmd`/`endCmd` marks the score dirty so the sync ID persists; the custom-styled checkboxes in the plugin window.
- If the sync ID fails to persist in the score, reopening it would generate a new ID and orphan the linked Synth V project. Watch for this.
- Poll cost runs on MuseScore's UI thread; only ticked staves are read, but keep an eye on it for large scores.
- Later ideas: multiple verses, divisi, unrolled repeats, a thin QML wrapper so plugin logic can reload without restarting MuseScore.

## Working with the user

- They test inside the apps themselves; give short numbered steps and ask what the plugin window shows.
- When behaviour inside either app is uncertain, write a small spike that logs to a file and read the file, rather than guessing.
