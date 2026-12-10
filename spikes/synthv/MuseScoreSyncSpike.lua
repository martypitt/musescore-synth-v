-- Spike: what can a Synthesizer V Studio 2 Lua script do that the live sync needs?
--   1. read/write files, and how fast can it poll on SV:setTimeout
--   2. per-note identity (getUUID / script data)
--   3. whether phonemes, attributes, automation and pitch controls follow a
--      note when it is moved with setOnset
--
-- It adds ONE new track called "mss-spike" to the open project (run it in a
-- scratch project) and writes its findings to
--   ~/Documents/MuseScore4/SynthVSync/spike/sv-spike.txt

function getClientInfo()
  return {
    name = "MuseScore Sync Spike",
    category = "MuseScore Sync",
    author = "musescore-synth-v",
    versionNumber = 1,
    minEditorVersion = 65540
  }
end

local DIR = (os.getenv("HOME") or "") .. "/Documents/MuseScore4/SynthVSync/spike/"
local OUT = DIR .. "sv-spike.txt"
local MS_FILE = DIR .. "ms-spike.json"
local lines = {}

local function log(s)
  lines[#lines + 1] = tostring(s)
end

local function flush()
  local f, err = io.open(OUT, "w")
  if not f then return false, err end
  f:write(table.concat(lines, "\n"), "\n")
  f:close()
  return true
end

local function dump(v, depth)
  depth = depth or 0
  if type(v) ~= "table" then return tostring(v) end
  if depth > 4 then return "{...}" end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = tostring(k) .. "=" .. dump(v[k], depth + 1)
  end
  return "{" .. table.concat(parts, ", ") .. "}"
end

-- Run fn, log "label: result" or "label: ERROR ...". Returns the first result.
local function try(label, fn)
  local ok, a, b = pcall(fn)
  if ok then
    log(label .. ": " .. dump(a) .. (b ~= nil and (" | " .. dump(b)) or ""))
    return a
  end
  log(label .. ": ERROR " .. tostring(a))
  return nil
end

-- Wall clock in seconds with sub-second precision (os.clock is CPU time).
local function now()
  local ok, p = pcall(io.popen, "perl -MTime::HiRes=time -e 'printf \"%.4f\", time'")
  if ok and p then
    local s = p:read("*a")
    p:close()
    local n = tonumber(s)
    if n then return n end
  end
  return os.time()
end

local function points(am, from, to)
  local out = {}
  local ok, pts = pcall(function() return am:getPoints(from, to) end)
  if not ok then return "ERROR " .. tostring(pts) end
  for i, p in ipairs(pts) do
    out[i] = string.format("(%.3fq, %.1f)", p[1] / SV.QUARTER, p[2])
  end
  return table.concat(out, " ")
end

local function describeNote(label, n)
  log(label .. ": onset=" .. n:getOnset() / SV.QUARTER .. "q dur=" .. n:getDuration() / SV.QUARTER
    .. "q pitch=" .. n:getPitch() .. " lyrics=" .. tostring(n:getLyrics()))
  try(label .. " phonemes", function() return n:getPhonemes() end)
  try(label .. " attributes", function() return n:getAttributes() end)
  try(label .. " detune", function() return n:getDetune() end)
  try(label .. " scriptData mssId", function() return n:getScriptData("mssId") end)
  try(label .. " uuid", function() return n:getUUID() end)
end

local function describePitchControls(label, group)
  try(label .. " numPitchControls", function() return group:getNumPitchControls() end)
  pcall(function()
    for i = 1, group:getNumPitchControls() do
      local pc = group:getPitchControl(i)
      try(label .. " pitchControl " .. i, function()
        return { type = pc.type, pos = pc:getPosition() / SV.QUARTER, pitch = pc:getPitch() }
      end)
    end
  end)
end

local function objectModelTests()
  local Q = SV.QUARTER
  log("")
  log("== host ==")
  try("hostInfo", function() return SV:getHostInfo() end)
  try("SV.QUARTER", function() return SV.QUARTER end)
  local project = SV:getProject()
  try("project fileName", function() return project:getFileName() end)
  try("project numTracks", function() return project:getNumTracks() end)

  log("")
  log("== project script data ==")
  try("project setScriptData", function() project:setScriptData("mssSyncId", "spike-123"); return "ok" end)
  try("project getScriptData", function() return project:getScriptData("mssSyncId") end)
  try("project getScriptDataKeys", function() return project:getScriptDataKeys() end)

  log("")
  log("== build test track ==")
  local group = SV:create("NoteGroup")
  group:setName("mss-spike")
  local notes = {}
  local lyrics = { "hello", "+", "world" }
  for i = 1, 3 do
    local n = SV:create("Note")
    n:setOnset((i - 1) * Q)
    n:setDuration(Q)
    n:setPitch(60 + i)
    n:setLyrics(lyrics[i])
    group:addNote(n)
    notes[i] = n
  end
  project:addNoteGroup(group)
  local ref = SV:create("NoteGroupReference")
  ref:setTarget(group)
  ref:setTimeOffset(0)
  ref:setPitchOffset(0)
  local track = SV:create("Track")
  track:setName("mss-spike")
  track:addGroupReference(ref)
  project:addTrack(track)
  try("group uuid", function() return group:getUUID() end)
  try("group setScriptData", function() group:setScriptData("mssStaff", "0"); return group:getScriptData("mssStaff") end)

  log("")
  log("== tweak note 3 (the one we will move) ==")
  local n = notes[3]
  try("note setScriptData", function() n:setScriptData("mssId", "ms-note-3"); return "ok" end)
  try("note setPhonemes", function() n:setPhonemes("w er l d"); return "ok" end)
  try("note setDetune", function() n:setDetune(30); return "ok" end)
  try("note setAttributes", function() n:setAttributes({ tF0Left = 0.12, dF0Vbr = 0.5 }); return "ok" end)
  local pitchDelta = try("pitchDelta automation", function() return group:getParameter("pitchDelta") end)
  if pitchDelta then
    try("add automation points inside note 3", function()
      pitchDelta:add(2.25 * Q, 100)
      pitchDelta:add(2.5 * Q, -100)
      pitchDelta:add(2.75 * Q, 50)
      return "ok"
    end)
  end
  try("add PitchControlPoint inside note 3", function()
    local pc = SV:create("PitchControlPoint")
    pc:setPosition(2.5 * Q)
    pc:setPitch(63.5)
    group:addPitchControl(pc)
    return "ok"
  end)
  try("add PitchControlCurve inside note 3", function()
    local pc = SV:create("PitchControlCurve")
    pc:setPosition(2.2 * Q)
    pc:setPitch(63)
    pc:setPoints({ { 0, 0 }, { 0.2 * Q, 0.5 }, { 0.4 * Q, 0 } })
    group:addPitchControl(pc)
    return "ok"
  end)

  log("")
  log("== before move ==")
  describeNote("note3", n)
  if pitchDelta then log("pitchDelta points 0q..8q: " .. points(pitchDelta, 0, 8 * Q)) end
  describePitchControls("group", group)

  log("")
  log("== move note 3 by +4 quarters (setOnset), change its lyric and pitch ==")
  try("setOnset", function() n:setOnset(6 * Q); return "ok" end)
  try("setLyrics", function() n:setLyrics("word"); return "ok" end)
  try("setPitch", function() n:setPitch(65); return "ok" end)

  log("")
  log("== after move ==")
  describeNote("note3", n)
  if pitchDelta then log("pitchDelta points 0q..12q: " .. points(pitchDelta, 0, 12 * Q)) end
  describePitchControls("group", group)

  log("")
  log("== identity after re-fetching notes from the group ==")
  for i = 1, group:getNumNotes() do
    local m = group:getNote(i)
    try("note " .. i, function()
      return { onset = m:getOnset() / Q, lyrics = m:getLyrics(), mssId = m:getScriptData("mssId") }
    end)
  end

  log("")
  log("== time axis ==")
  local axis = project:getTimeAxis()
  try("tempo marks", function() return axis:getAllTempoMarks() end)
  try("measure marks", function() return axis:getAllMeasureMarks() end)
  try("undo record", function() project:newUndoRecord(); return "ok" end)
end

-- Timer test: for each interval run N ticks, each tick reading the file the
-- MuseScore plugin writes, and measure the real time per tick.
local INTERVALS = { 100 }
local TICKS = 20

local function timerTest(index)
  if index > #INTERVALS then
    log("")
    log("done")
    flush()
    SV:showMessageBox("MuseScore Sync Spike", "Finished. Results written to:\n" .. OUT)
    SV:finish()
    return
  end
  local interval = INTERVALS[index]
  local count, bytes = 0, 0
  local started = now()
  local function tick()
    count = count + 1
    local f = io.open(MS_FILE, "r")
    if f then
      local s = f:read("*a")
      f:close()
      bytes = #s
    end
    if count >= TICKS then
      local elapsed = now() - started
      log(string.format("setTimeout %d ms: %d ticks in %.3f s = %.1f ms per tick (file read %d bytes per tick)",
        interval, TICKS, elapsed, elapsed * 1000 / TICKS, bytes))
      flush()
      timerTest(index + 1)
    else
      SV:setTimeout(interval, tick)
    end
  end
  SV:setTimeout(interval, tick)
end

function main()
  log("MuseScore Sync Spike")
  log("== file access ==")
  local ok, err = flush()
  if not ok then
    SV:showMessageBox("MuseScore Sync Spike", "Cannot write to " .. OUT .. "\n" .. tostring(err))
    SV:finish()
    return
  end
  log("io.open write: ok (" .. OUT .. ")")
  log("wall clock via popen: " .. tostring(now()))
  try("os.time", function() return os.time() end)
  try("require available", function() return type(require) end)
  try("package.cpath", function() return package.cpath end)

  local okModel, modelErr = pcall(objectModelTests)
  if not okModel then log("objectModelTests ABORTED: " .. tostring(modelErr)) end
  flush()

  log("")
  log("== timer / polling ==")
  timerTest(1)
end
