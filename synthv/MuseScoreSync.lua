-- MuseScore Sync: keeps the open Synthesizer V project up to date with a score
-- that the MuseScore "SynthV Sync" plugin is watching.
--
-- Run it once per session from the Scripts menu. It stays running, polling the
-- snapshot the plugin writes, until Scripts > Abort All Running Scripts.
--
-- MuseScore owns note onset, duration, pitch, lyric, tempo and time signatures.
-- Everything else in Synthesizer V is left alone, and a field is only pushed
-- when it changed in MuseScore since the last push, so edits made here stick.

function getClientInfo()
  return {
    name = "MuseScore Sync",
    category = "MuseScore Sync",
    author = "musescore-synth-v",
    versionNumber = 1,
    minEditorVersion = 131329 -- 2.1.1: script data on notes
  }
end

local M = {}

M.ROOT = (os.getenv("HOME") or "") .. "/Documents/MuseScore4/SynthVSync/"
M.POLL_MS = 200
M.PARAMS = { "pitchDelta", "vibratoEnv", "loudness", "tension", "breathiness", "voicing", "gender" }

local session = { appliedToken = {}, declined = {}, lastStatus = "" }

---------------------------------------------------------------------------
-- small helpers

local function readAll(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("a")
  f:close()
  return s
end

local function readFirstLine(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("l")
  f:close()
  return s
end

-- Snapshots are Lua table literals; load them with an empty environment so
-- the file cannot call anything.
local function loadTable(path)
  local src = readAll(path)
  if not src then return nil, "missing" end
  local chunk, err = load(src, "=snapshot", "t", {})
  if not chunk then return nil, err end
  local ok, value = pcall(chunk)
  if not ok then return nil, value end
  if type(value) ~= "table" then return nil, "not a table" end
  return value
end

local function jsonString(s)
  s = tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("[%c]", " ")
  return '"' .. s .. '"'
end

local function round(x)
  return math.floor(x + 0.5)
end

local function toBlicks(tick, division)
  return round(tick * SV.QUARTER / division)
end

---------------------------------------------------------------------------
-- time axis

local function timeAxisKey(snap)
  local parts = {}
  for _, t in ipairs(snap.tempo or {}) do
    parts[#parts + 1] = "t" .. t.tick .. "=" .. t.bpm
  end
  for _, m in ipairs(snap.measures or {}) do
    parts[#parts + 1] = "m" .. m.measure .. "=" .. m.num .. "/" .. m.den
  end
  return table.concat(parts, ";")
end

function M.applyTimeAxis(project, snap)
  local key = timeAxisKey(snap)
  if key == "" or project:getScriptData("mssTimeAxis") == key then return false end
  local axis = project:getTimeAxis()

  for _, mark in ipairs(axis:getAllTempoMarks()) do
    pcall(function() axis:removeTempoMark(mark.position) end)
  end
  for _, t in ipairs(snap.tempo or {}) do
    axis:addTempoMark(toBlicks(t.tick, snap.division), t.bpm)
  end

  for _, mark in ipairs(axis:getAllMeasureMarks()) do
    pcall(function() axis:removeMeasureMark(mark.position) end)
  end
  for _, m in ipairs(snap.measures or {}) do
    axis:addMeasureMark(m.measure, m.num, m.den)
  end

  project:setScriptData("mssTimeAxis", key)
  return true
end

---------------------------------------------------------------------------
-- tracks and groups

local function findGroup(project, trackId)
  for i = 1, project:getNumNoteGroupsInLibrary() do
    local g = project:getNoteGroup(i)
    if g:getScriptData("mssTrack") == trackId then return g end
  end
  return nil
end

local function isReferenced(project, group)
  local uuid = group:getUUID()
  for i = 1, project:getNumTracks() do
    local track = project:getTrack(i)
    for j = 1, track:getNumGroups() do
      local target = track:getGroupReference(j):getTarget()
      if target and target:getUUID() == uuid then return true end
    end
  end
  return false
end

local function addTrackFor(project, group, name)
  local ref = SV:create("NoteGroupReference")
  ref:setTarget(group)
  ref:setTimeOffset(0)
  ref:setPitchOffset(0)
  local track = SV:create("Track")
  track:setName(name)
  track:addGroupReference(ref)
  project:addTrack(track)
end

local function ensureGroup(project, t)
  local group = findGroup(project, t.id)
  if not group then
    group = SV:create("NoteGroup")
    group:setName(t.name or "MuseScore")
    group:setScriptData("mssTrack", t.id)
    project:addNoteGroup(group)
  end
  if not isReferenced(project, group) then
    addTrackFor(project, group, t.name or "MuseScore")
  end
  return group
end

---------------------------------------------------------------------------
-- shifting automation and pitch controls along with moved notes

-- entries: every note in the group in onset order, as
--   { onset = current onset, delta = blicks to move (0 = stays), managed = bool }
-- Returns non-overlapping regions { from, to, delta } in old coordinates. A
-- region runs from the first note of a run of equally-shifted notes up to the
-- next note that moves differently, so rests inside and after the run shift too.
function M.shiftRegions(entries)
  local regions = {}
  local current = nil
  for _, e in ipairs(entries) do
    if current and e.delta ~= current.delta then
      current.to = e.onset
      current = nil
    end
    if not current and e.delta ~= 0 then
      current = { from = e.onset, to = math.huge, delta = e.delta }
      regions[#regions + 1] = current
    end
  end
  return regions
end

local function regionFor(regions, pos)
  for _, r in ipairs(regions) do
    if pos >= r.from and pos < r.to then return r end
  end
  return nil
end

local function shiftAutomation(group, regions)
  for _, name in ipairs(M.PARAMS) do
    local ok, am = pcall(function() return group:getParameter(name) end)
    if ok and am then
      local moved = {}
      for _, p in ipairs(am:getAllPoints()) do
        local r = regionFor(regions, p[1])
        if r then moved[#moved + 1] = { p[1], p[2], r.delta } end
      end
      for _, p in ipairs(moved) do am:remove(p[1]) end
      for _, p in ipairs(moved) do am:add(p[1] + p[3], p[2]) end
    end
  end
end

local function shiftPitchControls(group, regions)
  local ok, count = pcall(function() return group:getNumPitchControls() end)
  if not ok then return end
  local moves = {}
  for i = 1, count do
    local pc = group:getPitchControl(i)
    local r = regionFor(regions, pc:getPosition())
    if r then moves[#moves + 1] = { pc, pc:getPosition() + r.delta } end
  end
  for _, m in ipairs(moves) do m[1]:setPosition(m[2]) end
end

---------------------------------------------------------------------------
-- notes

local function stamp(note, want)
  note:setScriptData("mssOnset", want.onset)
  note:setScriptData("mssDur", want.dur)
  note:setScriptData("mssPitch", want.pitch)
  note:setScriptData("mssLyric", want.lyric)
end

function M.applyTrack(project, t, division)
  local stats = { created = 0, updated = 0, removed = 0 }
  local group = ensureGroup(project, t)

  local target = {}
  for _, n in ipairs(t.notes or {}) do
    target[n.id] = {
      onset = toBlicks(n.tick, division),
      dur = toBlicks(n.dur, division),
      pitch = n.pitch,
      lyric = n.lyric
    }
  end

  -- Pass 1: look at what is there. Decide moves and removals, change nothing.
  local entries, existing, toRemove = {}, {}, {}
  for i = 1, group:getNumNotes() do
    local note = group:getNote(i)
    local id = note:getScriptData("mssId")
    local entry = { note = note, onset = note:getOnset(), delta = 0, managed = false }
    if id and not existing[id] then
      existing[id] = note
      entry.managed = true
      local want = target[id]
      if want then
        entry.delta = want.onset - (note:getScriptData("mssOnset") or note:getOnset())
      else
        entry.removing = true
        toRemove[#toRemove + 1] = note
      end
    end
    entries[#entries + 1] = entry
  end

  -- Notes added by hand in Synthesizer V ride along when the notes on both
  -- sides of them move by the same amount (e.g. a bar inserted earlier on).
  local kept = {}
  for _, e in ipairs(entries) do
    if not e.removing then kept[#kept + 1] = e end
  end
  for i, e in ipairs(kept) do
    if not e.managed then
      local before, after = nil, nil
      for j = i - 1, 1, -1 do
        if kept[j].managed then before = kept[j].delta; break end
      end
      for j = i + 1, #kept do
        if kept[j].managed then after = kept[j].delta; break end
      end
      if before and (after == nil or after == before) then e.delta = before end
    end
  end

  -- Pass 2: move automation and pitch controls, then the notes themselves.
  local regions = M.shiftRegions(kept)
  if #regions > 0 then
    shiftAutomation(group, regions)
    shiftPitchControls(group, regions)
    for _, e in ipairs(kept) do
      if e.delta ~= 0 then e.note:setOnset(e.onset + e.delta) end
    end
  end

  -- Pass 3: field updates. Only what changed in MuseScore since the last push.
  for id, want in pairs(target) do
    local note = existing[id]
    if note then
      local changed = (want.onset ~= note:getScriptData("mssOnset"))
      if want.dur ~= note:getScriptData("mssDur") then
        note:setDuration(want.dur)
        changed = true
      end
      if want.pitch ~= note:getScriptData("mssPitch") then
        note:setPitch(want.pitch)
        changed = true
      end
      if want.lyric ~= note:getScriptData("mssLyric") then
        note:setLyrics(want.lyric)
        changed = true
      end
      if changed then
        stamp(note, want)
        stats.updated = stats.updated + 1
      end
    else
      note = SV:create("Note")
      note:setOnset(want.onset)
      note:setDuration(want.dur)
      note:setPitch(want.pitch)
      note:setLyrics(want.lyric)
      note:setScriptData("mssId", id)
      stamp(note, want)
      group:addNote(note)
      stats.created = stats.created + 1
    end
  end

  for _, note in ipairs(toRemove) do
    group:removeNote(note:getIndexInParent())
    stats.removed = stats.removed + 1
  end

  if t.name and group:getScriptData("mssName") ~= t.name then
    group:setScriptData("mssName", t.name)
  end
  return stats
end

function M.apply(project, snap)
  local stats = { created = 0, updated = 0, removed = 0, timeAxis = false }
  project:newUndoRecord()
  stats.timeAxis = M.applyTimeAxis(project, snap)
  for _, t in ipairs(snap.tracks or {}) do
    local s = M.applyTrack(project, t, snap.division)
    stats.created = stats.created + s.created
    stats.updated = stats.updated + s.updated
    stats.removed = stats.removed + s.removed
  end
  return stats
end

---------------------------------------------------------------------------
-- polling loop

local function writeStatus(syncId, fields)
  local parts = {}
  for k, v in pairs(fields) do
    local value
    if type(v) == "number" then value = tostring(v)
    elseif type(v) == "boolean" then value = v and "true" or "false"
    else value = jsonString(v) end
    parts[#parts + 1] = jsonString(k) .. ":" .. value
  end
  table.sort(parts)
  local body = "{" .. table.concat(parts, ",") .. "}"
  if body == session.lastStatus then return end
  local f = io.open(M.ROOT .. syncId .. ".status.json", "w")
  if f then
    f:write(body)
    f:close()
    session.lastStatus = body
  end
end

-- A project with no link yet: offer to link it to the score MuseScore is
-- currently syncing.
local function tryLink(project)
  local active = loadTable(M.ROOT .. "active.lua")
  if not active or not active.syncId or session.declined[active.syncId] then return nil end
  local ok = SV:showOkCancelBox("MuseScore Sync",
    "Link this Synthesizer V project to the MuseScore score \"" .. tostring(active.title or "untitled")
    .. "\"?\n\nThe score's vocal staves will be added as new tracks and kept up to date.")
  if not ok then
    session.declined[active.syncId] = true
    return nil
  end
  project:setScriptData("mssSyncId", active.syncId)
  return active.syncId
end

function M.tick()
  local project = SV:getProject()
  local syncId = project:getScriptData("mssSyncId") or tryLink(project)
  if not syncId then return end

  local path = M.ROOT .. syncId .. ".snapshot.lua"
  local token = readFirstLine(path)
  if not token or token == session.appliedToken[syncId] then return end

  local snap = loadTable(path)
  if not snap or not snap.complete then return end -- half-written: retry next tick

  local started = os.clock()
  local ok, result = pcall(M.apply, project, snap)
  session.appliedToken[syncId] = token
  if ok then
    writeStatus(syncId, {
      rev = snap.rev or 0, ok = true, at = os.date("%H:%M:%S"),
      created = result.created, updated = result.updated, removed = result.removed,
      timeAxis = result.timeAxis, ms = round((os.clock() - started) * 1000)
    })
  else
    writeStatus(syncId, { rev = snap.rev or 0, ok = false, at = os.date("%H:%M:%S"), error = tostring(result) })
  end
end

local function loop()
  local ok, err = pcall(M.tick)
  if not ok then
    -- keep running; surface the problem once in the status file if we can
    pcall(function()
      local syncId = SV:getProject():getScriptData("mssSyncId")
      if syncId then writeStatus(syncId, { ok = false, at = os.date("%H:%M:%S"), error = tostring(err) }) end
    end)
  end
  SV:setTimeout(M.POLL_MS, loop)
end

function main()
  os.execute('mkdir -p "' .. M.ROOT .. '"')
  loop()
end

MuseScoreSync = M -- exposed for tests
