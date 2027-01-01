--!strict
--[[
	CharacterPage — a character's page, laid over whatever screen is open: their 3D figure, who they
	are, their skills and traits, and their family. A relative's name opens the relative's page.

	Everything shown is in the replica; the page only reads it. The skill grid and trait chips are
	shared with the Realm tab.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CharacterRules = require(ReplicatedStorage.Shared.Rules.CharacterRules)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local CharacterFigure = require(script.Parent.CharacterFigure)
local Format = require(script.Parent.Format)
local SigilView = require(script.Parent.SigilView)
local Theme = require(script.Parent.Theme)
local Tooltip = require(script.Parent.Tooltip)
local UI = require(script.Parent.UIComponents)

local Colors = Theme.Colors
local Fonts = Theme.Fonts

local SKILLS = {
	{ key = "diplomacy", short = "DIP", name = "Diplomacy", effect = "Improves the effect of envoys you send." },
	{ key = "martial", short = "MAR", name = "Martial", effect = "Leads armies; improves army strength." },
	{ key = "stewardship", short = "STE", name = "Stewardship", effect = "Raises all tax income by 1.5% per point." },
	{ key = "intrigue", short = "INT", name = "Intrigue", effect = "Will drive schemes (later phases)." },
	{ key = "learning", short = "LEA", name = "Learning", effect = "Will matter for faith and counsel (later phases)." },
	{ key = "prowess", short = "PRO", name = "Prowess", effect = "Personal combat skill (later phases)." },
}

export type CharacterPage = {
	open: (characterId: string) -> (),
	close: () -> (),
	isOpen: () -> boolean,
	update: (changes: any) -> (),
}

local CharacterPage = {}

local function traitTooltip(traitId: string): string
	local trait = Content.traits[traitId]
	if not trait then
		return traitId
	end
	local lines = { `<b>{trait.name}</b>`, Format.escape(trait.description) }
	local modifiers = trait.modifiers
	if modifiers then
		if modifiers.taxIncome then
			table.insert(lines, `Tax income {Format.percent(modifiers.taxIncome)}`)
		end
		if modifiers.courtUpkeep then
			table.insert(lines, `Court upkeep {Format.percent(modifiers.courtUpkeep)}`)
		end
		if modifiers.relationsGainSent then
			table.insert(lines, `Envoys sent: {Format.signed(modifiers.relationsGainSent, 0)} relations`)
		end
		if modifiers.relationsGainReceived then
			table.insert(lines, `Envoys received: {Format.signed(modifiers.relationsGainReceived, 0)} relations`)
		end
	end
	return table.concat(lines, "\n")
end

function CharacterPage.skillGrid(skills: { [string]: number }, order: number, parent: Instance)
	local grid = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = order, Parent = parent })
	UI.create("UIGridLayout", { CellSize = UDim2.new(1 / 6, -4, 1, 0), CellPadding = UDim2.fromOffset(4, 0), SortOrder = Enum.SortOrder.LayoutOrder, Parent = grid })
	for index, skill in SKILLS do
		local cell = UI.create("Frame", { Name = `Skill_{skill.key}`, BackgroundColor3 = Colors.ParchmentDeep, LayoutOrder = index, Parent = grid })
		UI.corner(cell, 4)
		local value = UI.label({ text = tostring(skills[skill.key]), font = Fonts.Heading, size = Theme.TextSize.Large, align = Enum.TextXAlignment.Center, parent = cell })
		value.Size = UDim2.new(1, 0, 0, 22)
		local caption = UI.label({ text = skill.short, size = 11, font = Fonts.BodyBold, color = Colors.InkMuted, align = Enum.TextXAlignment.Center, parent = cell })
		caption.Position = UDim2.fromOffset(0, 22)
		caption.Size = UDim2.new(1, 0, 0, 16)
		Tooltip.setText(cell, `<b>{skill.name} {skills[skill.key]}</b>\n{skill.effect}`)
	end
end

function CharacterPage.traitChips(traitIds: { string }, order: number, parent: Instance)
	local row = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order, Parent = parent })
	local layout = UI.list(row, "horizontal", 6)
	layout.Wraps = true
	for index, traitId in traitIds do
		local trait = Content.traits[traitId]
		local chip = UI.chip(trait and trait.name or traitId, Colors.Burgundy, Colors.TextOnDark, index, row)
		Tooltip.setText(chip, traitTooltip(traitId))
	end
end

