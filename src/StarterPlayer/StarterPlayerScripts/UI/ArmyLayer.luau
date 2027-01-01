--!strict
--[[
	ArmyLayer — armies on the world map: one flag per army and the road ahead of armies under way.
	MapController mounts it and owns the canvas, the view and the input; this module needs only the
	small Surface interface below, and draws on canvas layers of its own: Routes and Preview, with
	Armies above them (all above the map labels).

	Flags. A token is a TextButton named Army_<armyId> with a constant on-screen size: a banner in
	the house's map colour with a dark edge, the house crest (SigilView, low detail) and the troop
	count in large bold figures, flying from a pole whose foot stands on the army's point. Armies
	standing together stack upwards. The selected army has a gold edge and is drawn in front. A
	press on a token starts a map drag (and never selects the province underneath), a click selects
	the army, a right-click gives an order against that army (surface.commandArmy), and hovering
	shows the army's tooltip. Each token remembers the house it was drawn for: when a full snapshot
	or a session change gives its army id to an army of another house, the token is rebuilt, and
	tokens of armies that no longer exist go.

	Movement. The server replicates where an army stands and its trip; its point on a day is read
	off the trip (MovementRules.at). On every clock update a moving token tweens linearly to its
	point n days ahead over those n days' real duration, n = max(1, ceil(ReplicationInterval /
	SecondsPerDay[speed])). A paused clock, a new token and a full snapshot snap tokens into place.
	Targets are canvas scale positions (plus a pixel lift), so panning and zooming never disturb a
	tween.

	Routes. For every army of the player's house under way, and for the selected army, the road
	ahead is drawn from the army's point: a solid red arrow where it marches and a dashed blue line
	where it sails (Path2D, constant width on screen). A route is redrawn when the day, the trip or
	the zoom bucket changes. The preview of an order being chosen is drawn the same way.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Content = require(ReplicatedStorage.Shared.Data.Content)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local MapData = require(ReplicatedStorage.Shared.Data.World.MapData)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
local ReplicaStore = require(script.Parent.Parent.Controllers.ReplicaStore)
local ArmyInfo = require(script.Parent.ArmyInfo)
local Format = require(script.Parent.Format)
local MapConfig = require(script.Parent.MapConfig)
local SigilView = require(script.Parent.SigilView)
local Theme = require(script.Parent.Theme)
local Tooltip = require(script.Parent.Tooltip)
local UI = require(script.Parent.UIComponents)

local Colors = Theme.Colors
local Fonts = Theme.Fonts

export type Surface = {
	store: ReplicaStore.ReplicaStore,
	-- Creates a full-canvas layer frame (children are placed in canvas scale units).
	layer: (name: string, zIndex: number) -> Frame,
	-- Canvas scale position of a map point.
	scalePosition: (x: number, y: number) -> UDim2,
	-- A press that started on a token: may begin a map drag, never selects the land beneath.
	beginDrag: (input: InputObject, onLocation: boolean?) -> (),
	-- A right-click on a token: an order against that army.
	commandArmy: (armyId: string) -> (),
	-- The pointer entered (true) or left (false) a token, whose tooltip then wins over the map's.
	hover: (button: TextButton, inside: boolean) -> (),
	onSelectArmy: (armyId: string) -> (),
}

type Token = {
	houseId: string, -- the house whose banner and crest it shows
	button: TextButton,
	banner: Frame,
	edge: UIStroke,
	count: TextLabel,
	pole: Frame,
	target: UDim2?, -- the position last assigned or tweened to
}

type Route = {
	holder: Frame,
	key: string, -- the trip, day, zoom bucket and viewer it was drawn for
}

local ArmyLayer = {}

local MAP_WIDTH = MapData.width
local MAP_HEIGHT = MapData.height

-- Tokens (virtual pixels, constant on screen).
local TOKEN_WIDTH = 82
local TOKEN_HEIGHT = 30
local STACK_GAP = 3
local POLE_LENGTH = 16 -- the lowest banner flies this far above the army's point
local POLE_X = 4 -- the pole's place within the token
local COUNT_TEXT_SIZE = 19
local EDGE = Color3.fromRGB(28, 22, 18)
local EDGE_THICKNESS = 1.5
local SELECTED_THICKNESS = 2.5

