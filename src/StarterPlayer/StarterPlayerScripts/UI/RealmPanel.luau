--!strict
--[[
	RealmPanel — the player's house: ruler, family, finances and holdings.

	The finance section shows the server's projected budget for the current month and the ledger of
	the months already settled, so the player can trace every change in the treasury.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CalendarDate = require(ReplicatedStorage.Shared.Util.CalendarDate)
local CharacterRules = require(ReplicatedStorage.Shared.Rules.CharacterRules)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local CharacterPage = require(script.Parent.CharacterPage)
local Format = require(script.Parent.Format)
local Theme = require(script.Parent.Theme)
local Tooltip = require(script.Parent.Tooltip)
local UI = require(script.Parent.UIComponents)
local UIContext = require(script.Parent.UIContext)

local Colors = Theme.Colors
local Fonts = Theme.Fonts

local RealmPanel = {}

function RealmPanel.mount(parent: Frame, ctx: UIContext.Context): UIContext.Panel
	local store = ctx.store
	local root = UI.scroll({ Name = "RealmPanel", Parent = parent, Visible = false })
	local content = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -8, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, Parent = root })
	UI.list(content, "vertical", 10)
	UI.padding(content, 2, 2)

	local function clear()
		for _, child in content:GetChildren() do
			if not child:IsA("UIListLayout") and not child:IsA("UIPadding") then
				child:Destroy()
			end
		end
	end

	local function characterLine(character: { [string]: any }, relationLabel: string, order: number, parentFrame: Instance)
		local clock = store.campaign.clock
		local age = if clock then CharacterRules.age(character :: any, clock.date) else 0
		local status = if character.alive then `age {age}` else `died {character.deathDate.year} AC, aged {age}`
		local link = UI.create("TextButton", {
			Name = `Relative_{character.id}`,
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			RichText = true,
			Text = `<b>{Format.escape(CharacterRules.displayName(character :: any))}</b> <font color="#6C5A42">· {relationLabel} · {status}</font>`,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Colors.Ink,
			TextTransparency = if character.alive then 0 else 0.35,
			TextSize = Theme.TextSize.Body,
			FontFace = Fonts.Body,
			Size = UDim2.new(1, 0, 0, Theme.TextSize.Body + 8),
			LayoutOrder = order,
			Parent = parentFrame,
		})
		link.Activated:Connect(function()
			ctx.showCharacter(character.id)
		end)
	end

	local function render()
		clear()
		local houseId = store:myHouseId()
		local house = houseId and store:house(houseId)
		if not houseId or not house then
			return
		end
		local definition = Content.houses[houseId]
		local ruler = store:character(house.rulerId)
		local clock = store.campaign.clock

		-- Header
		local header = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 64), LayoutOrder = 1, Parent = content })
		UI.shield(houseId, 50, header)
		local name = UI.label({ text = definition.name, size = Theme.TextSize.Title, font = Fonts.Heading, parent = header })
		name.Position = UDim2.fromOffset(62, 2)
		name.Size = UDim2.new(1, -62, 0, 30)
		local words = UI.label({ text = `"{definition.words}"`, font = Fonts.SerifItalic, size = Theme.TextSize.Small, color = Colors.InkMuted, parent = header })
		words.Position = UDim2.fromOffset(62, 32)
		words.Size = UDim2.new(1, -62, 0, 16)
		local seat = UI.label({ text = `Seat: {definition.seatName} · {if definition.tier == "great" then "Great House" else "Minor House"}`, size = Theme.TextSize.Small, color = Colors.InkMuted, parent = header })
		seat.Position = UDim2.fromOffset(62, 48)
		seat.Size = UDim2.new(1, -62, 0, 16)
		UI.label({ text = definition.description, wrap = true, size = Theme.TextSize.Small, color = Colors.Ink, order = 2, parent = content })

		-- Ruler
		if ruler and clock then
			UI.sectionHeader("Ruler", 3, content)
			local card = UI.card({ LayoutOrder = 4, Parent = content })
			UI.padding(card, 10)
			UI.list(card, "vertical", 6)
			local culture = Content.cultures[ruler.cultureId]
			local faith = Content.faiths[ruler.faithId]
			local epithet: string? = ruler.epithet
			UI.label({
				text = `<b>{Format.escape(CharacterRules.displayName(ruler :: any))}</b>{if epithet then ` <i>{Format.escape(epithet)}</i>` else ""}`,
				rich = true,
				font = Fonts.Serif,
				size = Theme.TextSize.Large,
				order = 1,
				parent = card,
			})
			UI.label({
				text = `Age {CharacterRules.age(ruler :: any, clock.date)} · {culture and culture.name or "?"} · {faith and faith.name or "?"}`,
				size = Theme.TextSize.Small,
				color = Colors.InkMuted,
				order = 2,
				parent = card,
			})
			CharacterPage.skillGrid(ruler.skills, 3, card)
			CharacterPage.traitChips(ruler.traits, 4, card)
			local view = UI.button({
				text = "Character page",
				variant = "ghost",
				size = UDim2.new(1, 0, 0, 30),
				order = 5,
				parent = card,
				onActivated = function()
					ctx.showCharacter(ruler.id)
				end,
			})
			view.Name = `Relative_{ruler.id}`

			-- Family
			UI.sectionHeader("Family", 5, content)
			local family = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 6, Parent = content })
			UI.list(family, "vertical", 2)
			local order = 0
			local function add(character: { [string]: any }?, relationLabel: string)
				if character then
					order += 1
					characterLine(character, relationLabel, order, family)
				end
			end
			add(ruler.fatherId and store:character(ruler.fatherId), "father")
			add(ruler.motherId and store:character(ruler.motherId), "mother")
			add(ruler.spouseId and store:character(ruler.spouseId), "spouse")
			local children = CharacterRules.childrenOf(store.campaign.characters or {}, ruler.id)
			for _, child in children do
				add(child, if child.bastard then "natural child" elseif child.sex == "male" then "son" else "daughter")
			end
			if order == 0 then
				UI.label({ text = "No close family.", color = Colors.InkMuted, order = 1, parent = family })
			end
		end

		-- Finances
		UI.sectionHeader("Finances", 7, content)
		local budget = house.budget
		local finances = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 8, Parent = content })
		UI.list(finances, "vertical", 2)
		UI.statRow("Treasury", `{Format.gold(house.treasury)} gold`, 1, finances, if house.treasury >= 0 then Colors.Ink else Colors.Negative)
		UI.statRow("Tax income (projected)", Format.signed(budget.taxIncome), 2, finances, Colors.Positive)
		UI.statRow("Court upkeep", `-{Format.gold(budget.courtUpkeep)}`, 3, finances, Colors.Negative)
		UI.statRow("Garrisons", `-{Format.gold(budget.garrisonUpkeep)}`, 4, finances, Colors.Negative)
		local armies = UI.statRow("Armies", `-{Format.gold(budget.armyUpkeep or 0)}`, 5, finances, Colors.Negative)
		Tooltip.setText(armies, "Upkeep of your raised armies for a whole month; each army is charged for the days it is in the field. See the Military tab.")
		UI.statRow("Administration", `-{Format.gold(budget.administration)}`, 6, finances, Colors.Negative)
		UI.statRow("Net per month", Format.signed(budget.net), 7, finances, if budget.net >= 0 then Colors.Positive else Colors.Negative)

		if #house.ledger > 0 then
			UI.sectionHeader("Settled months", 9, content)
			local ledger = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 10, Parent = content })
			UI.list(ledger, "vertical", 1)
			for index = #house.ledger, 1, -1 do
				local entry = house.ledger[index]
				UI.label({
					text = `{CalendarDate.formatMonthIndex(entry.monthIndex)}  <font color="#548C46">+{Format.gold(entry.income)}</font>  <font color="#B04034">-{Format.gold(entry.expenses)}</font>  = <b>{Format.signed(entry.net)}</b>  -> {Format.gold(entry.treasuryAfter)}`,
					rich = true,
					size = Theme.TextSize.Small,
					order = #house.ledger - index + 1,
					parent = ledger,
				})
			end
		end

		-- Holdings
		UI.sectionHeader("Holdings", 11, content)
		local holdings = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 12, Parent = content })
		UI.list(holdings, "vertical", 2)
		for index, provinceId in house.provinceIds do
			local view = store:province(provinceId)
			if view then
				local link = UI.create("TextButton", {
					BackgroundTransparency = 1,
					AutoButtonColor = false,
					RichText = true,
					Text = `{Content.provinces[provinceId].name}  <font color="#6C5A42">dev {view.development} · {Format.gold(view.income)}/month</font>`,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextColor3 = Colors.Burgundy,
					TextSize = Theme.TextSize.Body,
					FontFace = Fonts.BodySemibold,
					Size = UDim2.new(1, 0, 0, 22),
					LayoutOrder = index,
					Parent = holdings,
				})
				link.Activated:Connect(function()
					ctx.selectProvince(provinceId, true)
				end)
			end
		end
	end

	local visible = false
	local lastMonth = -1
	local panel: UIContext.Panel = {
		update = function(changes)
			if not visible then
				return
			end
			local houseId = store:myHouseId()
			local clock = store.campaign.clock
			local monthIndex = if clock then CalendarDate.monthIndex(clock.date) else -1
			local relevant = changes.full or changes.session or (houseId ~= nil and changes.houses[houseId] == true)
				or next(changes.provinces) ~= nil or monthIndex ~= lastMonth
			if relevant then
				lastMonth = monthIndex
				render()
			end
		end,
		setVisible = function(isVisible)
			visible = isVisible
			root.Visible = isVisible
			if isVisible then
				render()
			end
		end,
	}
	return panel
end

return RealmPanel