function CharacterPage.mount(parent: GuiObject, ctx: any): CharacterPage
	local store = ctx.store
	local root = UI.create("TextButton", { -- a button always sinks clicks: nothing underneath is touched
		Name = "CharacterPage",
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.4,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 50,
		Parent = parent,
	})
	local card = UI.create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(1, -32, 1, -32),
		BackgroundColor3 = Colors.Parchment,
		Active = true,
		Parent = root,
	})
	UI.create("UISizeConstraint", { MaxSize = Vector2.new(880, 660), Parent = card })
	UI.corner(card)
	UI.stroke(card, Colors.Gold, 1.5)
	local stand = UI.create("Frame", {
		Position = UDim2.fromOffset(12, 12),
		Size = UDim2.new(0.38, -18, 1, -24),
		BackgroundColor3 = Colors.ParchmentDeep,
		Parent = card,
	})
	UI.corner(stand)
	local scroll = UI.scroll({ Position = UDim2.new(0.38, 6, 0, 52), Size = UDim2.new(0.62, -14, 1, -62), Parent = card })
	local content = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -10, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, Parent = scroll })
	UI.list(content, "vertical", 6)

	local current: string? = nil
	local open: (string) -> ()

	local function close()
		current = nil
		root.Visible = false
	end

	local close_ = UI.button({ text = "Close", size = UDim2.fromOffset(92, 32), parent = card, onActivated = close })
	close_.Position = UDim2.new(1, -104, 0, 10)

	local function clear(holder: GuiObject)
		for _, child in holder:GetChildren() do
			if not child:IsA("UIListLayout") and not child:IsA("UICorner") then
				child:Destroy()
			end
		end
	end

	local function render()
		local character = current and store:character(current)
		local clock = store.campaign.clock
		if not character or not clock then
			close()
			return
		end
		clear(stand)
		clear(content)
		local now = clock.date
		CharacterFigure.view(character, now, { Size = UDim2.fromScale(1, 1), Parent = stand })

		local order = 0
		local function next_(): number
			order += 1
			return order
		end
		local name = UI.label({ text = CharacterRules.displayName(character :: any), font = Fonts.Heading, size = Theme.TextSize.Title, wrap = true, order = next_(), parent = content })
		name.Name = "CharacterName"
		local epithet: string? = character.epithet
		if epithet then
			UI.label({ text = epithet, font = Fonts.SerifItalic, color = Colors.InkMuted, order = next_(), parent = content })
		end
		local age = CharacterRules.age(character :: any, now)
		UI.label({ text = if character.alive then `Age {age}` else `Died {character.deathDate.year} AC, aged {age}`, order = next_(), parent = content })

		local house = Content.houses[character.houseId]
		local row = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 42), LayoutOrder = next_(), Parent = content })
		SigilView.new(character.houseId, { size = UDim2.fromOffset(34, 41), detail = "low", parent = row })
		local houseName = UI.label({ text = house and house.name or "?", font = Fonts.BodyBold, parent = row })
		houseName.Position = UDim2.fromOffset(44, 10)
		houseName.Size = UDim2.new(1, -44, 0, 20)
		local culture, faith = Content.cultures[character.cultureId], Content.faiths[character.faithId]
		UI.label({
			text = `{culture and culture.name or "?"} · {faith and faith.name or "?"}{if character.bastard then " · natural child" else ""}`,
			size = Theme.TextSize.Small,
			color = Colors.InkMuted,
			order = next_(),
			parent = content,
		})

		UI.sectionHeader("Skills", next_(), content)
		CharacterPage.skillGrid(character.skills, next_(), content)
		if #character.traits > 0 then
			UI.sectionHeader("Traits", next_(), content)
			CharacterPage.traitChips(character.traits, next_(), content)
		end

		UI.sectionHeader("Family", next_(), content)
		local relatives = 0
		local linked: { [string]: boolean } = { [character.id] = true }
		local function link(relativeId: string?, relation: string)
			local relative = relativeId and store:character(relativeId)
			if not relative then
				return
			end
			relatives += 1
			linked[relative.id] = true
			local status = if relative.alive then `age {CharacterRules.age(relative :: any, now)}` else `died {relative.deathDate.year} AC`
			local button = UI.create("TextButton", {
				Name = `Relative_{relative.id}`,
				BackgroundTransparency = 1,
				AutoButtonColor = false,
				RichText = true,
				Text = `{Format.escape(CharacterRules.displayName(relative :: any))}  <font color="#6C5A42">· {relation} · {status}</font>`,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Colors.Burgundy,
				TextSize = Theme.TextSize.Body,
				FontFace = Fonts.BodySemibold,
				Size = UDim2.new(1, 0, 0, 24),
				LayoutOrder = next_(),
				Parent = content,
			})
			button.Activated:Connect(function()
				open(relative.id)
			end)
		end
		link(character.fatherId, "father")
		link(character.motherId, "mother")
		link(character.spouseId, "spouse")
		for _, child in CharacterRules.childrenOf(store.campaign.characters, character.id) do
			link(child.id, if child.bastard then "natural child" elseif child.sex == "male" then "son" else "daughter")
		end
		if relatives == 0 then
			UI.label({ text = "No close family.", color = Colors.InkMuted, order = next_(), parent = content })
		end

		-- The rest of the house (brothers, sisters, uncles), so that every page can be reached.
		local others: { string } = {}
		for id, other in store.campaign.characters do
			if other.houseId == character.houseId and not linked[id] then
				table.insert(others, id)
			end
		end
		table.sort(others)
		if house and #others > 0 then
			UI.sectionHeader(`Others of {house.name}`, next_(), content)
			for _, id in others do
				link(id, if store.campaign.characters[id].sex == "male" then "kinsman" else "kinswoman")
			end
		end
	end

	open = function(characterId: string)
		current = characterId
		root.Visible = true
		scroll.CanvasPosition = Vector2.zero
		render()
	end

	return {
		open = open,
		close = close,
		isOpen = function()
			return root.Visible
		end,
		update = function(changes)
			if current and (changes.full or changes.characters[current]) then
				render()
			end
		end,
	}
end

return CharacterPage
