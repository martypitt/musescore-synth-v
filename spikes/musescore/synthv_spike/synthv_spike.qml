// Spike: can a MuseScore 4 dialog plugin poll the score cheaply, and are
// element ids (eid) stable enough to track notes across edits?
//
// Polls every 250 ms, and whenever the score content changes writes a log to
//   ~/Documents/MuseScore4/SynthVSync/spike/ms-spike.json
// (MuseScore only lets plugins write under its user data folder or the temp dir)
import QtQuick
import MuseScore 3.0
import FileIO 3.0

MuseScore {
    id: root
    title: "SynthV Sync Spike"
    description: "Feasibility spike for MuseScore -> Synthesizer V live sync"
    version: "0.0.1"
    pluginType: "dialog"
    requiresScore: true
    width: 460
    height: 220

    property var events: []
    property string lastSig: ""
    property var lastChords: ({})
    property var lastSnapshot: null
    property int polls: 0
    property int changes: 0
    property int stateEvents: 0
    property real msLast: 0
    property real msMax: 0
    property real msTotal: 0
    property string lastError: ""
    property string startedAt: ""

    FileIO {
        id: out
        onError: function (msg) { root.lastError = "FileIO: " + msg }
    }

    Timer {
        id: timer
        interval: 250
        repeat: true
        onTriggered: root.poll()
    }

    onRun: {
        out.source = out.homePath() + "/Documents/MuseScore4/SynthVSync/spike/ms-spike.json"
        startedAt = new Date().toISOString()
        timer.start()
        poll()
    }

    // Known not to fire in MuseScore 4.x; counted so the spike confirms it.
    onScoreStateChanged: function (state) {
        stateEvents++
    }

    function attempt(fn, fallback) {
        try { return fn() } catch (e) { return fallback === undefined ? ("ERR " + e) : fallback }
    }

    function fracTicks(f) {
        if (f === undefined || f === null) return null
        if (typeof f === "number") return f
        if (f.ticks !== undefined) return f.ticks
        return String(f)
    }

    function readChords() {
        var chords = []
        var cursor = curScore.newCursor()
        var nstaves = curScore.nstaves
        for (var staff = 0; staff < nstaves; staff++) {
            for (var voice = 0; voice < 4; voice++) {
                cursor.staffIdx = staff
                cursor.voice = voice
                cursor.rewind(Cursor.SCORE_START)
                while (cursor.segment) {
                    var el = cursor.element
                    if (el && el.type === Element.CHORD) {
                        var notes = []
                        for (var i = 0; i < el.notes.length; i++) {
                            var n = el.notes[i]
                            notes.push({
                                pitch: n.pitch,
                                tieBack: !!n.tieBack,
                                tieFwd: !!n.tieForward,
                                eid: attempt(function () { return n.eid })
                            })
                        }
                        var lyrics = []
                        var ll = el.lyrics
                        for (var j = 0; ll && j < ll.length; j++) {
                            var l = ll[j]
                            lyrics.push({
                                text: attempt(function () { return l.plainText }, l.text),
                                syllabic: l.syllabic,
                                verse: attempt(function () { return l.verse }),
                                lyricTicks: attempt(function () { return root.fracTicks(l.lyricTicks) }),
                                eid: attempt(function () { return l.eid })
                            })
                        }
                        chords.push({
                            staff: staff,
                            voice: voice,
                            tick: cursor.tick,
                            dur: attempt(function () { return root.fracTicks(el.duration) }),
                            actualDur: attempt(function () { return root.fracTicks(el.actualDuration) }),
                            eid: attempt(function () { return el.eid }),
                            notes: notes,
                            lyrics: lyrics
                        })
                    }
                    cursor.next()
                }
            }
        }
        return chords
    }

    function readTimeline() {
        var measures = []
        var tempos = []
        var m = curScore.firstMeasure
        var idx = 0
        while (m) {
            var ts = attempt(function () { return m.timesigActual.numerator + "/" + m.timesigActual.denominator })
            var nominal = attempt(function () { return m.timesigNominal.numerator + "/" + m.timesigNominal.denominator })
            measures.push({
                i: idx++,
                tick: attempt(function () { return root.fracTicks(m.tick) }),
                len: attempt(function () { return root.fracTicks(m.ticks) }),
                ts: ts,
                nominal: nominal,
                eid: attempt(function () { return m.eid })
            })
            m = m.nextMeasure
        }
        var seg = curScore.firstSegment()
        while (seg) {
            var ann = seg.annotations
            for (var i = 0; ann && i < ann.length; i++) {
                var a = ann[i]
                if (a.type === Element.TEMPO_TEXT) {
                    tempos.push({
                        tick: seg.tick,
                        tempo: a.tempo,            // quarter notes per second
                        text: attempt(function () { return a.plainText }, a.text),
                        eid: attempt(function () { return a.eid })
                    })
                }
            }
            seg = seg.next
        }
        return { measures: measures, tempos: tempos }
    }

    function chordSummary(c) {
        var p = []
        for (var i = 0; i < c.notes.length; i++) p.push(c.notes[i].pitch)
        var t = []
        for (var j = 0; j < c.lyrics.length; j++) t.push(c.lyrics[j].text)
        return { eid: c.eid, staff: c.staff, voice: c.voice, tick: c.tick, dur: c.dur, pitches: p, lyrics: t }
    }

    // Diff keyed by chord eid: this is what tells us whether eids survive edits.
    function diffByEid(chords) {
        var now = {}
        var noEid = 0
        var dupEid = 0
        for (var i = 0; i < chords.length; i++) {
            var c = chords[i]
            var id = c.eid
            if (!id || String(id).indexOf("ERR") === 0) { noEid++; continue }
            if (now[id]) dupEid++
            now[id] = c
        }
        var added = [], removed = [], changed = []
        var id2
        for (id2 in now) {
            if (!lastChords[id2]) {
                added.push(chordSummary(now[id2]))
            } else if (JSON.stringify(now[id2]) !== JSON.stringify(lastChords[id2])) {
                changed.push({ before: chordSummary(lastChords[id2]), after: chordSummary(now[id2]) })
            }
        }
        for (id2 in lastChords) {
            if (!now[id2]) removed.push(chordSummary(lastChords[id2]))
        }
        lastChords = now
        return {
            chordsTotal: chords.length,
            chordsWithoutEid: noEid,
            duplicateEids: dupEid,
            addedCount: added.length,
            removedCount: removed.length,
            changedCount: changed.length,
            added: added.slice(0, 12),
            removed: removed.slice(0, 12),
            changed: changed.slice(0, 12)
        }
    }

    function poll() {
        if (!curScore) return
        try {
            var t0 = Date.now()
            var chords = readChords()
            var t1 = Date.now()
            var timeline = readTimeline()
            var t2 = Date.now()
            var snapshot = { chords: chords, timeline: timeline }
            var sig = JSON.stringify(snapshot)
            var t3 = Date.now()

            polls++
            msLast = t3 - t0
            msTotal += msLast
            if (msLast > msMax) msMax = msLast

            if (sig !== lastSig) {
                var first = (lastSig === "")
                lastSig = sig
                changes++
                var ev = {
                    at: new Date().toISOString(),
                    poll: polls,
                    ms: { chords: t1 - t0, timeline: t2 - t1, stringify: t3 - t2 },
                    measures: timeline.measures.length,
                    tempos: timeline.tempos,
                    diff: diffByEid(chords)
                }
                if (first) {
                    ev.initial = true
                    ev.diff.added = ev.diff.added.slice(0, 3)
                }
                events.push(ev)
                if (events.length > 300) events.shift()
                lastSnapshot = snapshot
                flush()
            } else if (polls % 20 === 0) {
                flush()
            }
        } catch (e) {
            lastError = String(e)
            flush()
        }
    }

    function flush() {
        out.write(JSON.stringify({
            startedAt: startedAt,
            writtenAt: new Date().toISOString(),
            museScore: attempt(function () { return curScore.mscoreVersion }),
            polls: polls,
            changes: changes,
            onScoreStateChangedCount: stateEvents,
            pollMs: { last: msLast, max: msMax, avg: polls ? msTotal / polls : 0 },
            lastError: lastError,
            events: events,
            latest: lastSnapshot
        }, null, 1))
    }

    Rectangle {
        anchors.fill: parent
        color: "white"
        Text {
            anchors.fill: parent
            anchors.margins: 14
            color: "black"
            wrapMode: Text.WordWrap
            text: "SynthV sync spike: polling every 250 ms. Keep this window open.\n\n"
                + "polls: " + root.polls + "    changes detected: " + root.changes + "\n"
                + "poll cost: last " + root.msLast + " ms, max " + root.msMax + " ms\n"
                + "onScoreStateChanged fired: " + root.stateEvents + " times\n"
                + (root.lastError ? "ERROR: " + root.lastError : "no errors")
        }
    }
}
