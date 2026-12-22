// SynthV Sync: watches the open score and keeps a snapshot of its vocal staves
// up to date for the "MuseScore Sync" script running in Synthesizer V.
//
// MuseScore 4 never tells plugins about edits (onScoreStateChanged is dead), so
// this polls the chosen staves a few times a second and writes a new snapshot
// once the score has stopped changing for one poll.
//
// Files live in ~/Documents/MuseScore4/SynthVSync/ because MuseScore only lets
// plugins write under its own user data folder.
import QtQuick
import QtQuick.Controls
import MuseScore 3.0
import FileIO 3.0
import "core.js" as Core

MuseScore {
    id: root
    title: "SynthV Sync"
    description: "Live sync of vocal staves to Synthesizer V Studio"
    version: "0.1.0"
    pluginType: "dialog"
    requiresScore: true
    width: 420
    height: 500

    readonly property int pollMs: 250
    property string syncDir: ""
    property string syncId: ""
    property var staffRows: []          // [{ idx, id, name, lyricCount, selected }]
    property bool joinHyphenated: true
    property int verse: 0

    property string seenSig: ""
    property string writtenSig: ""
    property int rev: 0
    property real pollCost: 0
    property string pushedAt: ""
    property string errorText: ""
    property string svStatus: "Waiting for Synthesizer V (run Scripts > MuseScore Sync there)"
    property int pollCount: 0
    property var idState: ({})          // per staff: temporary ids for notes MuseScore has not given an eid yet

    FileIO { id: snapshotFile; onError: function (msg) { root.errorText = msg } }
    FileIO { id: activeFile; onError: function (msg) { root.errorText = msg } }
    FileIO { id: statusFile }
    Timer {
        id: timer
        interval: root.pollMs
        repeat: true
        onTriggered: root.poll()
    }

    onRun: {
        syncDir = snapshotFile.homePath() + "/Documents/MuseScore4/SynthVSync/"
        loadSettings()
        discoverStaves()
        snapshotFile.source = syncDir + syncId + ".snapshot.lua"
        statusFile.source = syncDir + syncId + ".status.json"
        activeFile.source = syncDir + "active.lua"
        writeActive()
        timer.start()
        poll()
    }

    function attempt(fn, fallback) {
        try {
            var v = fn()
            return (v === undefined || v === null) ? fallback : v
        } catch (e) {
            return fallback
        }
    }

    function scoreTitle() {
        return attempt(function () { return curScore.scoreName }, "") || attempt(function () { return curScore.title }, "") || "untitled"
    }

    function writeActive() {
        activeFile.write("return " + Core.toLua({ syncId: syncId, title: scoreTitle() }) + "\n")
    }

    // ---- settings, stored in the score itself --------------------------------

    function loadSettings() {
        var saved = {}
        try { saved = JSON.parse(curScore.metaTag("synthvSync") || "{}") } catch (e) { saved = {} }
        syncId = saved.syncId || ""
        if (saved.joinHyphenated !== undefined) joinHyphenated = saved.joinHyphenated
        if (saved.verse !== undefined) verse = saved.verse
        root.savedStaves = saved.staves || null
        if (!syncId) {
            // Prefer an id derived from the score itself (its first measure's
            // eid), so the link survives even if the meta tag never gets saved.
            var eid = attempt(function () { return curScore.firstMeasure.eid }, "")
            syncId = Core.isPlaceholderEid(eid) ? Core.newSyncId() : "s" + String(eid).replace(/[^A-Za-z0-9]/g, "").substring(0, 20)
            saveSettings()
        }
    }
    property var savedStaves: null

    function saveSettings() {
        var ids = []
        for (var i = 0; i < staffRows.length; i++) {
            if (staffRows[i].selected) ids.push(staffRows[i].id)
        }
        var value = JSON.stringify({
            syncId: syncId,
            staves: staffRows.length ? ids : savedStaves,
            joinHyphenated: joinHyphenated,
            verse: verse
        })
        if (curScore.metaTag("synthvSync") === value) return
        // startCmd/endCmd so the score is marked as changed and the tag gets saved
        try {
            curScore.startCmd()
            curScore.setMetaTag("synthvSync", value)
            curScore.endCmd()
        } catch (e) {
            curScore.setMetaTag("synthvSync", value)
        }
    }

    // ---- staves ----------------------------------------------------------------

    function discoverStaves() {
        var names = {}
        var parts = curScore.parts
        for (var p = 0; p < parts.length; p++) {
            var part = parts[p]
            var first = Math.floor(part.startTrack / 4)
            var last = Math.floor((part.endTrack - 1) / 4)
            for (var s = first; s <= last; s++) {
                var label = part.longName || part.partName || ("Part " + (p + 1))
                names[s] = (last > first) ? label + " (staff " + (s - first + 1) + ")" : label
            }
        }
        var counts = {}
        var cursor = curScore.newCursor()
        var rows = []
        for (var idx = 0; idx < curScore.nstaves; idx++) {
            var count = 0
            cursor.staffIdx = idx
            cursor.voice = 0
            cursor.rewind(Cursor.SCORE_START)
            while (cursor.segment) {
                var el = cursor.element
                if (el && el.type === Element.CHORD && el.lyrics && el.lyrics.length) count++
                cursor.next()
            }
            var id = attempt(function () { return curScore.staves[idx].eid }, "") || ("staff-" + idx)
            rows.push({
                idx: idx,
                id: id,
                name: names[idx] || ("Staff " + (idx + 1)),
                lyricCount: count,
                selected: savedStaves ? savedStaves.indexOf(id) >= 0 : count > 0
            })
        }
        staffRows = rows
    }

    function toggleStaff(i, on) {
        var rows = staffRows.slice()
        rows[i].selected = on
        staffRows = rows
        saveSettings()
    }

    // ---- reading the score -------------------------------------------------------

    function ticksOf(f) {
        if (f === undefined || f === null) return 0
        return (typeof f === "number") ? f : f.ticks
    }

    function readStaff(cursor, staffIdx) {
        var chords = []
        cursor.staffIdx = staffIdx
        cursor.voice = 0
        cursor.rewind(Cursor.SCORE_START)
        while (cursor.segment) {
            var el = cursor.element
            if (el && el.type === Element.CHORD) {
                var notes = el.notes
                var top = notes[0]
                for (var i = 1; i < notes.length; i++) {
                    if (notes[i].pitch > top.pitch) top = notes[i]
                }
                var lyric = null
                var ll = el.lyrics
                for (var j = 0; ll && j < ll.length; j++) {
                    if (ll[j].verse === verse) {
                        lyric = { text: attempt(function () { return ll[j].plainText }, ll[j].text), syllabic: ll[j].syllabic }
                        break
                    }
                }
                chords.push({
                    eid: el.eid,
                    tick: cursor.tick,
                    dur: ticksOf(attempt(function () { return el.actualDuration }, el.duration)),
                    pitch: top.pitch,
                    tieBack: !!top.tieBack,
                    tieFwd: !!top.tieForward,
                    lyric: lyric
                })
            }
            cursor.next()
        }
        return chords
    }

    function readTimeline(cursor) {
        var measures = []
        var m = curScore.firstMeasure
        while (m) {
            measures.push({ num: m.timesigActual.numerator, den: m.timesigActual.denominator })
            m = m.nextMeasure
        }
        // Tempo: find where tempo markings sit, then ask the score for the
        // tempo actually in force there (markings can be stacked or hidden).
        var ticks = { 0: true }
        var seg = curScore.firstSegment()
        while (seg) {
            var ann = seg.annotations
            for (var i = 0; ann && i < ann.length; i++) {
                if (ann[i].type === Element.TEMPO_TEXT) ticks[seg.tick] = ann[i].tempo
            }
            seg = seg.next
        }
        var tempos = []
        cursor.staffIdx = 0
        cursor.voice = 0
        for (var t in ticks) {
            var tick = Number(t)
            var beatsPerSecond = attempt(function () {
                cursor.rewindToTick(tick)
                return cursor.tempo
            }, 0)
            if (!(beatsPerSecond > 0) && ticks[t] !== true) beatsPerSecond = ticks[t]
            if (beatsPerSecond > 0) tempos.push({ tick: tick, bpm: beatsPerSecond * 60 })
        }
        return { measures: Core.buildMeasureMarks(measures), tempo: Core.buildTempoMarks(tempos) }
    }

    function staffIdState(staffId) {
        if (!idState[staffId]) idState[staffId] = {}
        return idState[staffId]
    }

    function buildSnapshot() {
        var cursor = curScore.newCursor()
        var tracks = []
        for (var i = 0; i < staffRows.length; i++) {
            var row = staffRows[i]
            if (!row.selected || row.idx >= curScore.nstaves) continue
            tracks.push({
                id: row.id,
                name: row.name,
                notes: Core.buildNotes(Core.assignIds(readStaff(cursor, row.idx), staffIdState(row.id)),
                                       { joinHyphenated: joinHyphenated })
            })
        }
        var timeline = readTimeline(cursor)
        return {
            format: 1,
            syncId: syncId,
            title: scoreTitle(),
            division: division,
            tempo: timeline.tempo,
            measures: timeline.measures,
            tracks: tracks
        }
    }

    // ---- poll loop -----------------------------------------------------------------

    function poll() {
        if (!curScore) return
        try {
            var started = Date.now()
            var snapshot = buildSnapshot()
            var sig = JSON.stringify(snapshot)
            pollCost = Date.now() - started
            pollCount++

            if (sig !== seenSig) {
                seenSig = sig                 // still changing: wait one more poll
            } else if (sig !== writtenSig) {
                rev++
                snapshot.rev = rev
                snapshot.complete = true
                var ok = snapshotFile.write("-- rev " + rev + " " + Date.now() + "\nreturn " + Core.toLua(snapshot) + "\n")
                if (ok) {
                    writtenSig = sig
                    pushedAt = new Date().toLocaleTimeString()
                    errorText = ""
                } else if (!errorText) {
                    errorText = "Could not write to " + syncDir + " (does the folder exist?)"
                }
            }
            if (pollCount % 4 === 0) readStatus()
        } catch (e) {
            errorText = String(e)
        }
    }

    function readStatus() {
        if (!statusFile.exists()) return
        var s
        try { s = JSON.parse(statusFile.read()) } catch (e) { return }
        if (!s) return
        if (s.ok === false) {
            svStatus = "Synthesizer V error: " + s.error
        } else if (s.rev === rev) {
            svStatus = "Synthesizer V is up to date (" + s.at + ")"
        } else if (s.rev > rev) {
            svStatus = "Synthesizer V last synced at " + s.at + " (before this window opened)"
        } else {
            svStatus = "Synthesizer V is behind: is the MuseScore Sync script running?"
        }
    }

    // ---- UI ----------------------------------------------------------------------------

    Rectangle {
        anchors.fill: parent
        color: "#f4f4f4"

        Column {
            anchors.fill: parent
            anchors.margins: 14
            spacing: 8

            Text {
                width: parent.width
                color: "#555"
                wrapMode: Text.WordWrap
                text: "In Synthesizer V, run Scripts > MuseScore Sync once per session. "
                    + "To hear it on MuseScore playback, use the Synthesizer V instrument in MuseScore's mixer."
            }

            Rectangle { width: parent.width; height: 1; color: "#ccc" }

            Text {
                width: parent.width
                color: "#111"
                font.bold: true
                text: "Staves to sync"
            }

            ListView {
                id: staffList
                width: parent.width
                height: 170
                clip: true
                model: root.staffRows
                delegate: CheckBox {
                    id: staffBox
                    width: staffList.width
                    height: 26
                    checked: modelData.selected
                    text: modelData.name + (modelData.lyricCount ? "  (" + modelData.lyricCount + " lyrics)" : "")
                    onToggled: root.toggleStaff(index, checked)
                    contentItem: Text {
                        text: staffBox.text
                        color: "#111"
                        leftPadding: staffBox.indicator.width + 6
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                }
            }

            CheckBox {
                id: joinBox
                checked: root.joinHyphenated
                text: "Hyphenated words: whole word on first note, + on the rest"
                onToggled: { root.joinHyphenated = checked; root.saveSettings() }
                contentItem: Text {
                    text: joinBox.text
                    color: "#111"
                    leftPadding: joinBox.indicator.width + 6
                    verticalAlignment: Text.AlignVCenter
                }
            }

            Rectangle { width: parent.width; height: 1; color: "#ccc" }

            Text {
                width: parent.width
                color: "#111"
                wrapMode: Text.WordWrap
                text: "Keep this window open while you work.\n"
                    + (root.pushedAt ? "Last change sent " + root.pushedAt + " (revision " + root.rev + ")" : "Nothing sent yet")
                    + "\n" + root.svStatus
                    + "\nReading the score takes " + root.pollCost + " ms"
            }

            Text {
                width: parent.width
                visible: root.errorText !== ""
                color: "#b00020"
                wrapMode: Text.WordWrap
                text: "Error: " + root.errorText
            }
        }
    }
}
