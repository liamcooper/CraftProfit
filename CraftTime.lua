-- CraftProfit :: CraftTime
-- Determines how long a recipe takes to craft (in seconds), taking into account:
--   1. Observed cast times from UNIT_SPELLCAST_START (exact, automatically reflects any item/buff/haste)
--   2. Client spell cast time (C_Spell.GetSpellInfo / GetSpellInfo)
--   3. Equipped items and active buffs that reduce crafting time (e.g. Cookie's Stirring Rod,
--      or any equipped item whose tooltip mentions crafting/cooking speed or cast time reduction)

local _, CP = ...
local CT = {}
CP.CraftTime = CT

CT.MIN_CRAFT_TIME = 0.5 -- floor (seconds) for instant crafts so GPH never divides by zero

-- Known items that reduce crafting time.
--   pct: fractional reduction of CAST TIME (0.20 = cast takes 20% less time). A tooltip that says
--     "+25% speed" is pct = 1 - 1/1.25 = 0.20, not 0.25.
--   setTime: fixed cast time in seconds.
--   profession: optional skill line name ("Cooking", etc.); nil = applies to all recipes
--   slot: optional hint; all equipped slots (1..19) are scanned
CT.KNOWN_ITEMS = {
	-- Forever tooltip: "Equip: Increases your Cooking speed by 25%." (Deadmines, Cookie) -> time x0.8.
	[5198] = { name = "Cookie's Stirring Rod", pct = 0.20, profession = "Cooking" },
	-- NOTE: Forever's Chef's Hat is item 268829 (poor cosmetic head piece, no known source, hidden dummy
	-- spell 1283825) with no documented cooking-speed effect, so it is deliberately NOT listed here with a
	-- modifier. The retail/WotLK hat (item 46349 / spell 67556, cooking -> 0.5s, bought for Epicurean's
	-- Awards in Dalaran) does not exist on this client. If the Forever hat ever gains a speed effect, the
	-- tooltip scan below and observed cast times will pick it up without an entry here.
}

-- Known buffs (spellID) that reduce crafting time. Empty for now: no Forever crafting-speed buff is
-- verified (retail entries such as Darkmoon Firewater are gathering/Deftness, not crafting, and do not
-- exist here). Actual buff effects are captured exactly by observed cast times.
CT.KNOWN_BUFFS = {}

-- Session cache of observed cast durations: recipeID -> seconds.
-- Cleared whenever equipped gear changes so equipping/unequipping speed items takes effect immediately.
local observed = {}
local gearModifiers = {} -- list of { name, pct, setTime, profession }
local gearScanned = false

local function GetSkillLineName(recipeID)
	if C_TradeSkillUI and C_TradeSkillUI.GetTradeSkillLineForRecipe then
		local ok, _, lineName = pcall(C_TradeSkillUI.GetTradeSkillLineForRecipe, recipeID)
		if ok and type(lineName) == "string" and lineName ~= "" then
			return lineName
		end
	end
	return nil
end

local function MatchesProfession(modProf, recipeProf)
	if not modProf then return true end
	if not recipeProf then return false end
	return recipeProf:lower():find(modProf:lower(), 1, true) ~= nil
end

-- Parse a tooltip line for crafting/cooking speed or cast time reduction.
-- Returns pct (fraction OFF cast time, 0..0.9), profession (or nil) when matched.
-- The two wordings mean different maths and must not be conflated:
--   "reduces cooking time by 25%"   -> time x0.75  (pct 0.25)
--   "increases cooking speed by 25%" -> time /1.25  (pct 0.20)
local function ParseSpeedLine(text)
	if type(text) ~= "string" or text == "" then return nil end
	local lower = text:lower()
	local prof
	if lower:find("cook", 1, true) then prof = "Cooking" end

	local timePct = lower:match("reduces?%s+.-craft%a*%s+time%s+by%s+(%d+)%%")
		or lower:match("reduces?%s+.-cook%a*%s+time%s+by%s+(%d+)%%")
	if timePct then
		local n = tonumber(timePct)
		if not n or n <= 0 or n >= 100 then return nil end
		return n / 100, prof
	end

	local speedPct = lower:match("[a-z]+%s+speed.-by%s+(%d+)%%")
		or lower:match("craft%a*%s+speed.-(%d+)%%")
		or lower:match("(%d+)%%%s+faster%s+craft")
		or lower:match("(%d+)%%%s+faster%s+cook")
	if not speedPct then return nil end
	local n = tonumber(speedPct)
	if not n or n <= 0 or n >= 100 then return nil end
	return n / (100 + n), prof
end

local function ScanTooltipForItem(slot)
	if not (C_TooltipInfo and C_TooltipInfo.GetInventoryItem) then return nil end
	local ok, data = pcall(C_TooltipInfo.GetInventoryItem, "player", slot)
	if not (ok and type(data) == "table" and type(data.lines) == "table") then return nil end
	for _, line in ipairs(data.lines) do
		local pct, prof = ParseSpeedLine(line and line.leftText)
		if pct then return pct, prof end
	end
	return nil
end