-- Routes.
local DASH = 11 -- on-screen pixels of a sea dash and of the gap after it
local GAP = 7
local MAX_DASHES = 90
local BUCKETS_PER_DOUBLING = 4 -- zoom buckets: dashes stay within about 19% of their size
local CHEVRON_LENGTH = 12
local CHEVRON_HALF_WIDTH = 8
local MARCH_COLOR = Color3.fromRGB(214, 66, 52)
local SAIL_COLOR = Color3.fromRGB(124, 190, 255)

local surface: Surface
local armyLayer: Frame
local routeLayer: Frame
local previewLayer: Frame
local previewPlans: { any } = {}
local tokens: { [string]: Token } = {}
local routes: { [string]: Route } = {}
local selectedId: string? = nil
local zoomBucket = 0
local hoveredButton: TextButton? = nil
local wasPaused = true -- the clock's state at the last refresh

-- Geometry -----------------------------------------------------------------------------------------

local function length(v: Vector2): number
	return math.sqrt(v.X * v.X + v.Y * v.Y)
end

-- The army's map point on `day`.
local function pointAt(army: { [string]: any }, day: number?): Vector2
	local trip = army.trip
	if not trip or day == nil then
		return Vector2.new(army.x, army.y)
	end
	local x, y = MovementRules.at(trip, day - trip.depart)
	return Vector2.new(x, y)
end

-- Armies at about the same spot share a stack.
local function stackKey(point: Vector2): string
	return `{math.floor(point.X / 14)}:{math.floor(point.Y / 14)}`
end

local function sortedArmyIds(armies: { [string]: any }): { string }
	local ids = {}
	for armyId in armies do
		table.insert(ids, armyId)
	end
	table.sort(ids)
	return ids
end

local function houseColor(houseId: string): Color3
	local house = Content.houses[houseId]
	return if house then Theme.fromRGB(house.mapColor) else Colors.Disabled
end

-- Tokens -------------------------------------------------------------------------------------------

local function styleToken(token: Token, selected: boolean)
	token.edge.Color = if selected then Colors.GoldBright else EDGE
	token.edge.Thickness = if selected then SELECTED_THICKNESS else EDGE_THICKNESS
	token.button.ZIndex = if selected then 2 else 1
end

local function createToken(army: { [string]: any }): Token
	local armyId: string = army.id
	local color = houseColor(army.houseId)
	local textColor, halo = MapConfig.contrast(color)
	local button = UI.create("TextButton", {
		Name = `Army_{armyId}`,
		AnchorPoint = Vector2.new(0, 1),
		Size = UDim2.fromOffset(TOKEN_WIDTH, TOKEN_HEIGHT),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 1,
		Parent = armyLayer,
	})
	local banner = UI.create("Frame", {
		Name = "Banner",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Active = false,
		Parent = button,
	})
	UI.corner(banner, 4)
	local edge = UI.create("UIStroke", {
		Color = EDGE,
		Thickness = EDGE_THICKNESS,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Parent = banner,
	})
	SigilView.new(army.houseId, {
		name = "Crest",
		detail = "low",
		size = UDim2.fromOffset(20, 24),
		position = UDim2.fromOffset(4, 3),
		fallbackColor = color:Lerp(EDGE, 0.35),
		zIndex = 2,
		parent = banner,
	})
	local count = UI.create("TextLabel", {
		Name = "Count",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(26, 1),
		Size = UDim2.new(1, -30, 1, -2),
		FontFace = Fonts.BodyBold,
		TextScaled = true,
		TextSize = COUNT_TEXT_SIZE,
		TextColor3 = textColor,
		Text = Format.troops(army.troops),
		ZIndex = 3,
		Parent = banner,
	})
	UI.create("UITextSizeConstraint", { MaxTextSize = COUNT_TEXT_SIZE, MinTextSize = 10, Parent = count })
	UI.create("UIStroke", {
		Color = halo,
		Thickness = 1,
		Transparency = 0.35,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
		Parent = count,
	})
	-- The pole of the lowest flag of a stack, down to the army's point.
	local pole = UI.create("Frame", {
		Name = "Pole",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0, POLE_X, 1, -2),
		Size = UDim2.fromOffset(3, POLE_LENGTH + 2),
		BackgroundColor3 = EDGE,
		BorderSizePixel = 0,
		Active = false,
		Parent = button,
	})
	local foot = UI.create("Frame", {
		Name = "Foot",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 1),
		Size = UDim2.fromOffset(7, 7),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Active = false,
		Parent = pole,
	})
	UI.create("UICorner", { CornerRadius = UDim.new(1, 0), Parent = foot })
	UI.create("UIStroke", { Color = EDGE, Thickness = 1, Parent = foot })

	button.InputBegan:Connect(function(input)
		surface.beginDrag(input, true)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			surface.commandArmy(armyId)
		end
	end)
	button.MouseEnter:Connect(function()
		hoveredButton = button
		surface.hover(button, true)
	end)
	button.MouseLeave:Connect(function()
		if hoveredButton == button then
			hoveredButton = nil
		end
		surface.hover(button, false)
	end)
	button.Activated:Connect(function()
		surface.onSelectArmy(armyId)
	end)
	Tooltip.bind(button, function()
		local current = surface.store:army(armyId)
		return if current then ArmyInfo.tooltip(surface.store, current) else nil
	end)

	local token: Token = { houseId = army.houseId, button = button, banner = banner, edge = edge, count = count, pole = pole, target = nil }
	styleToken(token, armyId == selectedId)
	return token
