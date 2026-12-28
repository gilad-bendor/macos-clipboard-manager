-- The menu-bar item (glue): recent clips, Pause/Resume, Clear history, Edit settings, Debug.
--
-- Titles: 📋 running, 📋⏸ paused, an added ⚠ for any problem (hotkey unbound, saving blocked, a settings problem,
-- an error); 📋⚠ alone, with a minimal menu, while stopped (a failed start, or a stop by hand). The menu is built on
-- each click, from a snapshot init.lua provides.
local Menu = {}

Menu.AUTOSAVE_NAME = "clipboard-manager"

function Menu.title(s, mode)
  if mode == "stopped" then return "📋⚠" end
  return "📋" .. (s.paused and "⏸" or "") .. (#s.problems > 0 and "⚠" or "")
end

function Menu.tooltip(s, mode)
  if mode == "stopped" then return "clipboard manager: stopped: " .. tostring(s.stoppedBecause) end
  local t = "clipboard manager: " .. s.count .. (s.count == 1 and " clip" or " clips")
  if s.paused then t = t .. ", paused" end
  if #s.problems > 0 then t = t .. ": " .. table.concat(s.problems, "; ") end
  return t
end

-- An "open" item's title with its shortcut's display form (and ⚠ when it is not working).
function Menu.openTitle(title, shortcut)
  if not (shortcut and shortcut.display) then return title end
  return title .. "   " .. shortcut.display .. ((shortcut.bound and shortcut.active ~= false) and "" or " ⚠")
end

-- A title of exactly "-" is a separator to hs.menubar: a clip "-" gets an invisible prefix (display only).
function Menu.itemTitle(title)
  if title == "-" then return "\226\128\139-" end
  return title
end

function Menu.statusLine(s)
  local parts = {s.count .. (s.count == 1 and " clip" or " clips"), s.paused and "capture paused" or "capture on"}
  if (s.evictedByBudget or 0) > 0 then parts[#parts + 1] = "oldest dropped: size limit" end
  return "Status: " .. table.concat(parts, " · ")
end

-- deps: {hs, rows, isBlank, log, snapshot = fn() -> {...}, actions = {open, openPaste, pick(id), pause, resume,
--        clear, start, showStatus, reveal, openLog, editSettings}}
-- snapshot: {count, paused, stoppedBecause, canStart, problems = {text...}, shortcuts = {copy, paste}, version,
--            recent = {clips}, now, evictedByBudget}
function Menu.new(deps)
  local hs, rows, log, actions = deps.hs, deps.rows, deps.log, deps.actions
  local m = {item = nil, mode = nil}

  local function call(label, fn)
    return function(...)
      local ok, err = xpcall(fn, debug.traceback, ...)
      if not ok then log.e("menu %s failed: %s", label, tostring(err)) end
    end
  end

  local function debugItems(s)
    return {
      {title = "Version " .. s.version, disabled = true},
      {title = "-"},
      {title = "Show status in the Hammerspoon console", fn = call("status", actions.showStatus)},
      {title = "Reveal history file in Finder", fn = call("reveal", actions.reveal)},
      {title = "Open log file", fn = call("log", actions.openLog)},
    }
  end

  local function settingsItem()
    return {title = "Edit settings (config.json)", fn = call("settings", actions.editSettings)}
  end

  function m:build()
    local s = deps.snapshot()
    if self.mode == "stopped" then
      local items = {{title = "Clipboard manager stopped: " .. tostring(s.stoppedBecause), disabled = true}}
      if s.canStart then items[#items + 1] = {title = "Try to start again", fn = call("start", actions.start)} end
      items[#items + 1] = {title = "-"}
      items[#items + 1] = settingsItem()
      items[#items + 1] = {title = "Debug", menu = debugItems(s)}
      return items
    end
    -- Everything but the clips first; the clips last (a click copies, never pastes).
    local items = {{title = Menu.statusLine(s), disabled = true}}
    for _, problem in ipairs(s.problems) do items[#items + 1] = {title = "⚠ " .. problem, disabled = true} end
    items[#items + 1] = {title = "-"}
    items[#items + 1] = {title = Menu.openTitle("Open clipboard history (copy)", s.shortcuts.copy),
                         fn = call("open", actions.open)}
    items[#items + 1] = {title = Menu.openTitle("Open clipboard history (copy and paste)", s.shortcuts.paste),
                         fn = call("open paste", actions.openPaste)}
    items[#items + 1] = {title = "-"}
    if s.paused then
      items[#items + 1] = {title = "Resume capture", fn = call("resume", actions.resume)}
    else
      items[#items + 1] = {title = "Pause capture", fn = call("pause", actions.pause)}
    end
    items[#items + 1] = {title = "Clear history…", fn = call("clear", actions.clear)}
    items[#items + 1] = settingsItem()
    items[#items + 1] = {title = "Debug", menu = debugItems(s)}
    items[#items + 1] = {title = "-"}
    if #s.recent == 0 then items[#items + 1] = {title = "(no clips yet)", disabled = true} end
    for _, clip in ipairs(s.recent) do
      local id = clip.id
      items[#items + 1] = {
        title = Menu.itemTitle(rows.title(clip.text, rows.MENU_TITLE_MAX_CHARS, deps.isBlank)),
        tooltip = rows.subText(clip, s.now),
        fn = call("pick", function() actions.pick(id) end),
      }
    end
    return items
  end

  -- mode: "running" | "stopped"
  -- Transactional: an item that fails to be configured is deleted before the error leaves.
  function m:create(mode)
    self:delete()
    local item = hs.menubar.new(true, Menu.AUTOSAVE_NAME)
    if not item then error("hs.menubar.new returned nothing") end
    self.item, self.mode, self.title, self.tooltip = item, mode, nil, nil
    local ok, err = pcall(function()
      item:setMenu(function()
        local built, result = xpcall(function() return m:build() end, debug.traceback)
        if built then return result end
        log.e("menu build failed: %s", tostring(result))
        return {{title = "Clipboard manager: the menu failed (see its log)", disabled = true}}
      end)
      self:refresh()
    end)
    if not ok then
      self:delete()
      error(err, 0)
    end
  end

  function m:refresh()
    if not self.item then return end
    local s = deps.snapshot()
    local title, tooltip = Menu.title(s, self.mode), Menu.tooltip(s, self.mode)
    if title ~= self.title then self.item:setTitle(title) end
    if tooltip ~= self.tooltip then self.item:setTooltip(tooltip) end
    self.title, self.tooltip = title, tooltip
  end

  function m:delete()
    local item = self.item
    self.item, self.mode = nil, nil
    if item then pcall(function() item:delete() end) end
  end

  return m
end

return Menu
