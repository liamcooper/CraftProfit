-- CraftProfit :: Blocked
-- Records the times the game blocks a protected action and names CraftProfit for it (the "CraftProfit has been
-- blocked from an action only available to the Blizzard UI" popup). The events only say which protected
-- function was blocked, not where the taint came from, so each record also notes what was on screen: the
-- tooltip and its owner, the open windows, how long ago CraftProfit last re-drew a tooltip on Shift, and the
-- call stack at that moment.
-- A chat line points at /cf blocked, which prints the records for a bug report. Nothing here changes behaviour.

local ADDON_NAME, CP = ...
local Blocked = { max = 20, noticeGap = 30 }
CP.Blocked = Blocked

local fmtDate = date or (os and os.date)
local WINDOWS = {
	{ "AuctionHouseFrame", "auction house" }, { "ProfessionsFrame", "professions" }, { "MerchantFrame", "merchant" },
	{ "ClassTrainerFrame", "trainer" }, { "MailFrame", "mail" }, { "BankFrame", "bank" }, { "TradeFrame", "trade" },
}

local function Try(fn, ...)
	local ok, v = pcall(fn, ...)
	if ok then return v end
	return nil
end

-- plain strings and numbers only: the record is saved and printed
local function Plain(v)
	if type(v) == "string" or type(v) == "number" then return v end
	return nil
end

function Blocked:Context()
	local c = {}
	c.combat = Try(function() return InCombatLockdown and InCombatLockdown() end) and true or false
	local tip = GameTooltip
	if tip and Try(function() return tip.IsShown and tip:IsShown() end) then
		c.owner = Plain(Try(function()
			local owner = tip:GetOwner()
			if not owner then return nil end
			return (owner.GetDebugName and owner:GetDebugName()) or (owner.GetName and owner:GetName())
		end)) or "?"
		-- an action bar button: what it does (two reports blocked a click on one with no other clue)
		c.action = Plain(Try(function()
			local owner = tip:GetOwner()
			local slot = owner and (owner.action or (owner.GetAttribute and owner:GetAttribute("action")))
			if type(slot) ~= "number" or not GetActionInfo then return nil end
			local kind, id, subType = GetActionInfo(slot)
			if not kind then return "empty slot " .. slot end
			local name
			if kind == "spell" and C_Spell and C_Spell.GetSpellName then name = C_Spell.GetSpellName(id)
			elseif kind == "item" and C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(id)
			elseif kind == "macro" and GetMacroInfo then name = GetMacroInfo(id) end
			return string.format("%s %s%s%s", kind, tostring(id), (subType and subType ~= "") and ("/" .. tostring(subType)) or "", name and (" " .. name) or "")
		end))
		if CP.Tooltip and CP.Tooltip:ShowsItem(tip) then
			c.item = Plain(Try(function()
				local data = tip.GetPrimaryTooltipData and tip:GetPrimaryTooltipData()
				if type(data) == "table" and data.id then return data.id end
				local _, link = tip:GetItem()
				return CP:ItemIDFromLink(link)
			end)) or "?"
		end
	end
	local last = CP.Tooltip and CP.Tooltip.lastRefresh
	if last and GetTime then c.shiftAgo = math.floor(GetTime() - last) end
	local open = {}
	for _, w in ipairs(WINDOWS) do
		if Try(function() local f = _G[w[1]]; return f and f.IsShown and f:IsShown() end) then open[#open + 1] = w[2] end
	end
	if #open > 0 then c.open = table.concat(open, ", ") end
	c.seen = self:Seen()
	local s = CP.settings or {}
	c.list = string.format("sort %s, profitable only %s, controller UI %s", s.sortByProfit and "on" or "off",
		s.profitableOnly and "on" or "off", CP:GamepadUI() and "on" or "off")
	return c
end

-- Windows opened earlier this session, with the time each was last opened: taint from a window lasts
-- after it closes (the bank's bankType stayed tainted until a reload), so what is open now is not enough.
Blocked.opened = {}
local OPEN_EVENTS = {
	{ "TRADE_SKILL_SHOW", "professions" }, { "BANKFRAME_OPENED", "bank" }, { "MERCHANT_SHOW", "merchant" },
	{ "AUCTION_HOUSE_SHOW", "auction house" }, { "MAIL_SHOW", "mail" }, { "TRAINER_SHOW", "trainer" },
	{ "TRADE_SHOW", "trade" }, { "GUILDBANKFRAME_OPENED", "guild bank" },
	{ false, "filter menu" }, -- the profession window's Filter menu; set by ProfessionUI.lua (no event)
}
for _, e in ipairs(OPEN_EVENTS) do
	if e[1] then CP:RegisterEvent(e[1], function() Blocked.opened[e[2]] = time() end) end
end

function Blocked:Seen()
	local list = {}
	for _, e in ipairs(OPEN_EVENTS) do
		local t = self.opened[e[2]]
		if t then list[#list + 1] = { e[2], t } end
	end
	if #list == 0 then return nil end
	table.sort(list, function(a, b) return a[2] < b[2] end)
	local out = {}
	for i, v in ipairs(list) do out[i] = v[1] .. " " .. (fmtDate and fmtDate("%H:%M", v[2]) or tostring(v[2])) end
	return table.concat(out, ", ")
end

-- The code that was running when the call was refused: the game raises the event from inside the blocked
-- call, so the stack still holds the functions that led to it. CraftProfit's frames above the blocked call
-- (this handler, the event dispatch) are left out; below it they stay, so a call CraftProfit made itself
-- names its caller ("UNKNOWN() blocked" from a pcall in 0.5.15 reports could not be placed without it).
-- The rest is cut so the saved record stays small: the first STACK_TOP lines (the blocked call and what
-- called it) and the last STACK_BOTTOM (where that run of code started: a click, an event, a timer). The
-- start is what places a block that comes from a tainted run of Blizzard code: 0.5.18 controller reports
-- ended ten lines up, inside the controller's focus code, and never showed what made it change focus.
local STACK_TOP, STACK_BOTTOM, STACK_LINE = 5, 8, 160
local STACK_GAP = "..."

function Blocked:Stack()
	-- debugstack(start, top, bottom): the game puts "..." between the two parts when it leaves lines out
	local raw = Try(function() return debugstack and debugstack(2, 60, 20) end)
	if type(raw) ~= "string" then return nil end
	local frames, below = {}, false
	for line in raw:gmatch("[^\r\n]+") do
		line = line:gsub("^%s+", ""):gsub("Interface/AddOns/", ""):gsub("Interface\\AddOns\\", "")
		-- the blocked call: the first C frame that is not one of the pcalls the event dispatch runs handlers in
		if line:find("^%[C%]") and not line:find("pcall'", 1, true) then below = true end
		if line ~= "" and (below or not line:find(ADDON_NAME, 1, true)) then
			if #line > STACK_LINE then line = line:sub(1, STACK_LINE) .. "..." end
			frames[#frames + 1] = line
		end
	end
	if #frames == 0 then return nil end
	-- a second result: every line, for reading what happened (the saved one may have lost the telling line)
	local full = table.concat(frames, "\n")
	if #frames > STACK_TOP + STACK_BOTTOM + 1 then
		local kept = {}
		for i = 1, STACK_TOP do kept[#kept + 1] = frames[i] end
		kept[#kept + 1] = STACK_GAP
		for i = #frames - STACK_BOTTOM + 1, #frames do kept[#kept + 1] = frames[i] end
		frames = kept
	end
	return table.concat(frames, "\n"), full
end

function Blocked:Record(kind, addon, fn)
	if addon ~= ADDON_NAME then return end
	local db = CP.db
	if not db then return end
	local stack = self:Stack() -- first: nothing below may add frames
	local rec = self:Context()
	rec.stack = stack
	rec.taint = self:TaintSummary()
	rec.t, rec.kind, rec.fn = time(), kind, Plain(fn) or "?"
	rec.version = CP.version
	rec.build = Plain(Try(function() return (select(4, GetBuildInfo())) end))
	db.blocked = db.blocked or {}
	table.insert(db.blocked, rec)
	while #db.blocked > self.max do table.remove(db.blocked, 1) end
	-- say so in chat, but not for every blocked call of a burst
	local now = GetTime and GetTime() or rec.t
	if not self.noticeAt or now - self.noticeAt >= self.noticeGap then
		self.noticeAt = now
		-- the record goes to the author by itself when that is on and possible; the player is told either way
		local queued = CP.Net and CP.Net:QueueReport(rec)
		if queued then
			CP:Print("the game blocked %s and named CraftProfit. A report (what |cffffffff/cf blocked|r shows, nothing else) goes to the author when they are online, also through other players who run CraftProfit. |cffffffff/cf report|r turns that off.", rec.fn)
		else
			CP:Print("the game blocked %s and named CraftProfit. Please type |cffffffff/cf blocked|r and send what it prints to the author; it shows what was on screen when it happened.", rec.fn)
		end
	elseif CP.Net then
		CP.Net:QueueReport(rec)
	end
end

---------------------------------------------------------------------------
-- Profession window closes
---------------------------------------------------------------------------
-- Players report the profession window closing by itself (Daniel 2026-12-03: right after learning recipes
-- with the window open and clicking another recipe; no block, no taint, no Lua error). Every close is noted:
-- what hid the window (the call stack of the hide), the profession events of the seconds before and just
-- after, what CraftProfit itself asked of the game (open a recipe, choose the child line) and what the game
-- said about the session at that request.
-- One kind goes to the author like a blocked report: the game ending the session while CraftProfit is inside
-- a request to it. That is the close the players mean (three records by 2026-12-04, all from inside
-- C_TradeSkillUI.OpenRecipe), and it is known exactly. 0.5.19 reported every close within ten seconds of a
-- request that did not look like the player's own; seven of the ten reports that came in were the close
-- button or another window opening. Nothing here changes behaviour (the recipe list does: ProfitList.lua).

Blocked.closeMax, Blocked.trailMax = 10, 20
Blocked.trailBefore, Blocked.trailAfter = 15, 2 -- seconds of events kept before a close, and added after it
Blocked.suspectGap = 10 -- a CraftProfit request this many seconds before a close is noted with it
Blocked.trail = {}

local function Now() return GetTime and GetTime() or 0 end

-- One profession event or CraftProfit request. While a close was just recorded, it also goes into that close.
-- The same event several times at once (the game sends TRADE_SKILL_CLOSE five times) is one line, "x5".
local function AddTo(list, now, text)
	local last = list[#list]
	if last and last[2] == text and now - last[1] < 0.1 then
		last[3] = (last[3] or 1) + 1
	else
		list[#list + 1] = { now, text, 1 }
	end
end
local function Times(e) return (e[3] or 1) > 1 and (" x" .. e[3]) or "" end

function Blocked:Note(text)
	local now = Now()
	local trail = self.trail
	AddTo(trail, now, text)
	while #trail > self.trailMax do table.remove(trail, 1) end
	local rec = self.closing
	if rec then
		if now - rec.at <= self.trailAfter then
			local after = self.closingAfter or {}
			self.closingAfter = after
			AddTo(after, now, text)
			local lines = {}
			for _, e in ipairs(after) do lines[#lines + 1] = string.format("+%.1fs %s%s", e[1] - rec.at, e[2], Times(e)) end
			local base = self.closingBase or ""
			rec.trail = (base ~= "" and (base .. "\n") or "") .. table.concat(lines, "\n")
		else
			self.closing = nil
		end
	end
end

-- A request CraftProfit made to the game (from a click). `detail`: what the game said about the session then.
function Blocked:Request(text, detail)
	self.lastRequest = { Now(), text, detail }
	self:Note("CraftProfit: " .. text)
end

-- Which spell opened the session. A profession is opened by casting one of its spells: the player's last
-- successful cast around the moment the session opened says which it was. `opener` is the text for the
-- record of a close, `openerID` what the recipe list goes by (ProfitList.lua: which sessions it asks the
-- game for a recipe in). Not known (nil) when no cast came with the session: the window's own tab or key
-- opened it, or a link did.
Blocked.openerBefore, Blocked.openerAfter = 1.5, 0.5

local function SpellText(spellID)
	local name = Try(function() return C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID) end)
	return tostring(spellID) .. (Plain(name) and (" " .. name) or "")
end

function Blocked:PlayerCast(spellID)
	if not spellID then return end
	local now = Now()
	self.lastCastAt, self.lastCastID = now, spellID -- two fields: this runs for every cast, no table each time
	-- the cast can also arrive just after the session's own event
	if self.sessionAt and not self.opener and now - self.sessionAt <= self.openerAfter then
		self.opener, self.openerID = SpellText(spellID), spellID
		CP:Fire("SESSION_OPENER") -- the recipe list may have been drawn already (ProfitList.lua)
	end
end

-- Every TRADE_SKILL_SHOW starts a session of its own, also one that follows another without a close between
-- them (another profession chosen inside the window). Up to 0.6.1 such a session kept the spell of the one
-- before it, so a record could name a spell that had nothing to do with the window it was about ("cast as it
-- opened: Engineering" on an Alchemy window).
function Blocked:SessionOpened()
	local now = Now()
	if self.lastCastAt and now - self.lastCastAt <= self.openerBefore then
		self.opener, self.openerID = SpellText(self.lastCastID), self.lastCastID
	else
		self.opener, self.openerID = nil, nil -- no cast before it; one that is still to come sets it (PlayerCast)
	end
	self.sessionAt = now
end
CP:RegisterEvent("TRADE_SKILL_SHOW", function() Blocked:SessionOpened() end)
CP:RegisterEvent("TRADE_SKILL_CLOSE", function() Blocked.sessionAt = nil end)

-- the player's own casts only: a frame of its own, the shared one listens for every unit
local castFrame = Try(function() return CreateFrame("Frame") end)
if castFrame and Try(function() castFrame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player") return true end) then
	castFrame:SetScript("OnEvent", function(_, _, _, _, spellID) Blocked:PlayerCast(spellID) end)
end

local TRAIL_EVENTS = {
	"TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGING",
	"TRADE_SKILL_DATA_SOURCE_CHANGED", "NEW_RECIPE_LEARNED", "OPEN_RECIPE_RESPONSE", "SKILL_LINES_CHANGED",
	"SKILL_LINE_SPECS_UNLOCKED", "UPDATE_TRADESKILL_CAST_STOPPED", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE",
	"TRAINER_SHOW", "TRAINER_CLOSED", "LOADING_SCREEN_ENABLED", "PLAYER_REGEN_DISABLED",
}
for _, event in ipairs(TRAIL_EVENTS) do
	CP:RegisterEvent(event, function(_, ...)
		local args = {}
		local n = math.min(select("#", ...), 4)
		while n > 0 and select(n, ...) == nil do n = n - 1 end
		for i = 1, n do args[i] = tostring((select(i, ...))) end
		Blocked:Note(#args > 0 and (event .. " " .. table.concat(args, " ")) or event)
	end)
end

-- What hid the window.
--   request: the game ended the session while CraftProfit was inside a request to it. Exact: the recipe list
--            sets a flag for the length of the call (ProfitList.lua, Ask).
--   spell:   a spell or an action button was being used: a profession's own button closes its window,
--            another profession's switches it.
--   game:    the game ended the session for another reason.
--   ui:      the default UI hid the window: its close button, Escape, another window taking its place.
-- The last three are read from the whole call stack of the hide. The close button cannot be told by name (it
-- calls an unnamed function), so whatever did not come from the game ending the session is the UI's.
local function CloseCause(stack, asking)
	if asking then return "request" end
	stack = stack or ""
	if stack:find("UseAction", 1, true) or stack:find("SecureActionButton_OnClick", 1, true) or stack:find("CastSpell", 1, true) then
		return "spell"
	end
	if stack:find("OnTradeSkillClosed", 1, true) then return "game" end
	return "ui"
end
local CAUSE_TEXT = {
	request = "the game ended the session inside CraftProfit's request",
	spell = "closed by a spell or action button",
	game = "the game ended the profession session",
	ui = "hidden by the UI (close button, Escape or another window)",
	player = "closed by the player", other = "hidden by other code", -- records made by 0.5.19
}

function Blocked:Closed()
	local db = CP.db
	if not db then return end
	local stack, full = self:Stack() -- first: nothing below may add frames
	local now = Now()
	local rec = self:Context()
	rec.stack = stack
	rec.t, rec.at, rec.kind, rec.fn = time(), now, "closed", "profession window"
	rec.version = CP.version
	rec.build = Plain(Try(function() return (select(4, GetBuildInfo())) end))
	rec.client = Plain(Try(function() return (select(2, GetBuildInfo())) end))
	local list = CP.UI and CP.UI.ProfitList
	rec.cause = CloseCause(full or stack, list and list.asking)
	rec.opener = Plain(self.opener)
	if self.shownAt then rec.openFor = math.floor(now - self.shownAt) end
	local lines = {}
	for _, e in ipairs(self.trail) do
		if now - e[1] <= self.trailBefore then lines[#lines + 1] = string.format("-%.1fs %s%s", now - e[1], e[2], Times(e)) end
	end
	rec.trail = table.concat(lines, "\n")
	self.closingBase, self.closingAfter = rec.trail, {}
	local req = self.lastRequest
	if req and now - req[1] <= self.suspectGap then
		rec.request = string.format("%s %.1fs before", req[2], now - req[1])
		rec.session = Plain(req[3])
	end
	db.closes = db.closes or {}
	table.insert(db.closes, rec)
	while #db.closes > self.closeMax do table.remove(db.closes, 1) end
	self.closing = rec
	-- the game ended the session inside a request of ours: the recipe list shows the window again and the window
	-- opens its profession itself (ProfitList.lua, Reopen). Only a close after which the profession is not back
	-- goes to the author (ReportClose).
end

-- A close inside a request of ours after which the window did not come back: to the author, once. Returns
-- whether it was queued.
function Blocked:ReportClose(rec)
	if type(rec) ~= "table" or rec.cause ~= "request" then return false end
	if rec.queued == nil then rec.queued = CP.Net and CP.Net:QueueReport(rec) and true or false end
	return rec.queued
end

-- A fact for the author that is neither a block nor a close (the recipe list: a session that works where
-- another of the same profession was closed). Goes the way of a report; returns whether it was queued.
function Blocked:SendNote(text, session)
	local rec = { kind = "note", fn = "note", text = Plain(text), t = time(), version = CP.version, session = Plain(session), opener = Plain(self.opener) }
	rec.build = Plain(Try(function() return (select(4, GetBuildInfo())) end))
	rec.client = Plain(Try(function() return (select(2, GetBuildInfo())) end))
	return CP.Net and CP.Net:QueueReport(rec) and true or false
end

-- What the game said about the session at CraftProfit's last request, and the spell cast as the session opened.
function Blocked:CloseDetail(rec)
	local out = {}
	if type(rec.session) == "string" and rec.session ~= "" then out[#out + 1] = "session: " .. rec.session end
	if type(rec.opener) == "string" and rec.opener ~= "" then out[#out + 1] = "cast as it opened: " .. rec.opener end
	return out
end

function Blocked:CloseLine(rec)
	local parts = { string.format("%s profession window closed: %s", fmtDate and fmtDate("%Y-%m-%d %H:%M:%S", rec.t) or tostring(rec.t),
		CAUSE_TEXT[rec.cause] or tostring(rec.cause)) }
	parts[#parts + 1] = string.format("v%s interface %s%s", tostring(rec.version), tostring(rec.build), rec.client and (" build " .. tostring(rec.client)) or "")
	if rec.openFor then parts[#parts + 1] = "open " .. rec.openFor .. "s" end
	parts[#parts + 1] = rec.request and ("after CraftProfit " .. rec.request) or "no CraftProfit request just before"
	parts[#parts + 1] = rec.combat and "in combat" or "not in combat"
	if rec.list then parts[#parts + 1] = rec.list end
	return table.concat(parts, " | ")
end

function Blocked:CloseText()
	local list = CP.db and CP.db.closes or {}
	local out = {}
	for i = math.max(1, #list - 4), #list do
		out[#out + 1] = self:CloseLine(list[i])
		for _, line in ipairs(self:CloseDetail(list[i])) do out[#out + 1] = "  " .. line end
		if type(list[i].trail) == "string" and list[i].trail ~= "" then
			out[#out + 1] = "  events:"
			for line in list[i].trail:gmatch("[^\n]+") do out[#out + 1] = "    " .. line end
		end
		if type(list[i].stack) == "string" and list[i].stack ~= "" then
			out[#out + 1] = "  hidden by:"
			for line in list[i].stack:gmatch("[^\n]+") do out[#out + 1] = "    " .. line end
		end
	end
	return table.concat(out, "\n")
end

function Blocked:HookProfessions()
	local f = ProfessionsFrame
	if self.professionsHooked or not (f and type(f.HookScript) == "function") then return end
	self.professionsHooked = true
	f:HookScript("OnShow", function() Blocked.shownAt = Now() end)
	-- still shown itself: only the whole UI was hidden (Alt+Z, a cinematic), the window is not closed
	f:HookScript("OnHide", function(frame) if not Try(function() return frame:IsShown() end) then Blocked:Closed() end end)
	if Try(function() return f:IsShown() end) then self.shownAt = Now() end
end
CP:RegisterEvent("ADDON_LOADED", function(_, name) if name == "Blizzard_Professions" then Blocked:HookProfessions() end end)
CP:RegisterEvent("PLAYER_LOGIN", function() Blocked:HookProfessions() end)

function Blocked:Line(rec)
	if rec.kind == "closed" then return self:CloseLine(rec) end
	if rec.kind == "note" then
		return string.format("%s %s | v%s interface %s%s", fmtDate and fmtDate("%Y-%m-%d %H:%M:%S", rec.t) or tostring(rec.t), tostring(rec.text),
			tostring(rec.version), tostring(rec.build), rec.client and (" build " .. tostring(rec.client)) or "")
	end
	local parts = { string.format("%s %s %s", fmtDate and fmtDate("%Y-%m-%d %H:%M:%S", rec.t) or tostring(rec.t), tostring(rec.fn), tostring(rec.kind)) }
	parts[#parts + 1] = string.format("v%s interface %s", tostring(rec.version), tostring(rec.build))
	parts[#parts + 1] = rec.combat and "in combat" or "not in combat"
	if rec.owner then
		local what = rec.item and ("item " .. tostring(rec.item)) or (rec.action and ("action: " .. tostring(rec.action))) or "not an item"
		parts[#parts + 1] = "tooltip on " .. tostring(rec.owner) .. " (" .. what .. ")"
	else
		parts[#parts + 1] = "no tooltip"
	end
	parts[#parts + 1] = rec.shiftAgo and ("Shift re-draw " .. rec.shiftAgo .. "s before") or "no Shift re-draw this session"
	parts[#parts + 1] = "open: " .. (rec.open or "nothing")
	if rec.seen then parts[#parts + 1] = "opened this session: " .. rec.seen end
	if rec.list then parts[#parts + 1] = rec.list end
	return table.concat(parts, " | ")
end

-- The records as plain text for a bug report: the newest 10, each followed by its call stack.
function Blocked:Text()
	local list = CP.db and CP.db.blocked or {}
	local out = {}
	for i = math.max(1, #list - 9), #list do
		out[#out + 1] = self:Line(list[i])
		if type(list[i].stack) == "string" then
			for line in list[i].stack:gmatch("[^\n]+") do out[#out + 1] = "    " .. line end
		end
		if type(list[i].taint) == "string" then
			for line in list[i].taint:gmatch("[^\n]+") do out[#out + 1] = "    " .. line end
		end
	end
	return table.concat(out, "\n")
end

-- optional widget methods: not every client (or the test harness) has all of them
local function Call(obj, method, ...)
	if obj and type(obj[method]) == "function" then return pcall(obj[method], obj, ...) end
end

-- A window with the records as selectable text, so they can be copied instead of typed off the chat.
function Blocked:ShowCopy(text)
	local f = self.copyFrame
	if not f then
		f = CreateFrame("Frame", "CraftProfitBlockedCopy", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
		f:SetSize(640, 360)
		f:SetPoint("CENTER")
		Call(f, "SetFrameStrata", "DIALOG")
		Call(f, "SetBackdrop", { bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
		Call(f, "SetBackdropColor", 0, 0, 0, 0.95)
		f:EnableMouse(true)
		Call(f, "SetMovable", true)
		Call(f, "RegisterForDrag", "LeftButton")
		f:SetScript("OnDragStart", function(self) Call(self, "StartMoving") end)
		f:SetScript("OnDragStop", function(self) Call(self, "StopMovingOrSizing") end)

		local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		title:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -12)
		title:SetText("CraftProfit: blocked actions")
		local hint = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		hint:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -30)
		hint:SetText("Press Ctrl+C to copy, then paste it into your report. Escape closes this window.")

		local ok, close = pcall(CreateFrame, "Button", nil, f, "UIPanelCloseButton")
		if ok and close then
			close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -2, -2)
			close:SetScript("OnClick", function() f:Hide() end)
		end

		-- the text scrolls when it is longer than the window
		local parent, scroll = f, nil
		local ok2, sf = pcall(CreateFrame, "ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
		if ok2 and sf and type(sf.SetScrollChild) == "function" then
			sf:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -50)
			sf:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -34, 14)
			parent, scroll = sf, sf
		end
		local edit = CreateFrame("EditBox", nil, parent)
		Call(edit, "SetMultiLine", true)
		Call(edit, "SetAutoFocus", false)
		Call(edit, "SetFontObject", ChatFontNormal or GameFontHighlightSmall)
		edit:SetWidth(590)
		if scroll then
			scroll:SetScrollChild(edit)
		else
			edit:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -50)
		end
		edit:SetScript("OnEscapePressed", function() f:Hide() end)
		-- read-only: typing puts the text back, still selected
		edit:SetScript("OnTextChanged", function(self, userInput)
			if userInput and f.text then
				self:SetText(f.text)
				Call(self, "HighlightText")
			end
		end)
		f.Edit = edit
		self.copyFrame = f
	end
	f.text = text
	f.Edit:SetText(text)
	f:Show()
	Call(f.Edit, "SetCursorPosition", 0)
	Call(f.Edit, "SetFocus")
	Call(f.Edit, "HighlightText")
end

-- /cf blocked taint: which fields of the default UI's windows the game currently counts as written by an
-- addon, and by which one. Reading such a field is what makes the game block a later protected action, so
-- this shows where a block comes from before it happens. Only reads; nothing is changed.
local TAINT_ROOTS = {
	{ "ProfessionsFrame", function() return ProfessionsFrame end },
	{ "ProfessionsFrame.CraftingPage", function() return ProfessionsFrame.CraftingPage end },
	{ "CraftingPage.SchematicForm", function() return ProfessionsFrame.CraftingPage.SchematicForm end },
	{ "SchematicForm.currentRecipeInfo", function() return ProfessionsFrame.CraftingPage.SchematicForm.currentRecipeInfo end },
	{ "SchematicForm.transaction", function() return ProfessionsFrame.CraftingPage.SchematicForm.transaction end },
	{ "CraftingPage.RecipeList", function() return ProfessionsFrame.CraftingPage.RecipeList end },
	{ "RecipeList.ScrollBox", function() return ProfessionsFrame.CraftingPage.RecipeList.ScrollBox end },
	{ "BankFrame", function() return BankFrame end },
	{ "BankFrame.BankPanel", function() return BankFrame.BankPanel end },
	{ "ContainerFrameCombinedBags", function() return ContainerFrameCombinedBags end },
	{ "MerchantFrame", function() return MerchantFrame end },
	{ "AuctionHouseFrame", function() return AuctionHouseFrame end },
	{ "ItemButtonUtil", function() return ItemButtonUtil end },
	{ "UIParent", function() return UIParent end },
}
local TAINT_DEPTH, TAINT_FIELDS, TAINT_LINES = 3, 60000, 300

-- maxLines: how many field lines to keep (default TAINT_LINES); the counts in the first line cover all of them
function Blocked:TaintReport(maxLines)
	maxLines = maxLines or TAINT_LINES
	local check = issecurevariable
	if type(check) ~= "function" then return nil, "this client has no issecurevariable()" end
	-- seen: per root, so each root is walked to its own depth; checked: a table's fields are reported once
	local seen, checked, found, counts, fields = {}, {}, {}, {}, 0
	local function Walk(tbl, path, depth)
		if seen[tbl] or fields > TAINT_FIELDS then return end
		seen[tbl] = true
		local keys = {}
		local ok = pcall(function() for k in pairs(tbl) do keys[#keys + 1] = k end end)
		if not ok then return end
		local first = not checked[tbl]
		checked[tbl] = true
		for _, k in ipairs(keys) do
			local ok2, secure, who = true, true, nil
			if first then
				fields = fields + 1
				ok2, secure, who = pcall(check, tbl, k)
			end
			if ok2 and not secure then
				who = Plain(who) or "?"
				counts[who] = (counts[who] or 0) + 1
				if #found < maxLines then found[#found + 1] = string.format("%s.%s  <- %s", path, tostring(k), who) end
			end
			if depth < TAINT_DEPTH then
				local ok3, v = pcall(rawget, tbl, k)
				if ok3 and type(v) == "table" and type(k) == "string" then Walk(v, path .. "." .. k, depth + 1) end
			end
		end
	end
	for _, root in ipairs(TAINT_ROOTS) do
		local tbl = Try(root[2])
		if type(tbl) == "table" then
			seen = {}
			Walk(tbl, root[1], 1)
		end
	end
	local who = {}
	for name, n in pairs(counts) do who[#who + 1] = string.format("%s %d", name, n) end
	table.sort(who)
	local head = string.format("%s v%s: %d fields checked, written by an addon: %s",
		fmtDate and fmtDate("%Y-%m-%d %H:%M:%S") or "", tostring(CP.version), fields, #who > 0 and table.concat(who, ", ") or "none")
	table.sort(found)
	return head .. (#found > 0 and ("\n" .. table.concat(found, "\n")) or "")
end

-- /cf blocked watch: repeats the check twice a second and says in chat the moment a field becomes
-- addon-written, with the windows open at that time. Off again with the same command or a reload.
function Blocked:Watch()
	if self.watch then
		self.watch:Cancel()
		self.watch = nil
		CP:Print("taint watch off.")
		-- everything it saw, in order, as text to copy
		if self.watchLog and #self.watchLog > 0 then
			pcall(self.ShowCopy, self, table.concat(self.watchLog, "\n\n"))
		end
		self.watchLog = nil
		return
	end
	if not (C_Timer and C_Timer.NewTicker) then CP:Print("taint watch not possible on this client.") return end
	local function Lines()
		local text = self:TaintReport()
		local set = {}
		if text then
			for line in text:gmatch("[^\n]+") do
				if line:find("  <- ", 1, true) then set[line] = true end
			end
		end
		return set
	end
	local known = Lines()
	self.watch = C_Timer.NewTicker(0.5, function()
		local ok, now = pcall(Lines)
		if not ok then return end
		-- a rebuild taints hundreds of fields at once: the first few (sorted) say what ran, the rest is a count
		local fresh = {}
		for line in pairs(now) do
			if not known[line] then
				known[line] = true
				fresh[#fresh + 1] = line
			end
		end
		if #fresh == 0 then return end
		table.sort(fresh)
		CP:Print("taint watch %s: %d new | open: %s", fmtDate and fmtDate("%H:%M:%S") or "", #fresh, self:Context().open or "nothing")
		for i = 1, math.min(#fresh, 12) do CP:Print("  %s", fresh[i]) end
		self.watchLog = self.watchLog or {}
		self.watchLog[#self.watchLog + 1] = string.format("%s: %d new | open: %s\n%s", fmtDate and fmtDate("%H:%M:%S") or "", #fresh,
			self:Context().open or "nothing", table.concat(fresh, "\n"))
	end)
	CP:Print("taint watch on: new addon-written fields are reported here as they appear. /cf blocked watch turns it off.")
end

-- For a record: which fields that are not CraftProfit's own the game counts as addon-written at that moment
-- (the cause of a block is among them), in a few lines. nil when the client cannot say or there are none.
local SUMMARY_LINES, SUMMARY_CHARS, SUMMARY_SCAN = 20, 1400, 5000

-- Fields the bag-button click reads on its way to UseContainerItem (and the profession form the bag buttons
-- look at): a non-secure value here is what blocks item use, so these come right after CraftProfit's own.
local CLICK_PATH = { "BankFrame", "ItemButtonUtil", "MerchantFrame", "ContainerFrameCombinedBags", "StackSplitFrame",
	"SchematicForm.currentRecipeInfo", "SchematicForm.transaction" }

local function Rank(path, who)
	if who == ADDON_NAME then return 0 end
	for _, p in ipairs(CLICK_PATH) do
		if path:sub(1, #p) == p then return 1 end
	end
	return 2
end

-- Global variables the game counts as written by CraftProfit, other than its own (CraftProfit*, SLASH_*).
-- Blizzard code that runs on behalf of an addon frame writes with that addon's taint, and a global read on
-- the way to a protected call blocks it; the field walk above never sees those. nil when there are none.
local GLOBAL_KEYS, GLOBAL_LIST = 200000, 12

-- Tooltip lines (GameTooltipTextLeft12 ...) are created by whoever adds the line first; Blizzard code does not
-- read them on the way to a protected call, so they are counted, not listed.
local function TooltipLine(k)
	return k:find("TooltipTextLeft%d+$") ~= nil or k:find("TooltipTextRight%d+$") ~= nil
end

function Blocked:GlobalTaint()
	local check = issecurevariable
	if type(check) ~= "function" then return nil end
	local names, n, lines = {}, 0, 0
	local ok = pcall(function()
		for k in pairs(_G) do
			n = n + 1
			if n > GLOBAL_KEYS then break end
			if type(k) == "string" and not k:find("^CraftProfit") and not k:find("^SLASH_CRAFTPROFIT") then
				local ok2, secure, who = pcall(check, k)
				if ok2 and not secure and who == ADDON_NAME then
					if TooltipLine(k) then lines = lines + 1 else names[#names + 1] = k end
				end
			end
		end
	end)
	if not ok or (#names == 0 and lines == 0) then return nil end
	table.sort(names)
	local more = #names - GLOBAL_LIST
	if more > 0 then for i = #names, GLOBAL_LIST + 1, -1 do names[i] = nil end end
	local out = table.concat(names, ", ") .. (more > 0 and string.format(" (and %d more)", more) or "")
	if lines > 0 then out = out .. (#names > 0 and "; " or "") .. string.format("%d tooltip lines", lines) end
	return out
end

-- The bag item buttons: a click on one reads its bagID on the way to UseContainerItem. Blizzard sets it when
-- the bags open; if they open while the game counts the running code as an addon's, the buttons keep an
-- addon-written bagID until a reload and using items from the bags is blocked. The field walk does not reach
-- the buttons (they sit in a numbered list), so they are checked here. nil when there are none.
local BAG_FRAMES = 13
local BAG_KEYS = { "bagID", "containerFrame" }

function Blocked:BagButtons()
	local check = issecurevariable
	if type(check) ~= "function" then return nil end
	local frames = { { "ContainerFrameCombinedBags", Try(function() return ContainerFrameCombinedBags end) } }
	for i = 1, BAG_FRAMES do frames[#frames + 1] = { "ContainerFrame" .. i, Try(function() return _G["ContainerFrame" .. i] end) } end
	local total, bad, where, who, lists = 0, 0, {}, {}, {}
	for _, fr in ipairs(frames) do
		local f = fr[2]
		if type(f) == "table" then
			local okList, secureList, byList = pcall(check, f, "Items")
			if okList and not secureList then lists[#lists + 1] = fr[1] .. ".Items <- " .. tostring(Plain(byList) or "?") end
			local items = Try(function() return rawget(f, "Items") end)
			if type(items) == "table" then
				for _, b in ipairs(items) do
					if type(b) == "table" then
						total = total + 1
						for _, key in ipairs(BAG_KEYS) do
							local ok, secure, by = pcall(check, b, key)
							if ok and not secure then
								bad = bad + 1
								where[fr[1]] = (where[fr[1]] or 0) + 1
								local tag = tostring(Plain(by) or "?") .. " " .. key
								who[tag] = (who[tag] or 0) + 1
								break
							end
						end
					end
				end
			end
		end
	end
	if total == 0 and #lists == 0 then return nil end
	if bad == 0 and #lists == 0 then return string.format("bag buttons: %d checked, none addon-written", total) end
	local function Join(t)
		local out = {}
		for k, v in pairs(t) do out[#out + 1] = string.format("%s %d", k, v) end
		table.sort(out)
		return table.concat(out, ", ")
	end
	local out = string.format("bag buttons: %d of %d addon-written", bad, total)
	if bad > 0 then out = out .. " (" .. Join(who) .. "; in " .. Join(where) .. ")" end
	if #lists > 0 then out = out .. "; " .. table.concat(lists, ", ") end
	return out
end

-- CraftProfit's own entries, one line per window part (AuctionHouseFrame.BuyDialog.* (8 fields)): the parts are
-- what matter, and a hundred single fields left no room for the rest of the report. A part with a single
-- field keeps its full line.
local function Grouped(entries)
	local groups, order, rest = {}, {}, {}
	for _, e in ipairs(entries) do
		if e.rank == 0 then
			local path = e.line:match("^(.-)  <%- ") or e.line
			local key = path:match("^([^.]+%.[^.]+)") or path
			if not groups[key] then
				groups[key] = { n = 0, first = e.line }
				order[#order + 1] = key
			end
			groups[key].n = groups[key].n + 1
		else
			rest[#rest + 1] = e
		end
	end
	local lines = {}
	for _, key in ipairs(order) do
		local g = groups[key]
		lines[#lines + 1] = g.n > 1 and string.format("%s.* (%d fields)  <- %s", key, g.n, ADDON_NAME) or g.first
	end
	return lines, rest
end

function Blocked:TaintSummary()
	local ok, text = pcall(self.TaintReport, self, SUMMARY_SCAN)
	if not ok or type(text) ~= "string" then return nil end
	local head = text:match("^[^\n]*") or ""
	local counts = head:match("written by an addon: (.*)$")
	local entries, owned = {}, {}
	for line in text:gmatch("[^\n]+") do
		local path, who = line:match("^(.-)  <%- (.*)$")
		-- cpPanel and other cp* / cs* fields are our own (and the companion addon's) widgets
		if path and not path:find("%.c[ps]%u") then
			-- a field another addon added (AuctionHouseFrame.AuctionatorConfigFrame) is its own frame: list
			-- the field once, not everything inside it. Lines are sorted, so a parent comes before its children.
			local parent = path:match("^(.*)%.[^.]+$")
			local inside = false
			while parent do
				if owned[parent] == who then inside = true break end
				parent = parent:match("^(.*)%.[^.]+$")
			end
			if not inside then
				owned[path] = who
				entries[#entries + 1] = { line = line, rank = Rank(path, who), i = #entries }
			end
		end
	end
	table.sort(entries, function(a, b)
		if a.rank ~= b.rank then return a.rank < b.rank end
		return a.i < b.i
	end)
	local lines, rest = Grouped(entries)
	local shown = 0
	for i = 1, #rest do
		if #lines >= SUMMARY_LINES then break end
		lines[#lines + 1] = rest[i].line
		shown = i
	end
	local globals = self:GlobalTaint()
	local bags = self:BagButtons()
	if #lines == 0 and not globals and not bags then return nil end
	local out = "addon-written fields (" .. (counts or "none") .. "):" .. (#lines > 0 and ("\n" .. table.concat(lines, "\n")) or "")
	if globals then out = "globals written by CraftProfit: " .. globals .. "\n" .. out end
	if bags then out = bags .. "\n" .. out end
	if #rest > shown then out = out .. string.format("\n(and %d more)", #rest - shown) end
	if #out > SUMMARY_CHARS then out = out:sub(1, SUMMARY_CHARS) .. "..." end
	return out
end

function Blocked:Command(rest)
	local db = CP.db
	local list = db and db.blocked or {}
	if (rest or ""):lower() == "watch" then return self:Watch() end
	if (rest or ""):lower() == "taint" then
		local text, err = self:TaintReport()
		if not text then
			CP:Print("taint check not possible: %s", tostring(err))
			return
		end
		CP:Print("%s", (text:match("^[^\n]*")))
		local ok, err2 = pcall(self.ShowCopy, self, text)
		if not ok then CP:Debug("taint window failed: %s", tostring(err2)) end
		return
	end
	if (rest or ""):lower() == "clear" then
		if db then db.blocked, db.closes = nil, nil end
		if self.copyFrame then self.copyFrame:Hide() end
		CP:Print("blocked-action and window-close records cleared.")
		return
	end
	local closes = db and db.closes or {}
	if #closes > 0 then
		CP:Print("%d profession window close%s recorded (newest last):", #closes, #closes == 1 and "" or "s")
		for i = math.max(1, #closes - 4), #closes do CP:Print("  %s", self:CloseLine(closes[i])) end
	end
	if #list == 0 then
		CP:Print("no blocked actions recorded. When the game blocks an action and names CraftProfit, it is noted here.")
		if #closes > 0 then
			local ok, err = pcall(self.ShowCopy, self, self:CloseText())
			if not ok then CP:Debug("close copy window failed: %s", tostring(err)) end
		end
		return
	end
	CP:Print("%d blocked action%s recorded (newest last). /cf blocked clear empties the list.", #list, #list == 1 and "" or "s")
	for i = math.max(1, #list - 9), #list do CP:Print("  %s", self:Line(list[i])) end
	-- the newest record's call stack, one line per function
	local last = list[#list]
	if type(last.stack) == "string" and last.stack ~= "" then
		CP:Print("  what was running (newest):")
		for line in last.stack:gmatch("[^\n]+") do CP:Print("    %s", line) end
	end
	-- the same as text that can be copied; chat stays the fallback if the window cannot be built
	local text = self:Text()
	if #closes > 0 then text = text .. "\n\n" .. self:CloseText() end
	local ok, err = pcall(self.ShowCopy, self, text)
	if not ok then CP:Debug("blocked copy window failed: %s", tostring(err)) end
end

CP:RegisterEvent("ADDON_ACTION_BLOCKED", function(_, addon, fn) Blocked:Record("blocked", addon, fn) end)
CP:RegisterEvent("ADDON_ACTION_FORBIDDEN", function(_, addon, fn) Blocked:Record("forbidden", addon, fn) end)