end

local function destroyToken(armyId: string)
	local token = tokens[armyId]
	if not token then
		return
	end
	if hoveredButton == token.button then
		hoveredButton = nil
		surface.hover(token.button, false)
	end
	token.button:Destroy()
	tokens[armyId] = nil
end

-- Snaps a token into place, cancelling any tween still running on it (a new tween on the same
-- property replaces the old one), and assigns the position directly as well.
local function snap(token: Token, target: UDim2)
	TweenService:Create(token.button, TweenInfo.new(0), { Position = target }):Play()
	token.button.Position = target
	token.target = target
end

local function glide(token: Token, target: UDim2, seconds: number)
	TweenService:Create(token.button, TweenInfo.new(seconds, Enum.EasingStyle.Linear), { Position = target }):Play()
	token.target = target
end

--[[
	Places every token: snapped when `snapAll`, when the clock is paused or for a new token,
	otherwise tweened towards its point `ahead` days from now. Tokens whose target did not change
	are left alone.
]]
local function placeTokens(snapAll: boolean)
	local store = surface.store
	local armies: { [string]: any } = store.campaign.armies or {}
	local clock = store.campaign.clock
	local today: number? = if clock then clock.dayNumber else nil
	local paused = clock == nil or clock.paused == true or today == nil
	local secondsPerDay = GameConfig.Clock.SecondsPerDay[if clock then clock.speed else 1] or GameConfig.Clock.SecondsPerDay[1]
	local ahead = math.max(1, math.ceil(GameConfig.Network.ReplicationInterval / secondsPerDay))
	local stacks: { [string]: number } = {}
	for _, armyId in sortedArmyIds(armies) do
		local army = armies[armyId]
		local token = tokens[armyId]
		if token then
			local key = stackKey(pointAt(army, today))
			local index = stacks[key] or 0
			stacks[key] = index + 1
			local day = if paused or today == nil then today else today + ahead
			local point = pointAt(army, day)
			local target = UDim2.new(point.X / MAP_WIDTH, -POLE_X, point.Y / MAP_HEIGHT, -(POLE_LENGTH + index * (TOKEN_HEIGHT + STACK_GAP)))
			token.pole.Visible = index == 0
			if snapAll or token.target == nil then
				snap(token, target)
			elseif target ~= token.target then
				if paused then
					snap(token, target)
				else
					glide(token, target, ahead * secondsPerDay)
				end
			end
		end
	end
end

-- Routes -------------------------------------------------------------------------------------------

local function bucketZoom(): number
	return 2 ^ (zoomBucket / BUCKETS_PER_DOUBLING)
end

local function routeShown(army: { [string]: any }): boolean
	if not army.trip then
		return false
	end
	return army.id == selectedId or army.houseId == surface.store:myHouseId()
end

