--!strict
--[[
	LobbyScreen — the home screen, shown while the player leads no house.

	Opening screen: a host with a save is first shown their lord in his country, with Continue and
	New game.
	Map table: everyone else, and the host afterwards. The game's one map fills the screen
	(UIController moves it into `mapHost`), the ten crests lie along the bottom, and a panel shows
	the picked house, the save and the players. On a phone the panel is a sheet along the bottom.

	The server decides everything: SelectHouse, LoadCampaign and NewGame.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local CalendarDate = require(ReplicatedStorage.Shared.Util.CalendarDate)
local CharacterRules = require(ReplicatedStorage.Shared.Rules.CharacterRules)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local CampaignMenu = require(script.Parent.CampaignMenu)
local CharacterFigure = require(script.Parent.CharacterFigure)
local Format = require(script.Parent.Format)
local Landscape = require(script.Parent.Landscape)
local SigilView = require(script.Parent.SigilView)
local Theme = require(script.Parent.Theme)
local Tooltip = require(script.Parent.Tooltip)
local UI = require(script.Parent.UIComponents)
local UIContext = require(script.Parent.UIContext)

local Colors = Theme.Colors
local Fonts = Theme.Fonts
local Commands = Protocol.Commands

local PANEL_WIDTH = 372
local CREST_HEIGHT = 88
local SHEET_SHARE = 0.58 -- of the screen's height, on a phone
local DIFFICULTY = {
	easy = { text = "Easy", color = Colors.Positive },
	medium = { text = "Medium", color = Colors.Gold },
	hard = { text = "Hard", color = Colors.Negative },
}

export type Hooks = {
	picked: (houseId: string?) -> (), -- show this house on the map (nil: none)
	layout: (left: number, top: number, right: number, bottom: number) -> (), -- panels over the map
}

export type LobbyScreen = {
	update: (changes: any) -> (),
	setVisible: (visible: boolean) -> (),
	relayout: () -> (),
	coversMap: () -> boolean, -- the opening screen or a question lies over the whole map
	pickProvince: (provinceId: string?) -> (),
	mapHost: Frame,
}

local LobbyScreen = {}

local function houseStatus(store: any, houseId: string): (string, boolean)
	local player = store:playerForHouse(houseId)
	if player then
		return `Led by {player.name}`, false
	end
	for _, reserved in store.session.reservedHouseIds or {} do
		if reserved == houseId then
			return "Reserved for a returning player", false
		end
	end
	if not Content.houses[houseId].playable then
		return "Not playable", false
	end
	return "Available", true
end

local function clear(holder: Instance)
	for _, child in holder:GetChildren() do
		if not child:IsA("UIListLayout") and not child:IsA("UIPadding") and not child:IsA("UICorner") and not child:IsA("UIStroke") and not child:IsA("UIGradient") then
			child:Destroy()
		end
	end
end

local function box(name: string, parent: Instance, zIndex: number, props: { [string]: any }?): Frame
	local frame = UI.create("Frame", { Name = name, BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), ZIndex = zIndex }) :: Frame
	for key, value in props or {} do
		(frame :: any)[key] = value
	end
	frame.Parent = parent :: any
	return frame
end

function LobbyScreen.mount(parent: Frame, ctx: UIContext.Context, hooks: Hooks): LobbyScreen
	local store = ctx.store
	local root = box("Lobby", parent, 1, { BackgroundTransparency = 0, BackgroundColor3 = Colors.Backdrop, Visible = false })
	local mapHost = box("MapHost", root, 1)

	local title = box("Title", root, 3, { Position = UDim2.fromOffset(10, 8), Size = UDim2.fromOffset(270, 58), BackgroundTransparency = 0.2, BackgroundColor3 = Colors.Backdrop, Visible = false })
	UI.corner(title)
	local titleText = UI.label({ text = "Iron Throne", size = 28, font = Fonts.Title, color = Colors.GoldBright, align = Enum.TextXAlignment.Center, parent = title })
	titleText.Size = UDim2.new(1, 0, 0, 34)
	local subtitle = UI.label({ text = "", size = Theme.TextSize.Small, font = Fonts.SerifItalic, color = Colors.MutedOnDark, align = Enum.TextXAlignment.Center, parent = title })
	subtitle.Position = UDim2.fromOffset(0, 34)
	subtitle.Size = UDim2.new(1, 0, 0, 18)

	local crestRow = box("Crests", root, 4, { BackgroundTransparency = 0.15, BackgroundColor3 = Colors.Backdrop, Visible = false })
	UI.corner(crestRow)
	UI.list(crestRow, "horizontal", 4, Enum.HorizontalAlignment.Center)

	local panel = box("Panel", root, 5, { BackgroundTransparency = 0, BackgroundColor3 = Colors.Parchment, Active = true, Visible = false })
	UI.corner(panel)
	UI.stroke(panel, Colors.Gold, 1.5)
	local scroll = UI.scroll({ Name = "Details", Parent = panel })
	-- The padding is on the content: on the scrolling frame it would push the content past its edge.
	local content = box("Content", scroll, 1, { Size = UDim2.new(1, -8, 0, 0), AutomaticSize = Enum.AutomaticSize.Y })
	UI.padding(content, 12)
	UI.list(content, "vertical", 8)

	local opening = box("Opening", root, 8, { BackgroundTransparency = 0, BackgroundColor3 = Colors.Backdrop, Active = true, Visible = false })
	local sky = box("Sky", opening, 1, { BackgroundTransparency = 0, BackgroundColor3 = Color3.new(1, 1, 1) })
	local skyGradient = UI.create("UIGradient", { Rotation = 90, Parent = sky })
	local scene = UI.create("ViewportFrame", { Name = "Scene", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 2, Parent = opening })
	local front = box("Front", opening, 3)
	local function banner(text: string, y: UDim2, height: number, size: number, font: Font, color: Color3): TextLabel
		local label = UI.label({ text = text, size = size, font = font, color = color, align = Enum.TextXAlignment.Center, parent = front })
		label.Position = y
		label.Size = UDim2.new(1, 0, 0, height)
		label.TextStrokeColor3 = Colors.Ink
		label.TextStrokeTransparency = 0.4
		return label
	end
	banner("Iron Throne", UDim2.fromOffset(0, 10), 52, Theme.TextSize.Display, Fonts.Title, Colors.GoldBright)
	local lordName = banner("", UDim2.fromOffset(0, 62), 26, Theme.TextSize.Title, Fonts.Heading, Colors.TextOnDark)
	local savedLine = banner("", UDim2.new(0, 0, 1, -96), 20, Theme.TextSize.Small, Fonts.Body, Colors.TextOnDark)
	local buttons = box("Buttons", front, 1, { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -20), Size = UDim2.fromOffset(420, 48) })
	UI.list(buttons, "horizontal", 14, Enum.HorizontalAlignment.Center)
	local playersBox = box("Players", front, 1, { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 12, 1, -12), Size = UDim2.fromOffset(230, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 0.25, BackgroundColor3 = Colors.Backdrop })
	UI.corner(playersBox)
	UI.padding(playersBox, 8)
	UI.list(playersBox, "vertical", 2)

	local dialog = UI.create("TextButton", { Name = "Confirm", Text = "", AutoButtonColor = false, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 0.45, BackgroundColor3 = Color3.new(0, 0, 0), ZIndex = 12, Visible = false, Parent = root })
	local card = box("Card", dialog, 1, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(420, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 0, BackgroundColor3 = Colors.Parchment })
	UI.corner(card)
	UI.stroke(card, Colors.Gold, 1.5)
	UI.padding(card, 16)
	UI.list(card, "vertical", 10)

	local highlighted: string? = nil
	local stage: "unknown" | "asking" | "opening" | "table" = "unknown"
	local saveInfoText = "Checking for a saved campaign..."
	local saveInfoRequested = false
	local saveClaimed = false -- the running campaign already writes to that save
	local save: { [string]: any }? = nil -- the save's summary
	local confirmText: string? = nil
	local sceneKey: string? = nil
	local shownAs = "" -- what the last redraw showed (see shownKey)
	local visible = false
	local render: () -> ()

	local requestSaveInfo: () -> ()
	requestSaveInfo = function()
		local persistence = store.session.persistence
		if saveInfoRequested or not store.session.isHost or not (persistence and persistence.available) then
			return
		end
		saveInfoRequested = true
		ctx.run(Commands.GetSaveInfo, nil, "lobby-saveinfo", function(result)
			-- The Campaign menu reads the slot too: if it just did, ask again once allowed.
			if result.code == Protocol.ResultCodes.RateLimited then
				task.delay(GameConfig.Network.SaveInfoCooldownSeconds, function()
					saveInfoRequested = false
					if visible then
						requestSaveInfo()
					end
				end)
				return
			end
			local data = if result.ok then result.data else nil
			saveClaimed = data ~= nil and data.claimed == true
			save = if data and data.exists then data.summary else nil
			saveInfoText = CampaignMenu.describeSave(result)
			if data and not data.exists then
				saveInfoText = "No saved campaign yet."
			end
			if stage == "asking" then
				-- A save the running campaign does not yet write to is one to continue.
				stage = if save and not saveClaimed then "opening" else "table"
			end
			if visible then
				render()
			end
		end)
	end

	-- Everything the screen draws from the replica. A redraw rebuilds the crests and the figure,
	-- which are 3D views and would flicker, so updates redraw only when this changes.
	local function shownKey(): string
		local session = store.session
		local clock = store.campaign.clock
		local parts = { tostring(session.isHost), tostring(clock and clock.date.year) }
		for _, player in session.players or {} do
			table.insert(parts, `{player.userId}:{player.name}:{player.houseId or ""}:{tostring(player.isHost)}`)
		end
		for _, houseId in session.reservedHouseIds or {} do
			table.insert(parts, houseId)
		end
		local view = highlighted and store:house(highlighted)
		if view then
			table.insert(parts, `{view.rulerId}|{view.treasury}|{view.budget.net}|{view.military.total}|{table.concat(view.provinceIds, ",")}`)
		end
		return table.concat(parts, ";")
	end

	local function showSubtitle()
		local bookmark = store.campaign.bookmarkId and Content.getBookmark(store.campaign.bookmarkId)
		local clock = store.campaign.clock
		subtitle.Text = if bookmark and clock then `{bookmark.name} · {CalendarDate.format(clock.date)}` else ""
	end

	local function pick(houseId: string?)
		local newlyPicked = houseId ~= nil and houseId ~= highlighted
		highlighted = houseId
		render()
		hooks.picked(houseId)
		if newlyPicked and ctx.isPhone() then
			local resting = panel.Position
			panel.Position = UDim2.fromScale(0, 1)
			TweenService:Create(panel, TweenInfo.new(0.2), { Position = resting }):Play()
		end
	end

	local function startNewGame(confirmed: boolean)
		ctx.run(Commands.NewGame, { confirm = confirmed }, "lobby-newgame", function(result)
			confirmText = if result.code == Protocol.ResultCodes.ConfirmRequired then result.message else nil
			if result.ok then
				stage = "table"
				saveClaimed = false -- the new campaign has no claim on the save
				pick(nil)
			else
				render()
			end
		end)
	end

	local function continueSave()
		ctx.run(Commands.LoadCampaign, nil, "lobby-load", function(result)
			if result.ok then
				stage = "table"
				render()
			end
		end)
	end

	local function playerLines(holder: Instance, order: number, color: Color3)
		for index, player in store.session.players or {} do
			local house = player.houseId and Content.houses[player.houseId]
			UI.label({
				text = `{player.name}{if player.isHost then " (host)" else ""} · {if house then house.name else "choosing a house"}`,
				size = Theme.TextSize.Small,
				color = color,
				order = order + index,
				parent = holder,
			})
		end
	end

	-- The opening screen's picture: the lord the save's house is led by, in his country.
	local function showLord()
		local summary = save
		local houseId = summary and summary.hostHouseId
		local key = houseId or ""
		local house = houseId and Content.houses[houseId]
		local bookmark = summary and Content.getBookmark(summary.bookmarkId)
		-- shortcut: rulers never change yet; put the lord's id in the summary when succession arrives.
		local rulerId = houseId and bookmark and bookmark.houses[houseId] and bookmark.houses[houseId].rulerId
		local lord = rulerId and store:character(rulerId)
		lordName.Text = if lord and house then `{CharacterRules.displayName(lord :: any)} · {house.name}` else ""
		if sceneKey == key then
			return
		end
		sceneKey = key
		clear(scene)
		local regionId = if house then house.regionId else "crownlands"
		skyGradient.Color = Landscape.sky(regionId)
		CharacterFigure.stage(scene, Vector3.new(0, 3.0, -13), Vector3.new(0, 2.35, 0), 36) -- clear of the text below
		Landscape.model(regionId).Parent = scene
		if lord and summary then
			local built, figure = pcall(CharacterFigure.model, lord, summary.date)
			if built then
				figure.Parent = scene
			else
				warn(`[IronThrone][UI] figure of '{lord.id}' could not be built: {figure}`)
				SigilView.new(houseId :: string, { size = UDim2.fromOffset(160, 192), anchorPoint = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.55), parent = scene.Parent, zIndex = 3, name = "Crest" })
			end
		end
	end

	local function renderOpening()
		showLord()
		local offering = stage == "opening"
		savedLine.Text = if offering then saveInfoText else "Looking for your saved campaign..."
		clear(buttons)
		if offering then
			UI.button({ text = "Continue", variant = "primary", size = UDim2.fromOffset(190, 48), textSize = Theme.TextSize.Large, order = 1, parent = buttons, onActivated = continueSave })
			UI.button({
				text = "New game",
				variant = "secondary",
				size = UDim2.fromOffset(190, 48),
				textSize = Theme.TextSize.Large,
				order = 2,
				parent = buttons,
				onActivated = function()
					startNewGame(false)
				end,
			})
		else
			-- Storage can be slow: the map table is there meanwhile.
			UI.button({
				text = "Go to the map",
				variant = "chrome",
				size = UDim2.fromOffset(190, 40),
				parent = buttons,
				onActivated = function()
					stage = "table"
					render()
				end,
			})
		end
		clear(playersBox)
		UI.label({ text = "Players in this realm", font = Fonts.BodyBold, size = Theme.TextSize.Small, color = Colors.Gold, order = 1, parent = playersBox })
		playerLines(playersBox, 1, Colors.TextOnDark)
	end

	local function renderCrests()
		clear(crestRow)
		local phone = ctx.isPhone()
		local ordered = table.clone(Content.houseIds)
		table.sort(ordered, function(a, b)
			local first, second = Content.houses[a], Content.houses[b]
			if first.tier ~= second.tier then
				return first.tier == "great"
			end
			return first.name < second.name
		end)
		for index, houseId in ordered do
			local house = Content.houses[houseId]
			local player = store:playerForHouse(houseId)
			local button = UI.create("TextButton", {
				Name = `Crest_{houseId}`,
				AutoButtonColor = false,
				Text = "",
				BackgroundColor3 = if houseId == highlighted then Colors.ParchmentDeep else Colors.Chrome,
				Size = UDim2.new(0, if phone then 62 else 74, 1, -8),
				LayoutOrder = index,
				Parent = crestRow,
			})
			UI.corner(button, 5)
			UI.stroke(button, if houseId == highlighted then Colors.GoldBright else Colors.ChromeBorder, if houseId == highlighted then 2 else 1)
			SigilView.new(houseId, { size = UDim2.fromOffset(36, 43), detail = "low", anchorPoint = Vector2.new(0.5, 0), position = UDim2.new(0.5, 0, 0, 3), parent = button })
			local name = UI.label({ text = house.surname, size = 12, font = Fonts.BodyBold, color = if houseId == highlighted then Colors.Ink else Colors.TextOnDark, align = Enum.TextXAlignment.Center, parent = button })
			name.Position = UDim2.fromOffset(0, 48)
			name.Size = UDim2.new(1, 0, 0, 16)
			if player then
				local taken = UI.label({ text = player.name, size = 11, color = Colors.Gold, align = Enum.TextXAlignment.Center, parent = button })
				taken.Position = UDim2.fromOffset(0, 63)
				taken.Size = UDim2.new(1, 0, 0, 14)
				taken.TextTruncate = Enum.TextTruncate.AtEnd
			end
			Tooltip.setText(button, `{house.name}{if player then ` — led by {player.name}` else ""}`)
			button.Activated:Connect(function()
				pick(houseId)
			end)
		end
	end

	local function link(character: any, relation: string, order: number, parentFrame: Instance)
		local button = UI.create("TextButton", {
			Name = `Relative_{character.id}`,
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			RichText = true,
			Text = `{Format.escape(CharacterRules.displayName(character))}  <font color="#6C5A42">· {relation}{if character.alive then "" else " · dead"}</font>`,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Colors.Burgundy,
			TextSize = Theme.TextSize.Body,
			FontFace = Fonts.BodySemibold,
			Size = UDim2.new(1, 0, 0, 22),
			LayoutOrder = order,
			Parent = parentFrame,
		})
		button.Activated:Connect(function()
			ctx.showCharacter(character.id)
		end)
	end

	local function renderHouse(houseId: string)
		local house = Content.houses[houseId]
		local view = store:house(houseId)
		local clock = store.campaign.clock
		local header = box("Header", content, 1, { Size = UDim2.new(1, 0, 0, 56), LayoutOrder = 1 })
		SigilView.new(houseId, { size = UDim2.fromOffset(46, 55), parent = header })
		local name = UI.label({ text = house.name, font = Fonts.Heading, size = Theme.TextSize.Title, parent = header })
		name.Position = UDim2.fromOffset(56, 4)
		name.Size = UDim2.new(1, -56, 0, 28)
		local words = UI.label({ text = `"{house.words}"`, font = Fonts.SerifItalic, size = Theme.TextSize.Small, color = Colors.InkMuted, parent = header })
		words.Position = UDim2.fromOffset(56, 32)
		words.Size = UDim2.new(1, -56, 0, 18)
		local difficulty = DIFFICULTY[house.difficulty]
		UI.chip(difficulty.text, difficulty.color, Colors.TextOnDark, 2, content)
		UI.label({ text = house.description, wrap = true, size = Theme.TextSize.Small, order = 3, parent = content })
		if not view or not clock then
			return
		end
		local ruler = store:character(view.rulerId)
		if ruler then
			local stand = box("Stand", content, 1, { Size = UDim2.new(1, 0, 0, 200), LayoutOrder = 4, BackgroundTransparency = 0, BackgroundColor3 = Colors.ParchmentDeep })
			UI.corner(stand)
			CharacterFigure.view(ruler, clock.date, { Size = UDim2.fromScale(1, 1), Parent = stand })
			UI.label({ text = `{CharacterRules.displayName(ruler :: any)}, {CharacterRules.age(ruler :: any, clock.date)}`, font = Fonts.Heading, size = Theme.TextSize.Large, align = Enum.TextXAlignment.Center, order = 5, parent = content })
			UI.button({
				text = "Character page",
				variant = "ghost",
				size = UDim2.new(1, 0, 0, 30),
				order = 6,
				parent = content,
				onActivated = function()
					ctx.showCharacter(ruler.id)
				end,
			})
		end
		local stats = box("Stats", content, 1, { Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 7 })
		UI.list(stats, "vertical", 1)
		UI.statRow("Gold", Format.gold(view.treasury), 1, stats)
		UI.statRow("Income", `{Format.signed(view.budget.net)} a month`, 2, stats)
		UI.statRow("Men", Format.troops(view.military.total), 3, stats)
		UI.statRow("Lands", tostring(#view.provinceIds), 4, stats)
		local lands = {}
		for _, provinceId in view.provinceIds do
			table.insert(lands, Content.provinces[provinceId].name)
		end
		UI.label({ text = table.concat(lands, ", "), wrap = true, size = Theme.TextSize.Small, color = Colors.InkMuted, order = 8, parent = content })

		if ruler then
			UI.sectionHeader("Family", 9, content)
			local family = box("Family", content, 1, { Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 10 })
			UI.list(family, "vertical", 1)
			local count = 0
			local function add(character: any, relation: string)
				if character then
					count += 1
					link(character, relation, count, family)
				end
			end
			add(ruler.spouseId and store:character(ruler.spouseId), "spouse")
			for _, child in CharacterRules.childrenOf(store.campaign.characters or {}, ruler.id) do
				add(child, if child.bastard then "natural child" elseif child.sex == "male" then "son" else "daughter")
			end
			if count == 0 then
				UI.label({ text = "No spouse or children.", size = Theme.TextSize.Small, color = Colors.InkMuted, order = 1, parent = family })
			end
		end
	end

	-- The save, for the host, and who is here.
	local function renderCampaign()
		local session = store.session
		if session.isHost then
			local persistence = session.persistence or {}
			local saveCard = UI.card({ Name = "Save", LayoutOrder = 20, Parent = content, BackgroundColor3 = Colors.ParchmentDeep })
			UI.padding(saveCard, 10)
			UI.list(saveCard, "vertical", 6)
			UI.label({ text = "Your campaign", font = Fonts.Heading, size = Theme.TextSize.Body, order = 1, parent = saveCard })
			UI.label({ text = CampaignMenu.storageDescription(session), wrap = true, size = Theme.TextSize.Small, color = Colors.InkMuted, order = 2, parent = saveCard })
			if persistence.available then
				UI.label({ text = saveInfoText, wrap = true, size = Theme.TextSize.Small, order = 3, parent = saveCard })
				local load = UI.button({ text = "Load saved campaign", variant = "secondary", order = 4, parent = saveCard, onActivated = continueSave })
				if save then
					UI.label({
						text = if saveClaimed
							then "Leading a house carries on the running campaign, which keeps saving to this slot."
							else "Starting a new campaign leaves that save untouched: autosave stays off until you load it or choose to replace it.",
						wrap = true,
						size = Theme.TextSize.Small,
						color = Colors.InkMuted,
						order = 5,
						parent = saveCard,
					})
				else
					UI.setEnabled(load, false, "There is no saved campaign to load.")
				end
			end
			local fresh = UI.button({
				text = "New game",
				variant = "secondary",
				order = 6,
				parent = saveCard,
				onActivated = function()
					startNewGame(false)
				end,
			})
			Tooltip.setText(fresh, "Starts again at 1 January 297 AC. Your save is left as it is.")
		end
		UI.sectionHeader("Players in this realm", 30, content)
		playerLines(content, 30, Colors.Ink)
	end

	local footer: TextButton = UI.button({
		text = "Lead this house",
		variant = "primary",
		size = UDim2.new(1, -24, 0, 42),
		parent = panel,
		onActivated = function()
			if highlighted then
				ctx.run(Commands.SelectHouse, { houseId = highlighted }, "select-house")
			end
		end,
	})
	footer.Position = UDim2.new(0, 12, 1, -50)

	local function renderPanel(crestSpace: number)
		local foot = if highlighted then 58 else 0
		scroll.Position = UDim2.fromOffset(0, crestSpace)
		scroll.Size = UDim2.new(1, 0, 1, -crestSpace - foot)
		clear(content)
		if highlighted then
			renderHouse(highlighted)
			local status, available = houseStatus(store, highlighted)
			UI.setEnabled(footer, available, status)
			if available then
				Tooltip.setText(footer, "The campaign starts paused. The host starts the clock.")
			else
				UI.label({ text = status, font = Fonts.BodyBold, color = Colors.Negative, order = 11, parent = content })
			end
		else
			UI.label({ text = "Choose your house", font = Fonts.Heading, size = Theme.TextSize.Title, order = 1, parent = content })
			UI.label({ text = "Click any land, or a crest, to see the house that holds it.", wrap = true, color = Colors.InkMuted, order = 2, parent = content })
		end
		footer.Visible = highlighted ~= nil
		renderCampaign()
	end

	-- Places the panel and crests: beside and under the map, or a sheet along the bottom of a phone.
	local function layout(): number
		if ctx.isPhone() then
			panel.Position = UDim2.fromScale(0, 1 - SHEET_SHARE)
			panel.Size = UDim2.fromScale(1, SHEET_SHARE)
			crestRow.Parent = panel
			crestRow.Position = UDim2.fromOffset(0, 0)
			crestRow.Size = UDim2.new(1, 0, 0, CREST_HEIGHT)
			hooks.layout(0, 0, 0, math.floor(ctx.screenSize().Y * SHEET_SHARE))
			return CREST_HEIGHT
		end
		panel.Position = UDim2.new(1, -PANEL_WIDTH - 8, 0, 8)
		panel.Size = UDim2.new(0, PANEL_WIDTH, 1, -16)
		crestRow.Parent = root
		crestRow.Position = UDim2.new(0, 8, 1, -CREST_HEIGHT - 8)
		crestRow.Size = UDim2.new(1, -PANEL_WIDTH - 24, 0, CREST_HEIGHT)
		hooks.layout(0, 0, PANEL_WIDTH + 16, CREST_HEIGHT + 16)
		return 0
	end

	render = function()
		if stage == "unknown" then
			local persistence = store.session.persistence
			stage = if store.session.isHost and persistence and persistence.available then "asking" else "table"
		end
		requestSaveInfo()
		shownAs = shownKey()
		local atTable = stage == "table"
		opening.Visible = not atTable
		title.Visible, crestRow.Visible, panel.Visible = atTable, atTable, atTable
		dialog.Visible = confirmText ~= nil
		clear(card)
		if confirmText then
			UI.label({ text = "Start a new game?", font = Fonts.Heading, size = Theme.TextSize.Title, order = 1, parent = card })
			UI.label({ text = confirmText, wrap = true, order = 2, parent = card })
			UI.button({
				text = "Start new game",
				variant = "danger",
				order = 3,
				parent = card,
				onActivated = function()
					startNewGame(true)
				end,
			})
			UI.button({
				text = "Cancel",
				variant = "secondary",
				order = 4,
				parent = card,
				onActivated = function()
					confirmText = nil
					render()
				end,
			})
		end
		if atTable then
			showSubtitle()
			local crestSpace = layout()
			renderCrests()
			renderPanel(crestSpace)
		else
			renderOpening()
		end
	end

	return {
		mapHost = mapHost,
		update = function(changes)
			if not visible then
				return
			end
			if changes.clock then
				showSubtitle()
			end
			if changes.full or shownKey() ~= shownAs then
				render()
			end
		end,
		setVisible = function(isVisible)
			visible = isVisible
			root.Visible = isVisible
			if isVisible then
				saveInfoRequested = false
				highlighted = nil
				confirmText = nil
				render()
			end
		end,
		relayout = function()
			if visible then
				render()
			end
		end,
		coversMap = function()
			return visible and (opening.Visible or dialog.Visible)
		end,
		pickProvince = function(provinceId: string?)
			if stage ~= "table" then
				return
			end
			local view = provinceId and store:province(provinceId)
			pick(view and view.ownerHouseId or nil)
		end,
	}
end

return LobbyScreen
