-- CraftProfit :: Unlearned
-- /cf unlearned: what the client offers for recipes of the open profession that the character has not learned,
-- before the recipe list shows them (2026-12-04). Run it with a profession window open. It reports and keeps in
-- CraftProfitDB.probes.unlearned:
--   * GetAllRecipeIDs: how many recipes it lists, learned and not
--   * the default list's filters for learned / unlearned recipes (read only) and how many unlearned rows it shows
--   * the recipe name lookup (Trainer.lua, a walk over spell IDs): recipes of this profession it finds that
--     GetAllRecipeIDs does not list
--   * one unlearned recipe asked for with C_TradeSkillUI.OpenRecipe, as a click in the recipe list does (the
--     command is typed, so it is a key press like a click), and what the recipe details show half a second later
-- /cf unlearned <recipeID> asks for that recipe instead.

local _, CP = ...
local Unlearned = {}
CP.Unlearned = Unlearned

local function Results(ok, ...)
	if not ok then return nil end
	return ...
end

local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	return Results(pcall(fn, ...))
end

local function After(seconds, fn)
	if C_Timer and C_Timer.After then C_Timer.After(seconds, fn) else fn() end
end

local function Info(id)
	local T = C_TradeSkillUI
	local info = T and Call(T.GetRecipeInfo, id)
	return type(info) == "table" and info or nil
end

-- recipe IDs in the default list, with their learned state
local function BlizzardRows()
	local page = ProfessionsFrame and ProfessionsFrame.CraftingPage
	local box = page and page.RecipeList and page.RecipeList.ScrollBox
	local dp = box and Call(box.GetDataProvider, box)
	local rows = {}
	if not (dp and type(dp.GetRootNode) == "function") then return rows end
	local function Walk(node)
		local kids = type(node.GetNodes) == "function" and node:GetNodes() or node.nodes or {}
		for _, child in ipairs(kids) do
			local d = type(child.GetData) == "function" and child:GetData() or child.data
			if type(d) == "table" and type(d.recipeInfo) == "table" and d.recipeInfo.recipeID and not d.recipeInfo.favoritesInstance then
				rows[d.recipeInfo.recipeID] = d.recipeInfo.learned ~= false
			end
			Walk(child)
		end
	end
	pcall(Walk, Call(dp.GetRootNode, dp) or {})
	return rows
end

