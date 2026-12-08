-- CraftProfit :: Legacy
-- Master Chef points read from the Professions Legacy Tree, for the cooking extra-result chance (Calculator).
-- Confirmed in game 2026-12-04: a character with 2 points read as 2 at login, without opening the tree.
--
-- The tree is a trait tree like the class talents (C_Traits). The probe of 2026-12-04 (build 0.5.20, Forever live)
-- showed the Master Chef button as node 110289, entry 136850, definition 141613, spell 1225457, with its rank in
-- the node info (activeRank / currentRank / ranksPurchased). What the probe did not show is the tree's config ID,
-- so it is taken from the tree panel when the window has been opened (its GetConfigID), else from every config
-- the client lists by type (C_Traits.GetConfigsByType). A config only counts when that node's entry carries
-- Master Chef's spell; nothing found means no points are counted (nil, never a guess).
--
-- /cf legacy: what the client tells about the tree, kept for the author. It prints a summary and keeps the
-- full record in CraftProfitDB.legacyProbe:
--   * the frame under the mouse (hover the Master Chef button in the open tree, then type the command): its
--     name, parents, plain fields and what its own Get* methods for nodes, entries and spells return
--   * client API tables named like legacy / trait / talent, with their functions, and global frames and
--     functions named like legacy
--   * every spell named Master Chef or Bartering (a time-sliced walk over spell IDs) and whether the player has
--     it: IsPlayerSpell, IsSpellKnown, C_SpellBook.IsSpellKnown, an aura with that ID, its description
-- /cf legacy clear forgets the record.

local _, CP = ...
local Legacy = { SCAN_MAX = 1500000, BUDGET_MS = 8, NAMES = { "Master Chef", "Bartering" }, MAX_FIELDS = 60 }
CP.Legacy = Legacy

Legacy.MASTER_CHEF_NODE, Legacy.MASTER_CHEF_SPELL = 110289, 1225457

local function Now()
	if debugprofilestop then return debugprofilestop() end
	return (GetTime and GetTime() or 0) * 1000
end

local function After(seconds, fn)
	if C_Timer and C_Timer.After then C_Timer.After(seconds, fn) else fn() end
end

local function Results(ok, ...)
	if not ok then return nil end
	return ...
end

local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	return Results(pcall(fn, ...))
end

local function Plain(v)
	local t = type(v)
	return t == "number" or t == "string" or t == "boolean"
end

