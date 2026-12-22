// Pure logic for the MuseScore side of the sync. No MuseScore or Qt APIs here,
// so it runs unchanged inside the plugin (QML import) and under node for tests.
//
// Input: raw chords read from a staff, in score order:
//   { eid, tick, dur, pitch, tieBack, tieFwd, lyric: {text, syllabic} | null }
// Output: the notes Synthesizer V should have:
//   { id, tick, dur, pitch, lyric }

var SYL_SINGLE = 0, SYL_BEGIN = 1, SYL_END = 2, SYL_MIDDLE = 3;

var DEFAULT_OPTIONS = {
    joinHyphenated: true,   // whole word on first syllable, "+" on the rest
    melismaLyric: "-",      // note with no lyric that continues the previous one
    emptyLyric: "la",       // note with no lyric at the start of a phrase
    stripPunctuation: true
};

function cleanLyric(text, strip) {
    var t = String(text === undefined || text === null ? "" : text);
    // curly apostrophes break Synthesizer V's dictionary lookup
    t = t.replace(/[‘’ʼ]/g, "'");
    if (strip) {
        t = t.replace(/[“”"“”.,;:!?()\[\]{}…—–_~]/g, "");
        t = t.replace(/^['\-\s]+/, "").replace(/[\-\s]+$/, "");
        // a trailing apostrophe is only kept when it follows a letter (singin')
        t = t.replace(/^'+$/, "");
    }
    return t.replace(/\s+/g, " ").trim();
}

// MuseScore gives elements created since the last save a placeholder eid that
// is the same for all of them (all slashes: "//////////P_//////////P"), so it
// cannot identify a note. Anything like that, or any eid seen twice, counts as
// "no id yet".
function isPlaceholderEid(eid) {
    return !eid || /^[\/P_]+$/.test(String(eid));
}

// Give every chord a usable id, in place. Chords with a real eid keep it.
// Chords without one get a temporary id that is carried from poll to poll:
// matched by tick, or by order when the same number of them all moved (a bar
// inserted earlier). state is kept by the caller per staff; pass {} at first.
// When the score is saved the real eid appears and the Synthesizer V side
// re-attaches the note by position and pitch.
function assignIds(chords, state) {
    var counts = {};
    var i;
    for (i = 0; i < chords.length; i++) {
        var e = chords[i].eid;
        counts[e] = (counts[e] || 0) + 1;
    }
    var temps = [];
    for (i = 0; i < chords.length; i++) {
        if (isPlaceholderEid(chords[i].eid) || counts[chords[i].eid] > 1) temps.push(chords[i]);
    }
    var prev = state.temps || [];
    var byTick = {};
    for (i = 0; i < prev.length; i++) byTick[prev[i].tick] = prev[i].id;
    if (!state.session) state.session = newSyncId().substring(0, 6);
    state.counter = state.counter || 0;

    var sameCount = (prev.length === temps.length);
    var used = {};
    var next = [];
    for (i = 0; i < temps.length; i++) {
        var id = byTick[temps[i].tick];
        if (id && used[id]) id = null;
        if (!id && sameCount && !used[prev[i].id] && byTick[temps[i].tick] === undefined) id = prev[i].id;
        if (!id || used[id]) {
            state.counter++;
            id = "tmp-" + state.session + "-" + state.counter;
        }
        used[id] = true;
        temps[i].eid = id;
        next.push({ tick: temps[i].tick, id: id });
    }
    state.temps = next;
    return chords;
}

// Merge tied chords into single notes. The merged note keeps the id of the
// first chord in the tie chain, so lengthening a tie never changes identity.
function mergeTies(chords) {
    var out = [];
    var open = null;
    for (var i = 0; i < chords.length; i++) {
        var c = chords[i];
        if (open && c.tieBack && c.pitch === open.pitch && c.tick === open.tick + open.dur) {
            open.dur += c.dur;
            if (!open.lyric && c.lyric) open.lyric = c.lyric;
        } else {
            open = { id: c.eid, tick: c.tick, dur: c.dur, pitch: c.pitch, lyric: c.lyric || null };
            out.push(open);
        }
        if (!c.tieFwd) open = null;
    }
    return out;
}

function buildNotes(chords, options) {
    var opt = {};
    var k;
    for (k in DEFAULT_OPTIONS) opt[k] = DEFAULT_OPTIONS[k];
    for (k in (options || {})) opt[k] = options[k];

    var notes = mergeTies(chords);
    var result = [];
    var wordStart = null;     // result entry holding the word being assembled
    var prevEnd = -1;         // tick where the previous note ended
    var prevSung = false;     // previous note carried or continued a lyric

    for (var i = 0; i < notes.length; i++) {
        var n = notes[i];
        var contiguous = (n.tick <= prevEnd);
        var entry = { id: n.id, tick: n.tick, dur: n.dur, pitch: n.pitch, lyric: "" };
        var text = n.lyric ? cleanLyric(n.lyric.text, opt.stripPunctuation) : "";
        var syl = n.lyric ? n.lyric.syllabic : SYL_SINGLE;

        if (!n.lyric || text === "") {
            // No syllable on this note: a melisma if it follows a sung note
            // without a rest in between, otherwise a placeholder.
            entry.lyric = (contiguous && prevSung) ? opt.melismaLyric : opt.emptyLyric;
            if (!(contiguous && prevSung)) wordStart = null;
        } else if (!opt.joinHyphenated || syl === SYL_SINGLE) {
            entry.lyric = text;
            wordStart = null;
        } else if (syl === SYL_BEGIN) {
            entry.lyric = text;
            wordStart = entry;
        } else {
            // MIDDLE or END
            if (wordStart) {
                wordStart.lyric += text;
                entry.lyric = "+";
            } else {
                entry.lyric = text;   // orphan syllable: no BEGIN before it
            }
            if (syl === SYL_END) wordStart = null;
        }

        result.push(entry);
        prevEnd = n.tick + n.dur;
        prevSung = true;
    }
    return result;
}

// Time signature marks: one wherever the actual measure length changes.
// measures: [{ num, den }] in order.
function buildMeasureMarks(measures) {
    var marks = [];
    var last = "";
    for (var i = 0; i < measures.length; i++) {
        var key = measures[i].num + "/" + measures[i].den;
        if (key !== last) {
            marks.push({ measure: i, num: measures[i].num, den: measures[i].den });
            last = key;
        }
    }
    return marks;
}

// tempos: [{ tick, bpm }] possibly duplicated/unsorted. Last one at a tick wins.
function buildTempoMarks(tempos) {
    var byTick = {};
    for (var i = 0; i < tempos.length; i++) {
        var t = tempos[i];
        if (t.bpm > 0) byTick[t.tick] = Math.round(t.bpm * 1000) / 1000;
    }
    var ticks = Object.keys(byTick).map(Number).sort(function (a, b) { return a - b; });
    var marks = [];
    for (var j = 0; j < ticks.length; j++) {
        var bpm = byTick[ticks[j]];
        if (marks.length && marks[marks.length - 1].bpm === bpm) continue;
        marks.push({ tick: ticks[j], bpm: bpm });
    }
    if (!marks.length || marks[0].tick !== 0) {
        marks.unshift({ tick: 0, bpm: marks.length ? marks[0].bpm : 120 });
        if (marks.length > 1 && marks[1].bpm === marks[0].bpm) marks.splice(1, 1);
    }
    return marks;
}

// Serialise a JS value as a Lua table literal. The Synthesizer V script loads
// the snapshot with Lua's own parser, which is much faster than decoding JSON
// in a script, and needs no JSON library there.
function toLua(v) {
    if (v === null || v === undefined) return "nil";
    if (typeof v === "boolean") return v ? "true" : "false";
    if (typeof v === "number") return isFinite(v) ? String(v) : "0";
    if (typeof v === "string") return luaString(v);
    var parts = [];
    var i;
    if (Array.isArray(v)) {
        for (i = 0; i < v.length; i++) parts.push(toLua(v[i]));
        return "{" + parts.join(",") + "}";
    }
    var keys = Object.keys(v);
    for (i = 0; i < keys.length; i++) {
        if (v[keys[i]] === undefined) continue;
        parts.push("[" + luaString(keys[i]) + "]=" + toLua(v[keys[i]]));
    }
    return "{" + parts.join(",") + "}";
}

function luaString(s) {
    var out = '"';
    for (var i = 0; i < s.length; i++) {
        var c = s.charCodeAt(i);
        if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
            var d = s.charCodeAt(i + 1);
            if (d >= 0xDC00 && d <= 0xDFFF) {
                c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
                i++;
            }
        }
        if (c === 0x22) out += '\\"';
        else if (c === 0x5C) out += "\\\\";
        else if (c >= 0x20 && c < 0x7F) out += s.charAt(i);
        else out += "\\u{" + c.toString(16) + "}";
    }
    return out + '"';
}

function newSyncId() {
    var s = "";
    var chars = "abcdefghijklmnopqrstuvwxyz0123456789";
    for (var i = 0; i < 12; i++) s += chars.charAt(Math.floor(Math.random() * chars.length));
    return s;
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = {
        buildNotes: buildNotes, mergeTies: mergeTies, assignIds: assignIds, isPlaceholderEid: isPlaceholderEid, cleanLyric: cleanLyric,
        buildMeasureMarks: buildMeasureMarks, buildTempoMarks: buildTempoMarks,
        toLua: toLua, newSyncId: newSyncId
    };
}