function Unlearned:Check(rest)
	local T = C_TradeSkillUI
	local page = ProfessionsFrame and ProfessionsFrame.CraftingPage
	if not (T and page and Call(ProfessionsFrame.IsShown, ProfessionsFrame)) then
		CP:Print("unlearned check: open a profession window first")
		return
	end
	local rec = { at = time(), version = CP.version }
	local base = Call(T.GetBaseProfessionInfo)
	local child = Call(T.GetChildProfessionInfo)
	rec.profession = type(base) == "table" and base.professionName or nil
	rec.professionID = type(base) == "table" and base.professionID or nil
	rec.childID = type(child) == "table" and child.professionID or nil

	local ids = Call(T.GetAllRecipeIDs) or {}
	local inAll, learned, unlearned = {}, 0, {}
	for _, id in ipairs(ids) do
		inAll[id] = true
		local info = Info(id)
		if info and info.learned then learned = learned + 1 else unlearned[#unlearned + 1] = id end
	end
	rec.all, rec.learned, rec.unlearned = #ids, learned, #unlearned
	rec.unlearnedSample = {}
	for i = 1, math.min(5, #unlearned) do
		local info = Info(unlearned[i])
		rec.unlearnedSample[i] = string.format("%d %s (category %s)", unlearned[i], tostring(info and info.name), tostring(info and info.categoryID))
	end

	rec.filters = {}
	for _, name in ipairs({ "GetShowLearned", "GetShowUnlearned", "GetOnlyShowMakeableRecipes", "GetOnlyShowSkillUpRecipes", "GetOnlyShowFirstCraftRecipes" }) do
		if type(T[name]) == "function" then rec.filters[#rec.filters + 1] = name .. "=" .. tostring(Call(T[name])) end
	end
	for _, name in ipairs({ "SetShowLearned", "SetShowUnlearned" }) do
		rec.filters[#rec.filters + 1] = name .. (type(T[name]) == "function" and " exists" or " missing")
	end
	local rows = BlizzardRows()
	local listed, listedUnlearned = 0, 0
	for _, isLearned in pairs(rows) do
		listed = listed + 1
		if not isLearned then listedUnlearned = listedUnlearned + 1 end
	end
	rec.listRows, rec.listUnlearned = listed, listedUnlearned

	-- recipes of this profession found by name lookup that GetAllRecipeIDs does not list
	local Tr = CP.Trainer
	if Tr and Tr.names and Tr.lineOf and rec.profession then
		local extra, sample = 0, {}
		for _, list in pairs(Tr.names) do
			for _, id in ipairs(list) do
				local line = Tr.lineOf[id]
				if not inAll[id] and line and Tr.SameLine(line, rec.profession) and Tr.RecipeSchematic(id) then
					extra = extra + 1
					if #sample < 5 then sample[#sample + 1] = id end
				end
			end
		end
		rec.walkExtra, rec.walkSample = extra, sample
	elseif Tr and Tr.StartScan then
		Tr:StartScan()
		rec.walkExtra = "lookup still building: run /cf unlearned again in a minute"
	end

	-- one unlearned recipe asked for, as a click does
	local target = tonumber(rest or "")
	if not target then
		for _, id in ipairs(unlearned) do
			if rows[id] == nil then target = id break end -- one the default list does not show, if any
		end
		target = target or unlearned[1] or (rec.walkSample and rec.walkSample[1])
	end
	rec.target = target
	if CP.db then
		CP.db.probes = CP.db.probes or {}
		CP.db.probes.unlearned = rec
	end
	CP:Print("unlearned check, %s: GetAllRecipeIDs %d (learned %d, not learned %d); default list %d rows, %d not learned",
		tostring(rec.profession), rec.all, rec.learned, rec.unlearned, rec.listRows, rec.listUnlearned)
	CP:Print("  filters: %s", table.concat(rec.filters, ", "))
	CP:Print("  name lookup, not in GetAllRecipeIDs: %s", tostring(rec.walkExtra))
	if not target then
		CP:Print("  no unlearned recipe to try opening")
		return
	end
	local info = Info(target)
	rec.targetInfo = info and string.format("name %s, learned %s, category %s", tostring(info.name), tostring(info.learned), tostring(info.categoryID)) or "none"
	CP:Print("  asking the game for recipe %d (GetRecipeInfo: %s)...", target, rec.targetInfo)
	local list = CP.UI and CP.UI.ProfitList
	if list and list.Ask then list:Ask("open recipe", T.OpenRecipe, target) else pcall(T.OpenRecipe, target) end
	After(0.5, function()
		local form = page.SchematicForm
		local shown = form and Call(form.GetRecipeInfo, form)
		rec.formRecipe = type(shown) == "table" and shown.recipeID or nil
		rec.formLearned = type(shown) == "table" and shown.learned or nil
		rec.formShown = form and Call(form.IsShown, form) or false
		rec.windowOpen = Call(ProfessionsFrame.IsShown, ProfessionsFrame) or false
		CP:Print("  recipe details now show %s (learned %s, details shown %s, window open %s): %s", tostring(rec.formRecipe),
			tostring(rec.formLearned), tostring(rec.formShown), tostring(rec.windowOpen),
			rec.formRecipe == target and "the unlearned recipe opened" or "it did not open")
		CP:Print("unlearned check saved for the author: /reload or log out so the game writes it to the file.")
	end)
end

---------------------------------------------------------------------------
-- Where to learn a recipe
---------------------------------------------------------------------------
-- Only what was seen: CraftPath's recorded trainers and recipe vendors (its Data.lua and the visits its recorder
-- and ProfessionRecorder kept on this account), and recipe items CraftProfit priced on a tooltip
-- (CP.db.recipeItems, filled by Tooltip:RecipeFor). The client itself says nothing about where an unlearned
-- recipe is taught. Nothing found: "not known".

local function Profession()
	local T = C_TradeSkillUI
	local base = T and Call(T.GetBaseProfessionInfo)
	if type(base) ~= "table" then return nil end
	return base
end

-- CraftPath's sources for the open profession: [recipeID] = { skill, cost, npc }, read once per profession.
function Unlearned:CraftPathSources()
	local CPa = _G.CraftPath
	local prof = Profession()
	if not (type(CPa) == "table" and type(CPa.Data) == "table" and prof) then return {} end
	local c = self.cpathCache
	if c and c.key == prof.professionID then return c.map end
	local keys = CPa.Data.PROF_KEYS or {}
	local key = keys[prof.professionID] or keys[prof.parentProfessionID or -1]
	local map = {}
	local faction = type(UnitFactionGroup) == "function" and UnitFactionGroup("player") or nil
	local NpcFor = type(CPa.Model) == "table" and CPa.Model.NpcFor or nil
	local profArg = { name = prof.professionName, key = key }
	local function Use(npc)
		if type(npc) ~= "table" then return nil end
		if type(NpcFor) ~= "function" then return npc end
		local ok, use = pcall(NpcFor, npc, profArg, faction)
		return ok and use or nil
	end
	for id, src in pairs((key and type(CPa.Data.sources) == "table" and CPa.Data.sources[key]) or {}) do
		local npc = CPa.Data.npcs and CPa.Data.npcs[src[3]]
		local use = Use(npc)
		if use then map[id] = { src[1], src[2], use } end
	end
	-- recorded visits win, as in CraftPath
	if type(CPa.Model) == "table" and type(CPa.Model.RecordedSources) == "function" then
		local infos = {}
		local list = CP.UI and CP.UI.ProfitList
		for _, info in ipairs(list and list:Unlearned() or {}) do infos[info.recipeID] = info end
		local ok, recorded = pcall(CPa.Model.RecordedSources, CPa.Model, prof.professionName, infos)
		if ok and type(recorded) == "table" then
			for id, src in pairs(recorded) do
				local use = Use(src[3])
				if use then map[id] = { src[1], src[2], use } end
			end
		end
	end
	self.cpathCache = { key = prof.professionID, map = map }
	return map
end

local function ItemName(itemID)
	local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
	local name = get and Call(get, itemID)
	if not name and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, itemID) end
	return name
end

local function ItemBind(itemID)
	local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
	if not get then return nil end
	return (select(14, Call(get, itemID)))
end

local function ItemIcon(itemID)
	local get = (C_Item and C_Item.GetItemIconByID) or GetItemIcon
	return get and Call(get, itemID) or nil
end

-- Recipe items in CraftProfit's Auction House scans: [recipeID] = itemID. The scanned items that are recipes
-- (GetItemInfoInstant: no server call) are matched to the recipe they teach the way the recipe tooltips do
-- (Tooltip:RecipeFor, by name and profession). Built once per scan; items whose name has not loaded yet are
-- tried again on the next look (GET_ITEM_INFO_RECEIVED draws the page again).
local RECIPE_CLASS = 9
function Unlearned:ScannedRecipeItems()
	local realm = CP.GetRealmDB and CP:GetRealmDB()
	if not (realm and type(realm.prices) == "table") then return {} end
	local c = self.scanIndex
	if c and c.scan == realm.lastScan and not c.pending then return c.map end
	if not (c and c.scan == realm.lastScan) then
		local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
		local items = {}
		if instant then
			for itemID in pairs(realm.prices) do
				if select(6, Call(instant, itemID)) == RECIPE_CLASS then items[#items + 1] = itemID end
			end
		end
		c = { scan = realm.lastScan, items = items, map = {} }
	end
	local pending = false
	local Tip = CP.Tooltip
	for _, itemID in ipairs(c.items) do
		if Tip and Tip.RecipeFor then
			local recipeID, state = Tip:RecipeFor(itemID)
			if recipeID then
				c.map[recipeID] = itemID
			elseif state == "scanning" or (Tip.recipeOf and Tip.recipeOf[itemID] == nil) then
				pending = true -- name lookup still building, or the item's name not loaded yet
				ItemName(itemID)
			end
		end
	end
	c.pending = pending
	self.scanIndex = c
	return c.map
end

-- The recipe's item when the last Auction House scan saw it listed: itemID, lowest buyout, seconds since.
-- An item the last scan did not see is not offered (it may have sold).
function Unlearned:AuctionOffer(recipeID)
	local realm = CP.GetRealmDB and CP:GetRealmDB()
	if not (realm and type(realm.prices) == "table") then return nil end
	local itemID = self:ScannedRecipeItems()[recipeID] or (CP.db and CP.db.recipeItems and CP.db.recipeItems[recipeID])
	local rec = itemID and realm.prices[itemID]
	if not (rec and type(rec[1]) == "number" and rec[1] > 0 and (rec[2] or 0) > 0 and rec[3]) then return nil end
	if realm.lastScan and rec[3] < realm.lastScan then return nil end
	return itemID, rec[1], time() - rec[3]
end

-- { { "Trainer", "Godan, Orgrimmar, The Drag - skill 150 - 1g" }, ... }, empty when nothing is known
function Unlearned:Sources(recipeID)
	local out = {}
	local src = self:CraftPathSources()[recipeID]
	if src then
		local npc = src[3]
		local where = tostring(npc.name or "?")
		if type(npc.place) == "string" and npc.place ~= "" then where = where .. ", " .. npc.place end
		local bits = { where }
		if type(src[1]) == "number" and src[1] > 0 then bits[#bits + 1] = "skill " .. src[1] end
		if type(src[2]) == "number" and src[2] > 0 then bits[#bits + 1] = CP:FormatMoney(src[2]) end
		out[#out + 1] = { npc.kind == "vendor" and "Vendor" or "Trainer", table.concat(bits, " - ") }
	end
	local offer, price, age = self:AuctionOffer(recipeID)
	if offer then
		out[#out + 1] = { "Auction House", string.format("can be bought for %s (scan %s)", CP:FormatMoney(price), CP:FormatAge(age)) }
	else
		local itemID = CP.db and CP.db.recipeItems and CP.db.recipeItems[recipeID]
		if itemID then out[#out + 1] = { "Recipe item", ItemName(itemID) or ("item " .. itemID) } end
	end
	return out
end

local function Grey()
	local c = DISABLED_FONT_COLOR
	if c and c.GetRGB then return c:GetRGB() end
	return 0.5, 0.5, 0.5
end

-- The hover lines for an unlearned recipe in the list.
function Unlearned:AddTooltipLines(tt, recipeID)
	local r, g, b = Grey()
	tt:AddLine("Not learned yet", 1, 0.25, 0.25)
	local sources = self:Sources(recipeID)
	if #sources == 0 then
		tt:AddLine("Where to learn: not known", r, g, b)
	else
		for _, s in ipairs(sources) do tt:AddDoubleLine(s[1], s[2], 1, 0.82, 0, 1, 1, 1) end
	end
	tt:AddLine("Click to see reagents and profit.", r, g, b)
end

---------------------------------------------------------------------------
-- The page an unlearned recipe gets in place of the recipe details
---------------------------------------------------------------------------
-- The game does not open an unlearned recipe (the details stay on the recipe before), so a click on one in our
-- list shows this page over the recipe details and the Create buttons below them: what it makes, from what, what
-- that costs and is worth now, and where to learn it. Nothing on it asks the game for anything.

local function Page()
	local page = ProfessionsFrame and ProfessionsFrame.CraftingPage
	return page, page and page.SchematicForm
end

-- a widget method the client may not have (and the test harness has only some): called when it is there
local function M(obj, method, ...)
	local fn = obj and obj[method]
	if type(fn) ~= "function" then return false end
	return (pcall(fn, obj, ...))
end

local unpack = unpack or table.unpack
local GOLD = { 1, 0.82, 0 }
local WHITE = { 1, 1, 1 }
local GREY = { 0.55, 0.55, 0.55 }
local GREEN = { 0.25, 1, 0.25 }
local RED = { 1, 0.3, 0.3 }
local BIND_ON_PICKUP = 1
local PAD = 16
local ICON = 34                 -- reagent icon, the count on it as on the default reagent slots
local CELL_W, CELL_H, CELL_GAP = 196, 40, 10 -- reagent cell: icon, name, price under the name; width fits the page
local SUMMARY_H = 18

local function QualityColor(itemID)
	local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
	local quality = get and select(3, Call(get, itemID))
	local c = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
	if c and c.r then return c.r, c.g, c.b end
	return 1, 1, 1
end

function Unlearned:EnsurePanel()
	if self.panel then return self.panel end
	local page, form = Page()
	if not (page and form) then return nil end
	local p = CP:HideFromGamepad(CreateFrame("Frame", "CraftProfitUnlearnedPanel", page))
	p:SetPoint("TOPLEFT", form, "TOPLEFT", 0, 0)
	p:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", -4, 4)
	p:SetFrameLevel((form:GetFrameLevel() or 0) + 50)
	p:EnableMouse(true) -- the recipe details and Create buttons underneath take no clicks
	p:SetScript("OnSizeChanged", function() Unlearned:RenderPanel() end) -- the reagent cells follow the width

	-- the recipe details' own background (read from the form, nothing written to it), so the page looks like
	-- the window it sits in; a plain dark one when the form shows none
	local bg = p:CreateTexture(nil, "BACKGROUND")
	bg:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
	bg:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
	local dressed = false
	for _, src in ipairs({ form.Background, form.MinimalBackground }) do
		if not dressed and src and Call(src.IsShown, src) then
			local atlas = Call(src.GetAtlas, src)
			local file = not atlas and Call(src.GetTexture, src) or nil
			if atlas then dressed = M(bg, "SetAtlas", atlas) elseif file then dressed = M(bg, "SetTexture", file) end
		end
	end
	if not dressed then bg:SetColorTexture(0.07, 0.06, 0.05, 1) end
	-- the form's border drawn again on top of the page edge
	local border = CreateFrame("Frame", nil, p, "NineSlicePanelTemplate")
	border:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
	border:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
	if NineSliceUtil and NineSliceUtil.ApplyLayoutByName then pcall(NineSliceUtil.ApplyLayoutByName, border, "InsetFrameTemplate") end

	local icon = CreateFrame("Button", nil, p)
	icon:SetSize(42, 42)
	icon:SetPoint("TOPLEFT", p, "TOPLEFT", PAD, -PAD)
	icon.Edge = icon:CreateTexture(nil, "BACKGROUND")
	icon.Edge:SetPoint("TOPLEFT", icon, "TOPLEFT", -1, 1)
	icon.Edge:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 1, -1)
	icon.Edge:SetColorTexture(0, 0, 0, 1)
	icon.Tex = icon:CreateTexture(nil, "ARTWORK")
	icon.Tex:SetPoint("TOPLEFT", icon, "TOPLEFT", 0, 0)
	icon.Tex:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 0, 0)
	icon:SetScript("OnEnter", function(self)
		if not GameTooltip then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		if self.itemID then
			GameTooltip:SetItemByID(self.itemID)
		elseif self.spellID and GameTooltip.SetSpellByID then
			GameTooltip:SetSpellByID(self.spellID)
		end
		GameTooltip:Show()
	end)
	icon:SetScript("OnLeave", function() if GameTooltip_Hide then GameTooltip_Hide() end end)
	p.Icon = icon

	p.Title = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
	p.Title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, -3)
	p.Title:SetPoint("RIGHT", p, "RIGHT", -PAD, 0)
	p.Title:SetJustifyH("LEFT")
	M(p.Title, "SetWordWrap", false)
	p.Sub = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	p.Sub:SetPoint("TOPLEFT", p.Title, "BOTTOMLEFT", 0, -5)
	p.Sub:SetTextColor(1, 0.3, 0.3)
	p.Sub:SetText("Not learned yet")

	p.Sources, p.Cells, p.Summary, p.Headers = {}, {}, {}, {}
	-- line over the totals at the bottom
	p.Rule = p:CreateTexture(nil, "ARTWORK")
	p.Rule:SetHeight(1)
	p.Rule:SetColorTexture(1, 0.82, 0, 0.25)
	p:Hide()
	self.panel = p
	return p
end

local function Header(p, i, text)
	local h = p.Headers[i]
	if not h then
		h = p:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		h:SetJustifyH("LEFT")
		p.Headers[i] = h
	end
	h:SetText(text)
	return h
end

local function SourceLine(p, i)
	local l = p.Sources[i]
	if l then return l end
	l = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	l:SetJustifyH("LEFT")
	M(l, "SetWordWrap", false)
	p.Sources[i] = l
	return l
end

local function Cell(p, i)
	local c = p.Cells[i]
	if c then return c end
	c = CreateFrame("Button", nil, p)
	c:SetSize(CELL_W, CELL_H)
	c.Slot = c:CreateTexture(nil, "BACKGROUND")
	c.Slot:SetPoint("TOPLEFT", c, "TOPLEFT", 0, 0)
	c.Slot:SetSize(ICON + 2, ICON + 2)
	c.Slot:SetColorTexture(0, 0, 0, 0.8)
	c.Icon = c:CreateTexture(nil, "ARTWORK")
	c.Icon:SetPoint("TOPLEFT", c, "TOPLEFT", 1, -1)
	c.Icon:SetSize(ICON, ICON)
	c.Count = c:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	c.Count:SetPoint("BOTTOMRIGHT", c.Icon, "BOTTOMRIGHT", -1, 2)
	c.Count:SetJustifyH("RIGHT")
	c.Name = c:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	c.Name:SetPoint("TOPLEFT", c, "TOPLEFT", ICON + 8, -3)
	c.Name:SetJustifyH("LEFT")
	M(c.Name, "SetWordWrap", false)
	c.Price = c:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	c.Price:SetPoint("TOPLEFT", c.Name, "BOTTOMLEFT", 0, -4)
	c.Price:SetJustifyH("LEFT")
	c:SetScript("OnEnter", function(self)
		if not (GameTooltip and self.itemID) then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetItemByID(self.itemID)
		GameTooltip:Show()
	end)
	c:SetScript("OnLeave", function() if GameTooltip_Hide then GameTooltip_Hide() end end)
	p.Cells[i] = c
	return c
end

local function SummaryLine(p, i)
	local l = p.Summary[i]
	if l then return l end
	l = CreateFrame("Frame", nil, p)
	l:SetHeight(SUMMARY_H)
	l.Left = l:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	l.Left:SetPoint("LEFT", l, "LEFT", 0, 0)
	l.Left:SetJustifyH("LEFT")
	l.Right = l:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	l.Right:SetPoint("RIGHT", l, "RIGHT", 0, 0)
	l.Right:SetJustifyH("RIGHT")
	p.Summary[i] = l
	return l
end

-- What the page shows for a recipe, as data:
--   sources = { { kind, text }, ... }, reagents = { { itemID, qty, name, price, priced }, ... },
--   summary = { { label, value, color }, ... }, eco, quantity
function Unlearned:PanelData(recipeID)
	local d = { sources = self:Sources(recipeID), reagents = {}, summary = {} }
	local eco = CP.Trainer and CP.Trainer:Price(recipeID)
	d.eco = eco
	if not eco or eco.error then return d end
	d.quantity = eco.baseQuantity or eco.quantity
	for _, r in ipairs(eco.reagents or {}) do
		d.reagents[#d.reagents + 1] = {
			itemID = r.itemID, qty = r.qty or 1,
			name = r.itemID and ItemName(r.itemID) or (r.isCurrency and "currency" or "loading..."),
			price = r.total and CP:FormatMoney(r.total) or "no price", priced = r.total ~= nil,
		}
	end
	local function Add(label, value, color) d.summary[#d.summary + 1] = { label, value, color or WHITE } end
	if eco.costComplete then
		Add("Craft cost", CP:FormatMoney(eco.cost))
	elseif (eco.cost or 0) > 0 then
		Add("Craft cost", CP:FormatMoney(eco.cost) .. string.format(" +%d unpriced", eco.missing or 0), GREY)
	else
		Add("Craft cost", "no reagent prices", GREY)
	end
	if eco.outputItemID then
		local bind = ItemBind(eco.outputItemID)
		if bind == BIND_ON_PICKUP then
			Add("Crafted item worth", "N/A (BoP)", GREY)
		elseif eco.sale then
			Add("Crafted item worth", CP:FormatMoney(eco.sale))
			if eco.net then Add("Profit (auction)", CP:FormatMoney(eco.net, { sign = true }), eco.net >= 0 and GREEN or RED) end
		else
			Add("Crafted item worth", "no auction price", GREY)
		end
		if bind ~= BIND_ON_PICKUP and eco.vendorNet then
			Add("Profit (vendor)", CP:FormatMoney(eco.vendorNet, { sign = true }), eco.vendorNet >= 0 and GREEN or RED)
		end
	end
	return d
end

function Unlearned:RenderPanel()
	local p, id = self.panel, self.shown
	if not (p and id) then return end
	local d = self:PanelData(id)
	local info = Info(id)
	local out = d.eco and d.eco.outputItemID
	local title = info and info.name or ("recipe " .. id)
	if d.quantity and d.quantity ~= 1 then title = title .. string.format(" |cff999999x%g|r", d.quantity) end
	p.Title:SetText(title)
	if out then p.Title:SetTextColor(QualityColor(out)) else p.Title:SetTextColor(1, 1, 1) end
	p.Icon.itemID, p.Icon.spellID = out, (not out) and id or nil
	p.Icon.Tex:SetTexture((out and ItemIcon(out)) or (info and info.icon) or 134400)

	local y = -(PAD + 42 + 18)
	local function Place(region, x, height)
		region:ClearAllPoints()
		region:SetPoint("TOPLEFT", p, "TOPLEFT", x, y)
		y = y - height
	end

	-- where to learn
	local h = Header(p, 1, "Where to learn")
	Place(h, PAD, 20)
	h:Show()
	local n = 0
	if #d.sources == 0 then
		n = 1
		local l = SourceLine(p, 1)
		l:SetText("Not known yet")
		l:SetTextColor(unpack(GREY))
		Place(l, PAD + 8, 16)
		l:Show()
	else
		for i, s in ipairs(d.sources) do
			n = i
			local l = SourceLine(p, i)
			l:SetText("|cffffd100" .. s[1] .. ":|r " .. s[2])
			l:SetTextColor(1, 1, 1)
			Place(l, PAD + 8, 16)
			l:SetPoint("RIGHT", p, "RIGHT", -PAD, 0)
			l:Show()
		end
	end
	for i = n + 1, #p.Sources do p.Sources[i]:Hide() end

	-- reagents, two to a row like the default reagent slots
	y = y - 14
	h = Header(p, 2, "Reagents")
	Place(h, PAD, 24)
	h:Show()
	if #d.reagents == 0 then
		local l = SourceLine(p, n + 1)
		l:SetText(d.eco and not d.eco.error and "None" or "No recipe data from the game for it")
		l:SetTextColor(unpack(GREY))
		Place(l, PAD + 8, 16)
		l:Show()
	end
	local top = y
	-- two cells side by side in the page's width
	local width = p:GetWidth() or 0
	local cellW = width > 0 and math.floor((width - 2 * PAD - CELL_GAP) / 2) or CELL_W
	for i, r in ipairs(d.reagents) do
		local c = Cell(p, i)
		local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
		c:SetSize(cellW, CELL_H)
		c.Name:SetWidth(cellW - ICON - 10)
		c:ClearAllPoints()
		c:SetPoint("TOPLEFT", p, "TOPLEFT", PAD + col * (cellW + CELL_GAP), top - row * (CELL_H + 6))
		c.itemID = r.itemID
		c.Icon:SetTexture((r.itemID and ItemIcon(r.itemID)) or 134400)
		c.Count:SetText(r.qty > 1 and tostring(r.qty) or "")
		c.Name:SetText(r.name)
		if r.itemID then c.Name:SetTextColor(QualityColor(r.itemID)) end
		c.Price:SetText(r.price)
		if r.priced then c.Price:SetTextColor(1, 1, 1) else c.Price:SetTextColor(unpack(GREY)) end
		c:Show()
	end
	for i = #d.reagents + 1, #p.Cells do p.Cells[i]:Hide() end

	-- totals at the bottom, a rule above them
	local count = #d.summary
	for i, s in ipairs(d.summary) do
		local l = SummaryLine(p, i)
		l:ClearAllPoints()
		l:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", PAD, PAD + (count - i) * SUMMARY_H)
		l:SetPoint("RIGHT", p, "RIGHT", -PAD, 0)
		l.Left:SetText(s[1])
		l.Right:SetText(s[2])
		l.Right:SetTextColor(unpack(s[3]))
		l:Show()
	end
	for i = count + 1, #p.Summary do p.Summary[i]:Hide() end
	p.Rule:ClearAllPoints()
	p.Rule:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", PAD, PAD + count * SUMMARY_H + 6)
	p.Rule:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -PAD, PAD + count * SUMMARY_H + 6)
	if count > 0 then p.Rule:Show() else p.Rule:Hide() end
end

-- the docked CraftProfit panel belongs to the recipe details: hidden with them
local function Dock()
	local _, form = Page()
	local cp = form and form.cpPanel
	return cp and cp.cpDock
end

function Unlearned:ShowPanel(recipeID)
	local p = self:EnsurePanel()
	if not p then return end
	self.shown = recipeID
	p:Show()
	local dock = Dock()
	if dock then dock:Hide() end
	self:RenderPanel()
end

function Unlearned:HidePanel()
	self.shown = nil
	if self.panel and self.panel:IsShown() then
		self.panel:Hide()
		if CP.UI and CP.UI.RefreshAll then CP.UI:RefreshAll() end
	end
end

CP:On("PRICES_UPDATED", function() if Unlearned.shown then Unlearned:RenderPanel() end end)
CP:RegisterEvent("GET_ITEM_INFO_RECEIVED", function() if Unlearned.shown then Unlearned:RenderPanel() end end)
-- another profession, or CraftPath recorded a visit since: read its sources again
CP:RegisterEvent("TRADE_SKILL_SHOW", function() Unlearned.cpathCache = nil end)
