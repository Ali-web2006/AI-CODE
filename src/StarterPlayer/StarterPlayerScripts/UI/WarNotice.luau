--!strict
--[[
	WarNotice — a war declared on your realm, put in front of you: who declares it, why, which
	province they want and what the clock did. The server has already paused the game (or slowed it,
	with other players connected); this only tells the player.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CharacterRules = require(ReplicatedStorage.Shared.Rules.CharacterRules)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)
local DiplomacyPanel = require(script.Parent.DiplomacyPanel)
local Theme = require(script.Parent.Theme)
local UI = require(script.Parent.UIComponents)
local UIContext = require(script.Parent.UIContext)

local Colors = Theme.Colors
local Fonts = Theme.Fonts

local WarNotice = {}

-- Returns the function to call with each event; it shows declarations against the viewer's realm.
function WarNotice.mount(parent: Instance, ctx: UIContext.Context): (event: { [string]: any }) -> ()
	local store = ctx.store
	local shown: Instance? = nil

	local function close()
		if shown then
			shown:Destroy()
			shown = nil
		end
	end

	return function(event: { [string]: any })
		local myHouseId = store:myHouseId()
		local data = event.data or {}
		if event.kind ~= "WarDeclared" or not myHouseId or data.defenderHouseId ~= WarRules.realmOf(myHouseId) then
			return
		end
		local attackerId: string = data.attackerHouseId
		local goal: string = data.provinceId
		local attacker = Content.houses[attackerId]
		local view = store:house(attackerId)
		local ruler = view and store:character(view.rulerId)
		local province = Content.provinces[goal]
		local reason = DiplomacyPanel.baselineReason(store.campaign.bookmarkId, attackerId, data.defenderHouseId)
		local clock = store.campaign.clock
		close()

		local dimmer = UI.create("TextButton", {
			Name = "WarNotice",
			Text = "",
			AutoButtonColor = false,
			BackgroundColor3 = Colors.Ink,
			BackgroundTransparency = 0.45,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 60,
			Parent = parent,
		})
		shown = dimmer
		local card = UI.card({
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(0.92, 0),
			Parent = dimmer,
		})
		UI.create("UISizeConstraint", { MaxSize = Vector2.new(440, math.huge), Parent = card })
		UI.padding(card, 16)
		UI.list(card, "vertical", 8)

		local function line(text: string, order: number, font: Font?, color: Color3?, size: number?)
			UI.label({ text = text, wrap = true, order = order, font = font, color = color, size = size, parent = card })
		end
		line(`{attacker.name} declares war on you`, 1, Fonts.Heading, Colors.Burgundy, Theme.TextSize.Title)
		line(`Who: {if ruler then CharacterRules.displayName(ruler :: any) else "its lord"} of {attacker.name}.`, 2)
		line(`Why: {reason or "There is bad blood between your houses."}`, 3)
		line(`They want {province.name} ({province.holding.name}).`, 4, Fonts.BodyBold)
		if clock then
			local happened = if clock.paused then "The game is paused." elseif clock.speed == 1 then "The game has slowed to its slowest speed." else nil
			if happened then
				line(happened, 5, nil, Colors.InkMuted, Theme.TextSize.Small)
			end
		end

		local function button(text: string, variant: any, order: number, activated: () -> ())
			UI.button({ text = text, variant = variant, order = order, parent = card, onActivated = function()
				close()
				activated()
			end })
		end
		button("Show me", "primary", 6, function()
			ctx.showTab("map")
			ctx.selectProvince(goal, true)
		end)
		button("Peace terms", "secondary", 7, function()
			ctx.focusHouse(attackerId)
		end)
		button("Close", "ghost", 8, function() end)
	end
end

return WarNotice