-- key = value for the plain fields of a table, one level of sub-tables deep (frames: their Lua fields only)
local function Fields(t, out, prefix, depth)
	if type(t) ~= "table" then return out end
	for k, v in pairs(t) do
		if #out >= Legacy.MAX_FIELDS then return out end
		if type(k) == "string" or type(k) == "number" then
			local key = prefix .. tostring(k)
			if Plain(v) then
				out[#out + 1] = key .. "=" .. tostring(v)
			elseif type(v) == "table" and depth > 0 and type(v.GetObjectType) ~= "function" then
				Fields(v, out, key .. ".", depth - 1)
			end
		end
	end
	return out
end

local function FrameName(f)
	if type(f) ~= "table" then return tostring(f) end
	local name = Call(f.GetName, f)
	if not name and type(f.GetDebugName) == "function" then name = Call(f.GetDebugName, f) end
	return name or ("<" .. tostring(Call(f.GetObjectType, f) or "table") .. ">")
end

-- methods that only read: whatever they return is recorded
local GETTERS = { "GetNodeID", "GetNodeInfo", "GetEntryID", "GetEntryInfo", "GetDefinitionID", "GetDefinitionInfo",
	"GetSpellID", "GetTalentID", "GetTalentInfo", "GetRank", "GetMaxRank", "GetElementData", "GetID" }

function Legacy:MouseFrame()
	local f
	if type(GetMouseFoci) == "function" then
		local foci = Call(GetMouseFoci)
		f = type(foci) == "table" and foci[1] or nil
	elseif type(GetMouseFocus) == "function" then
		f = Call(GetMouseFocus)
	end
	if type(f) ~= "table" then return nil end
	local rec = { name = FrameName(f), parents = {}, fields = Fields(f, {}, "", 1), getters = {} }
	local p, n = Call(f.GetParent, f), 0
	while type(p) == "table" and n < 8 do
		rec.parents[#rec.parents + 1] = FrameName(p)
		p, n = Call(p.GetParent, p), n + 1
	end
	for _, m in ipairs(GETTERS) do
		if type(f[m]) == "function" then
			local ok, v = pcall(f[m], f)
			if ok and v ~= nil then
				if Plain(v) then
					rec.getters[#rec.getters + 1] = m .. "=" .. tostring(v)
				elseif type(v) == "table" then
					for _, line in ipairs(Fields(v, {}, m .. ".", 1)) do rec.getters[#rec.getters + 1] = line end
				end
			end
		end
	end
	return rec
end

local function Interesting(name)
	local l = name:lower()
	return l:find("legacy", 1, true) or l:find("trait", 1, true) or l:find("talent", 1, true)
end

function Legacy:APIs()
	local apis, frames, funcs = {}, {}, {}
	for k, v in pairs(_G) do
		if type(k) == "string" then
			if type(v) == "table" and k:match("^C_") and Interesting(k) then
				local names = {}
				for fk, fv in pairs(v) do if type(fv) == "function" then names[#names + 1] = tostring(fk) end end
				table.sort(names)
				apis[#apis + 1] = k .. ": " .. table.concat(names, ", ")
			elseif k:lower():find("legacy", 1, true) then
				if type(v) == "table" and type(v.GetObjectType) == "function" then
					frames[#frames + 1] = k .. (Call(v.IsShown, v) and " (shown)" or "")
				elseif type(v) == "function" then
					funcs[#funcs + 1] = k
				elseif Plain(v) then
					funcs[#funcs + 1] = k .. "=" .. tostring(v)
				end
			end
		end
	end
	table.sort(apis); table.sort(frames); table.sort(funcs)
	return apis, frames, funcs
end

local function SpellName(id)
	if C_Spell and type(C_Spell.GetSpellName) == "function" then return Call(C_Spell.GetSpellName, id) end
	if C_Spell and type(C_Spell.GetSpellInfo) == "function" then
		local info = Call(C_Spell.GetSpellInfo, id)
		return type(info) == "table" and info.name or nil
	end
	if type(GetSpellInfo) == "function" then return Call(GetSpellInfo, id) end
	return nil
end

-- what the client says about one spell and the player
function Legacy:SpellRecord(id, name)
	local r = { id = id, name = name }
	r.subtext = C_Spell and Call(C_Spell.GetSpellSubtext, id) or nil
	r.desc = C_Spell and Call(C_Spell.GetSpellDescription, id) or nil
	r.isPlayerSpell = Call(IsPlayerSpell, id)
	r.isSpellKnown = Call(IsSpellKnown, id)
	r.bookKnown = C_SpellBook and Call(C_SpellBook.IsSpellKnown, id) or nil
	r.aura = (C_UnitAuras and type(C_UnitAuras.GetPlayerAuraBySpellID) == "function")
		and (Call(C_UnitAuras.GetPlayerAuraBySpellID, id) ~= nil) or nil
	return r
end

function Legacy:Run()
	if self.scanning then
		CP:Print("legacy probe: still walking spell IDs (%d of %d)", self.scanning.next, self.SCAN_MAX)
		return
	end
	local probe = { at = time(), version = CP.version, mouse = self:MouseFrame(), spells = {} }
	probe.apis, probe.frames, probe.funcs = self:APIs()
	-- what the Master Chef detection sees
	local panel = Legacy.TreePanel()
	probe.panelConfigID = panel and Call(panel.GetConfigID, panel) or nil
	probe.panelTreeID = panel and Call(panel.GetTalentTreeID, panel) or nil
	probe.configs = self:Configs()
	self.points = nil
	probe.masterChef = self:MasterChefPoints()
	probe.configID = self.configID
	if CP.db then CP.db.legacyProbe = probe end
	CP:Print("legacy probe: Master Chef %s", probe.masterChef and (probe.masterChef .. " points (config " .. tostring(self.configID) .. ")")
		or ("not found (configs looked at: " .. (#probe.configs > 0 and table.concat(probe.configs, ", ") or "none") .. ")"))
	local m = probe.mouse
	CP:Print("legacy probe: mouse over %s%s", m and m.name or "nothing",
		m and #m.parents > 0 and (" (in " .. table.concat(m.parents, " < ") .. ")") or "")
	if m then
		for _, line in ipairs(m.getters) do CP:Print("  %s", line) end
	end
	CP:Print("  API tables: %s", #probe.apis > 0 and table.concat(probe.apis, " | ") or "none named legacy/trait/talent")
	CP:Print("  frames: %s; functions: %s", #probe.frames > 0 and table.concat(probe.frames, ", ") or "none",
		#probe.funcs > 0 and table.concat(probe.funcs, ", ") or "none")
	CP:Print("  looking for the Master Chef and Bartering spells; a minute or two...")
	local wanted = {}
	for _, n in ipairs(self.NAMES) do wanted[n:lower()] = true end
	self.scanning = { next = 1, probe = probe, wanted = wanted, started = Now() }
	After(0, function() Legacy:Chunk() end)
end

function Legacy:Chunk()
	local s = self.scanning
	if not s then return end
	local deadline = Now() + self.BUDGET_MS
	local id = s.next
	while id <= self.SCAN_MAX do
		local name = SpellName(id)
		if type(name) == "string" and s.wanted[name:lower()] then
			s.probe.spells[#s.probe.spells + 1] = self:SpellRecord(id, name)
		end
		id = id + 1
		if id % 1000 == 0 and Now() >= deadline then break end
	end
	s.next = id
	if id <= self.SCAN_MAX then
		After(0, function() Legacy:Chunk() end)
		return
	end
	self.scanning = nil
	s.probe.scanSeconds = (Now() - s.started) / 1000
	if #s.probe.spells == 0 then
		CP:Print("legacy probe: no spell named Master Chef or Bartering")
	end
	for _, r in ipairs(s.probe.spells) do
		CP:Print("  %s %d%s: player spell %s, known %s, spellbook %s, aura %s", r.name, r.id,
			r.subtext and r.subtext ~= "" and (" (" .. r.subtext .. ")") or "",
			tostring(r.isPlayerSpell), tostring(r.isSpellKnown), tostring(r.bookKnown), tostring(r.aura))
	end
	CP:Print("legacy probe done (%.0f s). Saved for the author: /reload or log out so the game writes it to the file.", s.probe.scanSeconds)
end

---------------------------------------------------------------------------
-- Master Chef points
---------------------------------------------------------------------------

-- The node's rank in that config, or nil when the config has no such node or it is not Master Chef's.
function Legacy:NodeRank(configID, nodeID, spellID)
	local T = C_Traits
	local info = Call(T.GetNodeInfo, configID, nodeID)
	if type(info) ~= "table" or info.ID ~= nodeID then return nil end
	local entryID = (type(info.activeEntry) == "table" and info.activeEntry.entryID) or (type(info.entryIDs) == "table" and info.entryIDs[1])
	local entry = entryID and Call(T.GetEntryInfo, configID, entryID)
	local def = type(entry) == "table" and entry.definitionID and Call(T.GetDefinitionInfo, entry.definitionID)
	if not (type(def) == "table" and def.spellID == spellID) then return nil end
	return tonumber(info.activeRank) or tonumber(info.currentRank) or tonumber(info.ranksPurchased) or 0
end

function Legacy.TreePanel()
	local f = _G.LegacySystemFrame
	return f and f.TreePage and f.TreePage.LegacyTreeTraitPanel or nil
end

-- config IDs to look in: the one found before, the tree panel's, then every config the client lists by type
function Legacy:Configs()
	local list, seen = {}, {}
	local function Add(id)
		if type(id) == "number" and id > 0 and not seen[id] then seen[id] = true; list[#list + 1] = id end
	end
	Add(self.configID)
	local panel = Legacy.TreePanel()
	if panel then Add(Call(panel.GetConfigID, panel)) end
	if C_Traits and type(C_Traits.GetConfigsByType) == "function" and Enum and type(Enum.TraitConfigType) == "table" then
		local types = {}
		for _, t in pairs(Enum.TraitConfigType) do if type(t) == "number" then types[#types + 1] = t end end
		table.sort(types)
		for _, t in ipairs(types) do
			local ids = Call(C_Traits.GetConfigsByType, t)
			if type(ids) == "table" then for _, id in ipairs(ids) do Add(id) end end
		end
	end
	return list
end

-- Points in Master Chef (0-5), or nil when the client does not say.
function Legacy:Detect()
	if not (C_Traits and type(C_Traits.GetNodeInfo) == "function") then return nil end
	for _, id in ipairs(self:Configs()) do
		local rank = self:NodeRank(id, self.MASTER_CHEF_NODE, self.MASTER_CHEF_SPELL)
		if rank then
			self.configID = id
			return math.max(0, math.min(5, rank))
		end
	end
	return nil
end

-- cached until a trait changes (Refresh)
function Legacy:MasterChefPoints()
	if self.points == nil then
		local p = self:Detect()
		if p == nil then self.points = false else self.points = p end
	end
	return self.points or nil
end

-- a trait changed or the world loaded: read again, and re-price when the points changed
function Legacy:Refresh()
	local before = self.points
	self.points = nil
	local now = self:MasterChefPoints()
	if (now or false) ~= (before or false) then
		CP:Debug("Master Chef: %s points from the legacy tree", tostring(now))
		CP:Fire("PRICES_UPDATED", "legacy") -- the cached numbers go, every view re-prices
	end
end

for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "TRAIT_CONFIG_UPDATED", "TRAIT_NODE_CHANGED", "TRAIT_TREE_CHANGED", "TRADE_SKILL_SHOW" }) do
	pcall(CP.RegisterEvent, CP, event, function() Legacy:Refresh() end)
end

function Legacy:Command(rest)
	if (rest or ""):lower() == "clear" then
		if CP.db then CP.db.legacyProbe = nil end
		self.scanning = nil
		CP:Print("legacy probe forgotten")
		return
	end
	self:Run()
end
