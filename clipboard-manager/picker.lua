-- The picker (glue): Hammerspoon's built-in chooser, right-click delete, and picking a clip (copy, then maybe paste).
--
-- What hs.chooser gives natively (HSChooser.m): the search field with its editing keys, arrows and Enter, ⌘1-⌘9
-- (labelled on rows 1-9), Escape and click-outside (completion with nil), and a non-activating panel, so the app in
-- front stays in front. With a queryChangedCallback the filtering is ours: an empty query lists the last
-- maxMenuClipsCount clips, any other searches every clip's whole text (case-insensitive, history.lua).
--
-- The paste shortcut's picker posts ⌘V only to the app that was in front, and only after a guarded readback shows the
-- clipboard still holds our copy, unmarked. Every pick, settings change and stop invalidates a pending paste.
local Picker = {}

Picker.ROW_HEIGHT = 45
Picker.SCREEN_FRACTION = 0.7
Picker.PASTE_FIRST_DELAY = 0.1
Picker.PASTE_POLL = 0.05
Picker.PASTE_TIMEOUT = 1.0
Picker.KEY_DELAY_MICROSECONDS = 20000

-- The search field's hint: what Enter does in this mode, and the other shortcut (display forms).
function Picker.hint(mode, displays)
  local copy, paste = displays.copy or "the menu", displays.paste or "the menu"
  if mode == "paste" then
    return "Search · Enter pastes (to copy only, use " .. copy .. ")"
  end
  return "Search · Enter copies (to also paste, use " .. paste .. ")"
end

-- The prefix of every row's sub-text in paste mode.
function Picker.pasteLabel(appName)
  return "⏎ pastes into " .. appName .. " · "
end

