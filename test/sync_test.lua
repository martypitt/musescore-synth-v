-- Tests for synthv/MuseScoreSync.lua against a minimal mock of the Synthesizer V
-- scripting API. Run from the repo root:  lua test/sync_test.lua

local Q = 705600000

local function scriptable(obj)
  obj._data = {}
  function obj:setScriptData(k, v) self._data[k] = v end
  function obj:getScriptData(k) return self._data[k] end
  return obj
end

local function newNote()
  local n = scriptable({ onset = 0, dur = 0, pitch = 60, lyrics = "", phonemes = "" })
  function n:setOnset(v) self.onset = v; if self.group then self.group:sort() end end
  function n:getOnset() return self.onset end
  function n:setDuration(v) self.dur = v end
  function n:getDuration() return self.dur end
  function n:setPitch(v) self.pitch = v end
  function n:getPitch() return self.pitch end
  function n:setLyrics(v) self.lyrics = v end
  function n:getLyrics() return self.lyrics end
  function n:getIndexInParent()
    for i, m in ipairs(self.group.notes) do if m == self then return i end end
  end
  return n
end

local function newAutomation()
  local a = { pts = {} }
  function a:add(b, v) self.pts[b] = v end
  function a:remove(b) self.pts[b] = nil end
  function a:getAllPoints()
    local out = {}
    for b, v in pairs(self.pts) do out[#out + 1] = { b, v } end
    table.sort(out, function(x, y) return x[1] < y[1] end)
    return out
  end
  return a
end

local uuidCounter = 0
local function newGroup()
  uuidCounter = uuidCounter + 1
  local g = scriptable({ notes = {}, params = {}, pcs = {}, uuid = "g" .. uuidCounter, name = "" })
  function g:sort() table.sort(self.notes, function(a, b) return a.onset < b.onset end) end
  function g:setName(v) self.name = v end
  function g:getUUID() return self.uuid end
  function g:getNumNotes() return #self.notes end
  function g:getNote(i) return self.notes[i] end
  function g:addNote(n) n.group = self; self.notes[#self.notes + 1] = n; self:sort() end
  function g:removeNote(i) table.remove(self.notes, i) end
  function g:getParameter(name)
    self.params[name] = self.params[name] or newAutomation()
    return self.params[name]
  end
  function g:getNumPitchControls() return #self.pcs end
  function g:getPitchControl(i) return self.pcs[i] end
  return g
end

local function newPitchControl(pos)
  local pc = { pos = pos }
  function pc:getPosition() return self.pos end
  function pc:setPosition(v) self.pos = v end
  return pc
end

local function newProject()
  local axis = { tempo = { { position = 0, bpm = 120 } }, measures = { { position = 0, numerator = 4, denominator = 4 } } }
  function axis:getAllTempoMarks() local c = {}; for i, m in ipairs(self.tempo) do c[i] = m end; return c end
  function axis:getAllMeasureMarks() local c = {}; for i, m in ipairs(self.measures) do c[i] = m end; return c end
  function axis:removeTempoMark(pos)
    for i, m in ipairs(self.tempo) do if m.position == pos then table.remove(self.tempo, i); return end end
  end
  function axis:removeMeasureMark(pos)
    for i, m in ipairs(self.measures) do if m.position == pos then table.remove(self.measures, i); return end end
  end
  function axis:addTempoMark(b, bpm) self.tempo[#self.tempo + 1] = { position = b, bpm = bpm } end
  function axis:addMeasureMark(m, n, d) self.measures[#self.measures + 1] = { position = m, numerator = n, denominator = d } end

  local p = scriptable({ groups = {}, tracks = {}, undo = 0, axis = axis })
  function p:getTimeAxis() return self.axis end
  function p:newUndoRecord() self.undo = self.undo + 1 end
  function p:getNumNoteGroupsInLibrary() return #self.groups end
  function p:getNoteGroup(i) return self.groups[i] end
  function p:addNoteGroup(g) self.groups[#self.groups + 1] = g end
  function p:getNumTracks() return #self.tracks end
  function p:getTrack(i) return self.tracks[i] end
  function p:addTrack(t) self.tracks[#self.tracks + 1] = t end
  return p
end

SV = { QUARTER = Q }
function SV:create(kind)
  if kind == "Note" then return newNote() end
  if kind == "NoteGroup" then return newGroup() end
  if kind == "NoteGroupReference" then
    local r = {}
    function r:setTarget(g) self.target = g end
    function r:getTarget() return self.target end
    function r:setTimeOffset() end
    function r:setPitchOffset() end
    return r
  end
  if kind == "Track" then
    local t = { refs = {} }
    function t:setName(v) self.name = v end
    function t:addGroupReference(r) self.refs[#self.refs + 1] = r end
    function t:getNumGroups() return #self.refs end
    function t:getGroupReference(i) return self.refs[i] end
    return t
  end
  error("unknown kind " .. kind)
end

dofile("synthv/MuseScoreSync.lua")
local M = MuseScoreSync

---------------------------------------------------------------------------
local failures, checks = 0, 0
local function eq(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local function note(id, tick, dur, pitch, lyric)
  return { id = id, tick = tick, dur = dur, pitch = pitch, lyric = lyric }
end

local function snapshot(notes, extra)
  local s = {
    division = 480,
    tempo = { { tick = 0, bpm = 93 } },
    measures = { { measure = 0, num = 6, den = 8 } },
    tracks = { { id = "staff-a", name = "Lead", notes = notes } }
  }
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

local function byId(group, id)
  for _, n in ipairs(group.notes) do
    if n:getScriptData("mssId") == id then return n end
  end
end

-- initial sync ------------------------------------------------------------
local project = newProject()
local base = {
  note("a", 0, 480, 60, "hello"),
  note("b", 480, 480, 62, "+"),
  note("c", 960, 480, 64, "world"),
  note("d", 1920, 480, 65, "again")
}
local stats = M.apply(project, snapshot(base))
local group = project.groups[1]
eq(stats.created, 4, "initial: created")
eq(#project.tracks, 1, "initial: one track added")
eq(project.tracks[1].name, "Lead", "initial: track name")
eq(#group.notes, 4, "initial: notes in group")
eq(byId(group, "c").onset, 2 * Q, "initial: onset in blicks")
eq(byId(group, "c").lyrics, "world", "initial: lyric")
eq(project.axis.tempo[1].bpm, 93, "initial: tempo")
eq(project.axis.measures[1].numerator, 6, "initial: time signature")
eq(#project.axis.tempo, 1, "initial: old tempo mark replaced")

-- idempotent --------------------------------------------------------------
stats = M.apply(project, snapshot(base))
eq(stats.created + stats.updated + stats.removed, 0, "repeat: nothing to do")
eq(stats.timeAxis, false, "repeat: time axis untouched")
eq(#project.tracks, 1, "repeat: no second track")

-- Synth V edits stick until MuseScore changes the same field ---------------
byId(group, "c"):setLyrics("whirled")      -- lyric fixed by hand in Synth V
byId(group, "c").phonemes = "w er l d"
byId(group, "a"):setPitch(61)              -- pitch changed by hand in Synth V
local edit = {
  note("a", 0, 480, 60, "hello"),
  note("b", 480, 480, 62, "+"),
  note("c", 960, 240, 64, "world"),        -- only the duration changed in MuseScore
  note("d", 1920, 480, 65, "again")
}
stats = M.apply(project, snapshot(edit))
eq(stats.updated, 1, "tweak: one note updated")
eq(byId(group, "c").dur, Q / 2, "tweak: duration pushed")
eq(byId(group, "c").lyrics, "whirled", "tweak: hand-edited lyric kept")
eq(byId(group, "c").phonemes, "w er l d", "tweak: phonemes kept")
eq(byId(group, "a").pitch, 61, "tweak: hand-edited pitch kept")

edit[3] = note("c", 960, 240, 64, "word")  -- now MuseScore changes that lyric
M.apply(project, snapshot(edit))
eq(byId(group, "c").lyrics, "word", "tweak: MuseScore lyric change wins")

-- bar inserted before note c: everything from c on moves by 1440 ticks ------
local pitchDelta = group:getParameter("pitchDelta")
pitchDelta:add(0.5 * Q, 10)                -- inside note a: must stay
pitchDelta:add(2.25 * Q, 20)               -- inside note c: must move
pitchDelta:add(3.5 * Q, 30)                -- in the rest between c and d: must move
group.pcs[1] = newPitchControl(2.1 * Q)
group.pcs[2] = newPitchControl(0.2 * Q)
byId(group, "d"):setOnset(4 * Q + 1000)    -- nudged by hand in Synth V
local hand = newNote()                     -- note added by hand between c and d
hand:setOnset(3 * Q); hand:setDuration(Q / 2); hand:setLyrics("extra")
group:addNote(hand)

local shifted = {
  note("a", 0, 480, 60, "hello"),
  note("b", 480, 480, 62, "+"),
  note("c", 960 + 1440, 240, 64, "word"),
  note("d", 1920 + 1440, 480, 65, "again")
}
stats = M.apply(project, snapshot(shifted))
local bar = 3 * Q
eq(byId(group, "c").onset, 2 * Q + bar, "shift: note c moved")
eq(byId(group, "d").onset, 4 * Q + 1000 + bar, "shift: nudged note keeps its nudge")
eq(hand.onset, 3 * Q + bar, "shift: hand-added note rides along")
eq(byId(group, "a").onset, 0, "shift: earlier note untouched")
eq(pitchDelta.pts[0.5 * Q], 10, "shift: automation before the insert stays")
eq(pitchDelta.pts[2.25 * Q + bar], 20, "shift: automation inside moved note follows")
eq(pitchDelta.pts[3.5 * Q + bar], 30, "shift: automation in the rest follows")
eq(pitchDelta.pts[2.25 * Q], nil, "shift: old automation point gone")
eq(group.pcs[1].pos, 2.1 * Q + bar, "shift: pitch control follows")
eq(group.pcs[2].pos, 0.2 * Q, "shift: earlier pitch control stays")
eq(byId(group, "c").lyrics, "word", "shift: lyric untouched")

stats = M.apply(project, snapshot(shifted))
eq(stats.updated, 0, "shift: stable afterwards")
eq(byId(group, "d").onset, 4 * Q + 1000 + bar, "shift: no drift on re-apply")

-- removal and addition -------------------------------------------------------
local fewer = { shifted[1], shifted[3], shifted[4], note("e", 4800, 480, 67, "new") }
stats = M.apply(project, snapshot(fewer))
eq(stats.removed, 1, "remove: one removed")
eq(stats.created, 1, "remove: one created")
eq(byId(group, "b"), nil, "remove: note b gone")
eq(hand.group, group, "remove: hand-added note still there")
eq(#group.notes, 5, "remove: note count")

-- tempo change ---------------------------------------------------------------
stats = M.apply(project, snapshot(fewer, { tempo = { { tick = 0, bpm = 96 }, { tick = 2880, bpm = 120 } } }))
eq(stats.timeAxis, true, "tempo: applied")
eq(#project.axis.tempo, 2, "tempo: two marks")
eq(project.axis.tempo[2].position, 6 * Q, "tempo: second mark position")

-- deleted track is recreated, group reused ------------------------------------
project.tracks = {}
M.apply(project, snapshot(fewer))
eq(#project.tracks, 1, "track: recreated")
eq(#project.groups, 1, "track: group reused")

-- shiftRegions -----------------------------------------------------------------
local regions = M.shiftRegions({
  { onset = 0, delta = 0 }, { onset = 10, delta = 5 }, { onset = 20, delta = 5 },
  { onset = 30, delta = 0 }, { onset = 40, delta = -3 }
})
eq(#regions, 2, "regions: count")
eq(regions[1].from, 10, "regions: first from")
eq(regions[1].to, 30, "regions: first to")
eq(regions[2].to, math.huge, "regions: tail is open ended")

-- a note whose id changed (saved, or deleted and retyped) keeps its tweaks -------------
do
  local p = newProject()
  M.apply(p, snapshot({ note("tmp-1", 0, 480, 60, "one"), note("x", 480, 480, 62, "two") }))
  local g = p.groups[1]
  byId(g, "tmp-1").phonemes = "w ah n"
  local s = M.apply(p, snapshot({ note("real-eid", 0, 240, 60, "one"), note("x", 480, 480, 62, "two") }))
  eq(s.created, 0, "adopt: nothing created")
  eq(s.removed, 0, "adopt: nothing removed")
  eq(byId(g, "real-eid").phonemes, "w ah n", "adopt: tweaks kept under the new id")
  eq(byId(g, "real-eid").dur, Q / 2, "adopt: other changes still applied")
  eq(byId(g, "tmp-1"), nil, "adopt: old id gone")
  -- a different pitch at that position is a different note
  s = M.apply(p, snapshot({ note("other", 0, 240, 67, "one"), note("x", 480, 480, 62, "two") }))
  eq(s.created, 1, "adopt: different pitch is recreated")
  eq(s.removed, 1, "adopt: and the old one removed")
end

eq(M.sameScore(nil, { title = "A" }), true, "relink: old id never wrote a snapshot")
eq(M.sameScore({ title = "A" }, { title = "A" }), true, "relink: same title")
eq(M.sameScore({ title = "A" }, { title = "B" }), false, "relink: different score")

-- linking an unlinked project ----------------------------------------------------
eq(M.linkDecision(nil, "/a/b.svp"), "none", "link: nothing active")
eq(M.linkDecision({ syncId = "x" }, ""), "ask", "link: no project named, ask")
eq(M.linkDecision({ syncId = "x", projectPath = "/a/Song.svp" }, "/a/Song.svp"), "link", "link: same path")
eq(M.linkDecision({ syncId = "x", projectPath = "/a/Song.svp" }, "Song.svp"), "link", "link: same file name")
eq(M.linkDecision({ syncId = "x", projectPath = "/a/Song.svp" }, "/a/Other.svp"), "ask", "link: different project, ask")
eq(M.linkDecision({ syncId = "x", projectPath = "/a/Song.svp" }, ""), "ask", "link: unsaved project, ask")

print(checks .. " checks, " .. failures .. " failed")
os.exit(failures == 0 and 0 or 1)
