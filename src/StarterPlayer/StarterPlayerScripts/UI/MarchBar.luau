--!strict
--[[
	MarchBar — the bar along the bottom of the map while a destination is chosen for an army: the
	march and the voyage side by side, with their days, the fare and ships a voyage needs, and any
	enemy gate castle in the way. Both routes are previewed on the map. Nothing is ordered until the
	player presses March or Go by sea.

	It plans with the same shared MovementRules as the server, from the replicated data, so what it
	shows is what the order will do. The server still checks every order.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Content = require(ReplicatedStorage.Shared.Data.Content)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)
local ReplicaStore = require(script.Parent.Parent.Controllers.ReplicaStore)
local ArmyInfo = require(script.Parent.ArmyInfo)
local Format = require(script.Parent.Format)
local Theme = require(script.Parent.Theme)
local Tooltip = require(script.Parent.Tooltip)
local UI = require(script.Parent.UIComponents)

local Colors = Theme.Colors
local Fonts = Theme.Fonts

export type Options = {
	store: ReplicaStore.ReplicaStore,
	-- Where the army is drawn now (map units).
	armyPoint: (armyId: string) -> Vector2?,
	preview: (plans: { any }?) -> (),
	-- Sends an order and closes the choice.
	order: (command: string, payload: { [string]: any }) -> (),
	cancel: () -> (),
}

export type MarchBar = {
	show: (armyId: string, x: number, y: number) -> (),
	hide: () -> (),
	-- The army being sent, while the bar is up.
	armyId: () -> string?,
}

local MarchBar = {}

-- A point's castle, when the point is (all but) that castle.
function MarchBar.castleAt(x: number, y: number): string?
	for _, provinceId in Content.provinceIds do
		local cx, cy = MovementRules.castle(provinceId)
		if (cx - x) ^ 2 + (cy - y) ^ 2 < 3 ^ 2 then
			return provinceId
		end
	end
	return nil
end

local function whole(days: number): number
	return math.ceil(days - 1e-6)
end

function MarchBar.mount(parent: Instance, options: Options): MarchBar
	local store = options.store
	local root: Frame? = nil
	local shownArmy: string? = nil

	local function hide()
		if root then
			root:Destroy()
			root = nil
			options.preview(nil)
		end
		shownArmy = nil
	end

	local function show(armyId: string, x: number, y: number)
		hide()
		local army = store:army(armyId)
		local from = options.armyPoint(armyId)
		local campaign = store.campaign
		local provinces: { [string]: any } = campaign.provinces
		if not army or not from or not provinces then
			return
		end
		shownArmy = armyId
		local config = GameConfig.Military
		local realm = WarRules.realmOf(army.houseId)
		local wars = campaign.wars or {}
		local world: MovementRules.World = {
			gates = MovementRules.hostileGates(provinces, wars, realm),
			cameFrom = army.cameFrom,
		}

		local march = MovementRules.march(from.X, from.Y, x, y, army.units, world, config)
		local blocker = if march then nil else MovementRules.blockingGate(from.X, from.Y, x, y, army.units, world, config)

		local house = store:house(army.houseId)
		local military: { [string]: any } = house and house.military or {}
		local needed = MilitaryRules.shipsNeeded(army.troops, config)
		local free = math.max(0, (military.ships or 0) - (military.shipsInUse or 0))
		local island = MovementRules.onIsland(from.X, from.Y)
		local short = free < needed
		local fare = math.floor(army.troops / 1000 * config.FarePerThousand * 100 + 0.5) / 100
		local voyage: MovementRules.Plan? = nil
		local refusal: string? = nil
		if short and not island then
			refusal = `needs {needed} ships, you have {free}`
		elseif house and house.treasury < fare and not island then
			refusal = `costs {Format.gold(fare)} gold`
		else
			local seaWorld: MovementRules.World = {
				gates = world.gates,
				cameFrom = world.cameFrom,
				shortOfShips = short,
				friendly = function(provinceId: string): boolean
					local province = provinces[provinceId]
					return not WarRules.atWar(wars, realm, WarRules.controller(province))
				end,
			}
			voyage = MovementRules.voyage(from.X, from.Y, x, y, army.units, seaWorld, config)
			if not voyage then
				refusal = "no voyage there"
			end
		end

		local plans = {}
		if march then
			table.insert(plans, march)
		end
		if voyage then
			table.insert(plans, voyage)
		end
		options.preview(plans)

		-- A TextButton, so that presses on the bar do not reach the map beneath.
		local bar = UI.create("TextButton", {
			Name = "MarchBar",
			Text = "",
			AutoButtonColor = false,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -8),
			Size = UDim2.fromScale(0.96, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = Colors.Chrome,
			ZIndex = 20,
			Parent = parent,
		})
		UI.create("UISizeConstraint", { MaxSize = Vector2.new(760, math.huge), Parent = bar })
		UI.corner(bar, 6)
		UI.stroke(bar, Colors.Gold, 1.5)
		UI.padding(bar, 8, 12)
		UI.list(bar, "vertical", 6)
		root = bar :: any

		UI.label({
			text = `{ArmyInfo.placeName(from.X, from.Y)} to {ArmyInfo.placeName(x, y)}`,
			font = Fonts.Heading,
			size = Theme.TextSize.Large,
			color = Colors.TextOnDark,
			order = 1,
			parent = bar,
		})

		local function row(order: number): Frame
			local frame = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order, Parent = bar })
			local list = UI.list(frame, "horizontal", 14)
			list.Wraps = true
			return frame
		end
		local stats = row(2)
		local function stat(name: string, value: string, color: Color3, order: number)
			local cell = UI.create("Frame", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.XY, LayoutOrder = order, Parent = stats })
			UI.list(cell, "vertical", 0)
			UI.create("TextLabel", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.XY, Text = name, FontFace = Fonts.Body, TextSize = Theme.TextSize.Small, TextColor3 = Colors.MutedOnDark, LayoutOrder = 1, Parent = cell })
			UI.create("TextLabel", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.XY, Text = value, FontFace = Fonts.BodyBold, TextSize = Theme.TextSize.Body, TextColor3 = color, LayoutOrder = 2, Parent = cell })
		end

		local marchText = if march then `{whole(march.days[#march.days])} days, no gold` else if blocker then "blocked" else "no way overland"
		stat("On foot", marchText, Color3.fromRGB(255, 150, 136), 1)
		local seaText = "not possible"
		if voyage then
			local parts = voyage.parts :: any
			local pieces = { tostring(whole(parts.load)), tostring(whole(parts.sail)), tostring(whole(parts.unload)) }
			if whole(parts.march) > 0 then
				table.insert(pieces, tostring(whole(parts.march)))
			end
			seaText = `{whole(voyage.days[#voyage.days])} days ({table.concat(pieces, " + ")})`
		elseif refusal then
			seaText = refusal
		end
		stat(if voyage and (voyage.parts :: any).march > 0 then "By sea: load + sail + land + march" else "By sea: load + sail + land", seaText, Color3.fromRGB(150, 205, 255), 2)
		if voyage then
			stat(`Sea cost for {Format.troops(army.troops)} men`, if short then `{Format.gold(fare)} gold, fishing boats` else `{Format.gold(fare)} gold, {needed} ships`, Colors.GoldBright, 3)
		end
		if blocker then
			stat("In the way", Content.provinces[blocker].name, Colors.GoldBright, 4)
		end

		local buttons = row(3)
		local function button(text: string, variant: any, order: number, reason: string?, activated: () -> ())
			local made = UI.button({ text = text, variant = variant, size = UDim2.fromOffset(150, 36), order = order, parent = buttons, onActivated = activated })
			if reason then
				UI.setEnabled(made, false, reason)
			end
			return made
		end
		local marchReason = if march then nil
			elseif blocker then `{Content.provinces[blocker].name} stands in the way: take it first.`
			else "There is no way overland."
		button("March", "primary", 1, marchReason, function()
			local castle = MarchBar.castleAt(x, y)
			if castle then
				options.order(Protocol.Commands.MoveArmy, { armyId = armyId, provinceId = castle })
			else
				options.order(Protocol.Commands.MarchTo, { armyId = armyId, x = x, y = y })
			end
		end)
		local sea = button("Go by sea", "secondary", 2, if voyage then nil else refusal or "No voyage there.", function()
			options.order(Protocol.Commands.SailArmy, { armyId = armyId, x = x, y = y })
		end)
		if voyage then
			Tooltip.setText(sea, `March to a coast, load, sail and land. The fare is paid now and returned if you call it off before sailing.`)
		end
		button("Cancel", "ghost", 3, nil, options.cancel)
	end

	return {
		show = show,
		hide = hide,
		armyId = function()
			return shownArmy
		end,
	}
end

return MarchBar