local function routeKey(army: { [string]: any }, today: number?): string
	local trip = army.trip
	return table.concat({
		tostring(trip.depart),
		tostring(#trip.days),
		tostring(trip.points[#trip.points - 1]),
		tostring(trip.points[#trip.points]),
		tostring(today),
		tostring(zoomBucket),
	}, "|")
end

local function at(point: Vector2, dx: number?, dy: number?): Path2DControlPoint
	return Path2DControlPoint.new(UDim2.new(point.X / MAP_WIDTH, dx or 0, point.Y / MAP_HEIGHT, dy or 0))
end

-- A line through points, dark-edged, as two Path2Ds (several when too long for one).
local function stroke(holder: Frame, points: { Path2DControlPoint }, color: Color3, thickness: number, name: string)
	for index, style in { { color = EDGE, thickness = thickness + 2.5, z = 1 }, { color = color, thickness = thickness, z = 2 } } do
		local first = Instance.new("Path2D")
		local limit = first:GetMaxControlPoints()
		local from = 1
		while from < #points do
			local to = if limit > 0 then math.min(#points, from + limit - 1) else #points
			local chunk: { Path2DControlPoint } = {}
			for i = from, to do
				table.insert(chunk, points[i])
			end
			local path = if from == 1 then first else Instance.new("Path2D")
			path.Name = if index == 1 then `{name}Edge` else name
			path.Color3 = style.color
			path.Thickness = style.thickness
			path.Closed = false
			path.ZIndex = style.z
			path:SetControlPoints(chunk)
			path.Parent = holder
			from = to
		end
	end
end

-- An open chevron pointing along from -> to, with its tip on `to` (constant size on screen).
local function chevron(holder: Frame, from: Vector2, to: Vector2, color: Color3)
	local direction = to - from
	local size = length(direction)
	local dx, dy = 0, 1
	if size > 1e-6 then
		dx, dy = direction.X / size, direction.Y / size
	end
	local function wing(back: number, side: number): Path2DControlPoint
		return at(to, -dx * back - dy * side, -dy * back + dx * side)
	end
	stroke(holder, { wing(CHEVRON_LENGTH, CHEVRON_HALF_WIDTH), wing(0, 0), wing(CHEVRON_LENGTH, -CHEVRON_HALF_WIDTH) }, color, 3.5, "Arrow")
end

-- Dashes along a line of map points; `spacing` is the zoom's map units per screen pixel.
local function dashes(holder: Frame, points: { Vector2 }, spacing: number, drawn: number): number
	local on, off = DASH * spacing, GAP * spacing
	local into = 0 -- distance travelled into the current dash-and-gap
	for segment = 1, #points - 1 do
		local a, b = points[segment], points[segment + 1]
		local span = length(b - a)
		local travelled = 0
		while travelled < span - 1e-6 and drawn < MAX_DASHES do
			local inDash = into < on
			local step = math.min(span - travelled, (if inDash then on else on + off) - into)
			if inDash then
				local from, to = a + (b - a) * (travelled / span), a + (b - a) * ((travelled + step) / span)
				stroke(holder, { at(from), at(to) }, SAIL_COLOR, 3, "Dash")
				drawn += 1
			end
			travelled += step
			into += step
			if into >= on + off - 1e-6 then
				into = 0
			end
		end
	end
	return drawn
end

-- Draws what is left of a trip after `elapsed` days: marching stretches solid, sea stretches dashed.
local function drawTrip(holder: Frame, plan: { points: { number }, days: { number }, kinds: { string } }, elapsed: number)
	local x, y, _, segment = MovementRules.at(plan, elapsed)
	local here = Vector2.new(x, y)
	local function point(i: number): Vector2
		return Vector2.new(plan.points[2 * i - 1], plan.points[2 * i])
	end
	local spacing = 1 / bucketZoom()
	local drawn = 0
	local previous = here
	local run: { Vector2 } = { here }
	local sea = plan.kinds[segment] == "sail"
	local function flush()
		if #run >= 2 then
			if sea then
				drawn = dashes(holder, run, spacing, drawn)
			else
				local controls = {}
				for _, p in run do
					table.insert(controls, at(p))
				end
				stroke(holder, controls, MARCH_COLOR, 3.5, "March")
			end
		end
	end
	for i = segment, #plan.kinds do
		local kind = plan.kinds[i]
		if kind == "load" or kind == "unload" then
			continue
		end
		if (kind == "sail") ~= sea then
			flush()
			sea = kind == "sail"
			run = { previous }
		end
		local nextPoint = point(i + 1)
		if length(nextPoint - run[#run]) > 1e-3 then
			table.insert(run, nextPoint)
			previous = nextPoint
		end
	end
	flush()
	if #run >= 2 then
		chevron(holder, run[#run - 1], run[#run], if sea then SAIL_COLOR else MARCH_COLOR)
	end
end

local function routeHolder(parent: Frame, name: string): Frame
	return UI.create("Frame", {
		Name = name,
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Active = false,
		Parent = parent,
	})
end

local function destroyRoute(armyId: string)
	local route = routes[armyId]
	if route then
		route.holder:Destroy()
		routes[armyId] = nil
	end
end

local function updateRoutes(rebuildAll: boolean)
	local store = surface.store
	local armies: { [string]: any } = store.campaign.armies or {}
	local today = ArmyInfo.today(store)
	for armyId in routes do
		local army = armies[armyId]
		if army == nil or not routeShown(army) then
			destroyRoute(armyId)
		end
	end
	for _, armyId in sortedArmyIds(armies) do
		local army = armies[armyId]
		if routeShown(army) then
			local key = routeKey(army, today)
			local route = routes[armyId]
			if route == nil or rebuildAll or route.key ~= key then
				destroyRoute(armyId)
				local holder = routeHolder(routeLayer, `Route_{armyId}`)
				drawTrip(holder, army.trip, (today or army.trip.depart) - army.trip.depart)
				routes[armyId] = { holder = holder, key = key }
			end
		end
	end
end

local function drawPreview()
	previewLayer:ClearAllChildren()
	for index, plan in previewPlans do
		drawTrip(routeHolder(previewLayer, `Preview_{index}`), plan, 0)
	end
end

-- Public -------------------------------------------------------------------------------------------

function ArmyLayer.mount(mapSurface: Surface)
	surface = mapSurface
	routeLayer = surface.layer("Routes", 10)
	previewLayer = surface.layer("Preview", 10)
	armyLayer = surface.layer("Armies", 11)
end

-- Draws the plans of an order being chosen (nil or empty clears them).
function ArmyLayer.preview(plans: { any }?)
	previewPlans = plans or {}
	if surface then
		drawPreview()
	end
end

-- Applies replicated changes: creates, updates and removes tokens, moves them and redraws routes.
function ArmyLayer.refresh(changes: ReplicaStore.ChangeSet)
	local store = surface.store
	local armies: { [string]: any } = store.campaign.armies or {}
	-- A full snapshot, or the session change on returning from the lobby (snapshots that arrive
	-- in the lobby never reach the map), may have replaced every army: reconcile all tokens.
	local reconcile = changes.full or changes.session
	local structural = reconcile or next(changes.armies) ~= nil
	if not structural and not changes.clock then
		return
	end
	-- Drop the tokens of armies that are gone, and of ids now held by another house's army (a
	-- loaded campaign reuses ids), whose banner, crest and colours would be wrong.
	local function stale(armyId: string): boolean
		local army = armies[armyId]
		local token = tokens[armyId]
		return token ~= nil and (army == nil or army.houseId ~= token.houseId)
	end
	if reconcile then
		for armyId in tokens do
			if stale(armyId) then
				destroyToken(armyId)
			end
		end
	end
	for armyId in changes.armies do
		if stale(armyId) then
			destroyToken(armyId)
		end
	end
	if structural then
		for _, armyId in sortedArmyIds(armies) do
			local army = armies[armyId]
			local token = tokens[armyId]
			if token == nil then
				tokens[armyId] = createToken(army)
			elseif reconcile or changes.armies[armyId] then
				token.count.Text = Format.troops(army.troops)
			end
		end
	end
	-- The moment the clock stops, every token snaps to where its army is today, cutting short any
	-- tween towards a point a few days ahead.
	local clock = store.campaign.clock
	local paused = clock == nil or clock.paused == true
	local justPaused = paused and not wasPaused
	wasPaused = paused
	placeTokens(changes.full or justPaused)
	updateRoutes(reconcile)
end

-- Highlights the selected army (nil clears it) and shows its route.
function ArmyLayer.select(armyId: string?)
	selectedId = armyId
	for id, token in tokens do
		styleToken(token, id == armyId)
	end
	if surface then
		updateRoutes(false)
	end
end

-- Called whenever the map zoom changes; routes are redrawn when the zoom bucket changes.
function ArmyLayer.setZoom(zoom: number)
	local bucket = math.floor(math.log(math.max(zoom, 1e-3), 2) * BUCKETS_PER_DOUBLING + 0.5)
	if bucket ~= zoomBucket then
		zoomBucket = bucket
		if surface then
			updateRoutes(false)
			drawPreview()
		end
	end
end

-- The army's map point today (map units), or nil when the army is unknown.
function ArmyLayer.pointOf(armyId: string): Vector2?
	local army = surface and surface.store:army(armyId)
	if not army then
		return nil
	end
	return pointAt(army, ArmyInfo.today(surface.store))
end

return ArmyLayer
