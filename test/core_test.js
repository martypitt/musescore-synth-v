// Tests for musescore/synthv_sync/core.js. Run: node test/core_test.js
const assert = require("assert");
const C = require("../musescore/synthv_sync/core.js");
const chord = (eid, tick, dur, pitch, text, syllabic, tie) => ({
  eid, tick, dur, pitch, tieBack: tie === "back" || tie === "both", tieFwd: tie === "fwd" || tie === "both",
  lyric: text === undefined || text === null ? null : { text, syllabic: syllabic || 0 }
});
const lyrics = notes => notes.map(n => n.lyric);

// hyphenated word: whole word on the first note, + on the rest
let n = C.buildNotes([
  chord("a", 0, 120, 60, "re", 1), chord("b", 120, 120, 60, "mem", 3), chord("c", 240, 120, 60, "ber", 2),
  chord("d", 360, 120, 60, "it", 0)
]);
assert.deepStrictEqual(lyrics(n), ["remember", "+", "+", "it"]);

// option off: syllables passed through
n = C.buildNotes([chord("a", 0, 120, 60, "re", 1), chord("b", 120, 120, 60, "mem", 2)], { joinHyphenated: false });
assert.deepStrictEqual(lyrics(n), ["re", "mem"]);

// melisma inside a word, and placeholder after a rest
n = C.buildNotes([
  chord("a", 0, 120, 60, "fin", 1), chord("b", 120, 120, 62), chord("c", 240, 120, 60, "‘lly,", 2),
  chord("d", 600, 120, 60), chord("e", 720, 120, 60)
]);
assert.deepStrictEqual(lyrics(n), ["finlly", "-", "+", "la", "-"]);

// ties merge into one note that keeps the first id; lyric and pitch preserved
n = C.buildNotes([
  chord("a", 0, 480, 60, "long", 0, "fwd"), chord("b", 480, 240, 60, null, 0, "back"), chord("c", 720, 240, 62, "next")
]);
assert.deepStrictEqual(n, [
  { id: "a", tick: 0, dur: 720, pitch: 60, lyric: "long" }, { id: "c", tick: 720, dur: 240, pitch: 62, lyric: "next" }
]);

// punctuation and curly apostrophes
assert.strictEqual(C.cleanLyric("could’ve,", true), "could've");
assert.strictEqual(C.cleanLyric("Way'\"", true), "Way'");
assert.strictEqual(C.cleanLyric("“Hey!”", true), "Hey");
assert.strictEqual(C.cleanLyric("n’t", true), "n't");

// orphan END syllable is passed through rather than swallowed
n = C.buildNotes([chord("a", 0, 120, 60, "ing", 2)]);
assert.deepStrictEqual(lyrics(n), ["ing"]);

// time signature marks only where the measure length changes
assert.deepStrictEqual(
  C.buildMeasureMarks([{ num: 6, den: 8 }, { num: 6, den: 8 }, { num: 9, den: 8 }, { num: 6, den: 8 }]),
  [{ measure: 0, num: 6, den: 8 }, { measure: 2, num: 9, den: 8 }, { measure: 3, num: 6, den: 8 }]);

// tempo marks: duplicates collapse, last at a tick wins, always one at 0
assert.deepStrictEqual(
  C.buildTempoMarks([{ tick: 0, bpm: 93 }, { tick: 0, bpm: 93 }, { tick: 960, bpm: 78 }, { tick: 960, bpm: 120 }, { tick: 1920, bpm: 120 }]),
  [{ tick: 0, bpm: 93 }, { tick: 960, bpm: 120 }]);
assert.deepStrictEqual(C.buildTempoMarks([{ tick: 480, bpm: 100 }]), [{ tick: 0, bpm: 100 }]);
assert.deepStrictEqual(C.buildTempoMarks([]), [{ tick: 0, bpm: 120 }]);

// Lua serialisation round-trips through a real Lua interpreter
const { execFileSync } = require("child_process");
const value = { rev: 3, title: 'It’s "q" \\ \u{1F600}', list: [1, 2.5, true, "x"], nested: { a: "b" } };
const out = execFileSync("lua", ["-e",
  "local t = " + C.toLua(value) + " io.write(t.rev, '|', t.title, '|', #t.list, '|', tostring(t.list[3]), '|', t.nested.a)"]).toString();
assert.strictEqual(out, '3|It’s "q" \\ \u{1F600}|4|true|b');

// notes MuseScore has not given an eid yet all share a placeholder
{
  const P = "//////////P_//////////P";
  assert.ok(C.isPlaceholderEid(P) && C.isPlaceholderEid("") && !C.isPlaceholderEid("lIgeHrCWFuI_BcEADZ+ePxH"));
  const state = {};
  const first = C.assignIds([chord("real", 0, 120, 60), chord(P, 120, 120, 62), chord(P, 240, 120, 64)], state);
  const ids = first.map(c => c.eid);
  assert.strictEqual(ids[0], "real");
  assert.ok(ids[1].startsWith("tmp-") && ids[2].startsWith("tmp-") && ids[1] !== ids[2]);
  // same ticks next poll: same ids
  let again = C.assignIds([chord("real", 0, 120, 60), chord(P, 120, 120, 62), chord(P, 240, 120, 64)], state);
  assert.deepStrictEqual(again.map(c => c.eid), ids);
  // a bar inserted before them: all moved, ids carried by order
  again = C.assignIds([chord("real", 0, 120, 60), chord(P, 1560, 120, 62), chord(P, 1680, 120, 64)], state);
  assert.deepStrictEqual(again.map(c => c.eid), ids);
  // one more new note elsewhere: existing ones keep theirs, the new one gets a fresh id
  again = C.assignIds([chord(P, 0, 120, 60), chord(P, 1560, 120, 62), chord(P, 1680, 120, 64)], state);
  assert.deepStrictEqual(again.slice(1).map(c => c.eid), ids.slice(1));
  assert.ok(again[0].eid.startsWith("tmp-") && ids.indexOf(again[0].eid) < 0);
  // saved: real eids arrive and are used as they are
  again = C.assignIds([chord("a", 0, 120, 60), chord("b", 1560, 120, 62), chord("c", 1680, 120, 64)], state);
  assert.deepStrictEqual(again.map(c => c.eid), ["a", "b", "c"]);
}

console.log("core tests passed");