-- deps: {hs, platform, policy, rows, isBlank, log, alert = fn(text), now = fn() -> epoch,
--        history = fn() -> h, saver = fn() -> saver, capture = fn() -> capture, settings = fn() -> values,
--        isStarted = fn() -> bool, onChanged = fn(), deleteClip = fn(id) -> flush result,
--        displays = fn() -> {copy = display | nil, paste = display | nil}}
function Picker.new(deps)
  local hs, platform, log = deps.hs, deps.platform, deps.log
  local pb = platform.pasteboard
  local pk = {chooser = nil, target = nil, shown = {}, pasteGen = 0, pasteTimer = nil, lastPaste = nil}

  local function guard(label, fn)
    return function(...)
      local ok, err = xpcall(fn, debug.traceback, ...)
      if not ok then log.e("%s failed: %s", label, tostring(err)) end
    end
  end

  local function setChoices(query)
    local h = deps.history()
    if not (h and pk.chooser) then return end
    local limit = deps.settings().maxMenuClipsCount
    local clips = (query == nil or query == "") and h:list(limit) or h:search(query)
    pk.shown = deps.rows.choices(clips, deps.now(), deps.isBlank)
    for _, choice in ipairs(pk.shown) do choice.baseSubText = choice.subText end
    pk:label()
  end

  -- In paste mode every row says so (the placeholder hint is hidden as soon as there is a query). Relabels the rows
  -- shown, in their order, without searching again.
  function pk:label()
    local label = self.mode == "paste" and Picker.pasteLabel(self:targetName()) or ""
    for _, choice in ipairs(self.shown) do choice.subText = label .. choice.baseSubText end
    self.chooser:choices(self.shown)
  end

  function pk:targetName()
    return platform.appInfo(self.target).name or "the app in front"
  end

  function pk:ensure()
    if self.chooser then return self.chooser end
    local c = hs.chooser.new(guard("picker choice", function(choice) pk:onChoice(choice) end))
    if not c then error("hs.chooser.new returned nothing") end
    self.chooser = c
    c:queryChangedCallback(guard("picker query", function(q) pk:onQuery(q) end))
    c:rightClickCallback(guard("picker right-click", function(row) pk:onRightClick(row) end))
    c:searchSubText(false)
    return c
  end

  function pk:isVisible()
    if not self.chooser then return false end
    local ok, visible = pcall(function() return self.chooser:isVisible() end)
    return ok and visible == true
  end

  -- Opens the picker; a second press while it is open closes it. --> "shown" | "hidden"
  -- Opens the picker in a mode: "copy" (Enter puts the clip on the clipboard) or "paste" (and pastes it into the
  -- app that was in front). A second press in the same mode closes it; the other mode switches it.
  -- --> "shown" | "hidden" | "switched"
  function pk:show(mode)
    mode = mode or "copy"
    self:invalidatePaste()
    if self:isVisible() then
      if self.mode == mode then
        self.chooser:hide()
        return "hidden"
      end
      self.mode = mode
      local c = self.chooser
      c:placeholderText(Picker.hint(mode, deps.displays()))
      -- The same rows, the same clips, relabelled: a switch never searches again, so the selected row is the same clip.
      local okRow, row = pcall(function() return c:selectedRow() end)
      self:label()
      if okRow and type(row) == "number" and row > 0 then pcall(function() c:selectedRow(row) end) end
      deps.alert(mode == "paste" and ("Enter now pastes into " .. self:targetName()) or "Enter now copies only")
      return "switched"
    end
    self.mode = mode
    self.target = platform.frontmostApp()
    local c = self:ensure()
    c:placeholderText(Picker.hint(mode, deps.displays()))
    c:query(nil)
    local fit = math.max(1, math.floor(platform.screenHeight() * Picker.SCREEN_FRACTION / Picker.ROW_HEIGHT))
    c:rows(math.min(deps.settings().maxMenuClipsCount, fit))
    setChoices("")
    c:show()
    return "shown"
  end

  function pk:onQuery(q)
    setChoices(q)
  end

  -- After clips were removed (a delete, Clear, a lowered maximum): pending pick work is dropped (no chooser call), an
  -- open picker shows its query again, and a closed one keeps no old rows. Never raises: if the chooser fails, its
  -- rows are dropped and it is closed and deleted, so the caller's own work (saving, Clear's cleanup) goes on.
  function pk:historyChanged()
    self:invalidatePaste()
    local c = self.chooser
    if not c then return end
    local ok, err = pcall(function()
      if self:isVisible() then
        setChoices(c:query() or "")
      else
        self.shown = {}
        c:choices({})
      end
    end)
    if not ok then
      log.e("picker refresh failed, closing it: %s", tostring(err))
      self:destroy()
    end
  end

  function pk:onChoice(choice)
    if choice == nil or choice.id == nil then return end
    self:pick(choice.id, {paste = self.mode == "paste", target = self.target})
  end

  -- Deletes the clip at once; the picker stays open on the same query.
  function pk:onRightClick(row)
    local choice = row and row > 0 and self.shown[row]
    if not choice then return end
    local result = deps.deleteClip(choice.id)
    if result == "saved" then
      deps.alert("Clip deleted")
    elseif result ~= "missing" then
      deps.alert("Deleted from the list, but the history file could not be updated (" .. tostring(result)
        .. "): it may come back after a restart")
    end
  end

  function pk:invalidatePaste()
    self.pasteGen = self.pasteGen + 1
    if self.pasteTimer then
      pcall(function() self.pasteTimer:stop() end)
      self.pasteTimer = nil
    end
  end

  local function record(gen, result, reason)
    pk.lastPaste = {result = result, reason = reason, at = deps.now(), gen = gen}
  end

  local function decline(gen, reason)
    if gen ~= pk.pasteGen then
      record(gen, "superseded", reason)
      return "superseded"
    end
    record(gen, "copied", reason)
    log.d("paste skipped: %s", reason)
    deps.alert("Copied — paste with ⌘V")
    return "copied"
  end

  -- Right before posting ⌘V: every check, the clipboard readback under capture's own guard (count, types, count,
  -- read, count).
  function pk:attemptPaste(gen, text, own, target)
    if gen ~= self.pasteGen then return decline(gen, "superseded") end
    if not deps.isStarted() then return decline(gen, "stopped") end
    if not platform.appIsRunning(target) then return decline(gen, "target-gone") end
    if platform.appInfo(platform.frontmostApp()).pid ~= platform.appInfo(target).pid then
      return decline(gen, "focus")
    end
    if pb.changeCount() ~= own then return decline(gen, "clipboard-changed") end
    if not deps.policy.beforeRead({own = false, types = pb.types()}) then return decline(gen, "clipboard-marked") end
    if pb.changeCount() ~= own then return decline(gen, "clipboard-changed") end
    local current = pb.readString()
    if pb.changeCount() ~= own then return decline(gen, "clipboard-changed") end
    if current ~= text then return decline(gen, "clipboard-different") end
    if not platform.accessibility() then return decline(gen, "accessibility") end
    platform.keyStroke({"cmd"}, "v", Picker.KEY_DELAY_MICROSECONDS, target)
    record(gen, "pasted")
    log.d("pasted into %s", tostring(platform.appInfo(target).name or "the app in front"))
    return "pasted"
  end

  -- Waits (0.1 s, then every 50 ms, up to 1 s) for the remembered app to be in front again, then attempts.
  function pk:schedulePaste(gen, text, own, target)
    if not target then return decline(gen, "no-target") end
    local tries = 0
    local maxTries = math.floor((Picker.PASTE_TIMEOUT - Picker.PASTE_FIRST_DELAY) / Picker.PASTE_POLL + 0.5)
    local wantPid = platform.appInfo(target).pid
    local function step()
      self.pasteTimer = nil
      if gen ~= self.pasteGen then return end
      local ok, err = xpcall(function()
        local pid = platform.appInfo(platform.frontmostApp()).pid
        if pid == wantPid then
          return self:attemptPaste(gen, text, own, target)
        end
        -- Another app in front: the user has moved on (Hammerspoon itself may be there for a moment).
        if pid and pid ~= platform.ownPid() then return decline(gen, "focus-elsewhere") end
        tries = tries + 1
        if tries > maxTries then return decline(gen, "focus-timeout") end
        self.pasteTimer = platform.timer.after(Picker.PASTE_POLL, step)
      end, debug.traceback)
      if not ok then
        log.e("paste failed: %s", tostring(err))
        decline(gen, "error")
      end
    end
    self.pasteTimer = platform.timer.after(Picker.PASTE_FIRST_DELAY, step)
  end

  -- Puts the clip on the clipboard and moves it to the top; with opts.paste, also pastes it into
  -- opts.target. --> ok, "copied" | "pasting" | "missing" | "set-failed"
  function pk:pick(id, opts)
    opts = opts or {}
    self:invalidatePaste()
    local gen = self.pasteGen
    local h = deps.history()
    local clip = h and h:get(id)
    if not clip then
      deps.alert("That clip is no longer in the clipboard history")
      return false, "missing"
    end
    local text = clip.text
    local okSet, set = pcall(pb.setContents, text)
    if not okSet or set ~= true then
      log.w("could not put clip %s on the clipboard", tostring(id))
      deps.alert("Could not put the clip on the clipboard")
      return false, "set-failed"
    end
    local own = pb.changeCount()
    deps.capture():setOwnCount(own)
    h:touch(id)
    deps.saver():touch()
    deps.onChanged()
    log.d("picked clip %s: %d bytes", tostring(id), #text)
    if opts.paste then
      self:schedulePaste(gen, text, own, opts.target)
      return true, "pasting"
    end
    return true, "copied"
  end

  function pk:destroy()
    self:invalidatePaste()
    local c = self.chooser
    self.chooser, self.shown, self.target = nil, {}, nil
    if c then
      pcall(function() c:hide() end)
      pcall(function() c:delete() end)
    end
  end

  function pk:state()
    return {visible = self:isVisible(), mode = self.mode, lastPaste = self.lastPaste}
  end

  return pk
end

return Picker