function CT:ScanGear()
	wipe(gearModifiers)
	gearScanned = true
	if not GetInventoryItemID then return end
	for slot = 1, 19 do
		local ok, itemID = pcall(GetInventoryItemID, "player", slot)
		if ok and itemID then
			local known = self.KNOWN_ITEMS[itemID]
			local tipPct, tipProf = ScanTooltipForItem(slot)
			if tipPct then
				-- Prefer the live tooltip percentage if the client describes the item's exact bonus.
				local itemName = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID))
					or (known and known.name) or ("item " .. itemID)
				table.insert(gearModifiers, { name = itemName, pct = tipPct, profession = tipProf or (known and known.profession) })
			elseif known then
				table.insert(gearModifiers, { name = known.name, pct = known.pct, setTime = known.setTime, profession = known.profession })
			end
		end
	end
end

local function ActiveBuffModifiers()
	local mods = {}
	if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
		for i = 1, 40 do
			local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
			if not (ok and aura) then break end
			local known = aura.spellId and CT.KNOWN_BUFFS[aura.spellId]
			if known then table.insert(mods, known) end
		end
	elseif UnitBuff then
		for i = 1, 40 do
			local ok, _, _, _, _, _, _, _, _, _, spellID = pcall(UnitBuff, "player", i)
			if not ok or not spellID then break end
			local known = CT.KNOWN_BUFFS[spellID]
			if known then table.insert(mods, known) end
		end
	end
	return mods
end

-- Raw cast time reported by the client API in seconds, or nil when unknown.
function CT:GetBaseCastTime(recipeID)
	if not recipeID then return nil end
	if C_Spell and C_Spell.GetSpellInfo then
		local ok, info = pcall(C_Spell.GetSpellInfo, recipeID)
		if ok and type(info) == "table" and type(info.castTime) == "number" then
			return info.castTime / 1000
		end
	end
	if GetSpellInfo then
		local ok, _, _, _, castTime = pcall(GetSpellInfo, recipeID)
		if ok and type(castTime) == "number" then
			return castTime / 1000
		end
	end
	return nil
end

-- Returns castTime (seconds), source ("observed" | "modified" | "spell"), modifierName (or nil).
function CT:GetCastTime(recipeID)
	if not recipeID then return nil end
	if observed[recipeID] then
		return math.max(self.MIN_CRAFT_TIME, observed[recipeID]), "observed", nil
	end

	local base = self:GetBaseCastTime(recipeID)
	if not base then return nil end
	if base <= 0 then
		return self.MIN_CRAFT_TIME, "spell", nil
	end

	if not gearScanned then self:ScanGear() end
	local recipeProf = GetSkillLineName(recipeID)
	local bestTime = base
	local appliedName

	local function ApplyList(list)
		for _, mod in ipairs(list) do
			if MatchesProfession(mod.profession, recipeProf) then
				if mod.setTime and mod.setTime < bestTime then
					bestTime = mod.setTime
					appliedName = mod.name
				elseif mod.pct and mod.pct > 0 then
					bestTime = bestTime * (1 - mod.pct)
					appliedName = appliedName and (appliedName .. ", " .. mod.name) or mod.name
				end
			end
		end
	end

	ApplyList(gearModifiers)
	ApplyList(ActiveBuffModifiers())

	bestTime = math.max(self.MIN_CRAFT_TIME, bestTime)
	if appliedName then
		return bestTime, "modified", appliedName
	end
	return bestTime, "spell", nil
end

function CT:GetActiveModifiers()
	if not gearScanned then self:ScanGear() end
	local list = {}
	for _, m in ipairs(gearModifiers) do table.insert(list, m) end
	for _, m in ipairs(ActiveBuffModifiers()) do table.insert(list, m) end
	return list
end

function CT:Invalidate()
	wipe(observed)
	self:ScanGear()
	if CP.Calc then CP.Calc:Invalidate() end
	CP:Fire("CRAFT_TIME_UPDATED")
end

-- Record actual cast duration when the player crafts a recipe.
local function OnSpellcastStart(_, unit)
	if unit ~= "player" or not UnitCastingInfo then return end
	local ok, _, _, _, startMS, endMS, isTradeSkill, _, _, spellID = pcall(UnitCastingInfo, "player")
	if not (ok and spellID and startMS and endMS and endMS > startMS) then return end
	if not isTradeSkill and not (CP.db and CP.db.recipeCache and CP.db.recipeCache[spellID]) then return end
	local sec = (endMS - startMS) / 1000
	if observed[spellID] and math.abs(observed[spellID] - sec) < 0.05 then return end
	observed[spellID] = sec
	CP:Debug("observed craft time for recipe %d: %.2fs", spellID, sec)
	if CP.Calc then CP.Calc:Invalidate() end
	CP:Fire("CRAFT_TIME_UPDATED")
end

CP:RegisterEvent("UNIT_SPELLCAST_START", OnSpellcastStart)
CP:RegisterEvent("PLAYER_EQUIPMENT_CHANGED", function() CT:Invalidate() end)
CP:RegisterEvent("PLAYER_LOGIN", function() CT:ScanGear() end)
