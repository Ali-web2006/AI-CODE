--!strict
--[[
	MapController — the world map, drawn from Data/World/MapData (outlines, locations) and the
	replicated game state. Zoomed out it shows the great realms, one solid colour each; zooming in,
	each realm falls into its duchies (the game's provinces). Every tunable value (framing, zoom
	levels, camera, colours) is in UI/MapConfig.

	Painted land. In the houses and terrain modes, zoomed in past Zoom.BorderSwitch, painted pictures
	of the land (UI/PaintedLand) lie over the flat colours, and UI/PaintedBorders draws the borders:
	each realm's colour along its side, thin dashed lines between its duchies, nothing along the
	sea. Names turn light with a dark outline, the duchy under the pointer and the selection get a
	dark rim, and those two modes zoom in further (Paint.MaxZoom).

	Layers inside the map container (bottom to top):
	  DetailFills  map-sized frame holding the layer seen zoomed in: each province in its duchy
	               shade (its realm's colour, lighter or darker), or in the Terrain mode the land's
	               lore colour (MapConfig.terrainColor and featureColor)
	  Fills        map-sized frame holding the layer seen zoomed out: each province in its realm's
	               colour, or the data mode's colour. Past Zoom.BorderSwitch it turns transparent,
	               uncovering the layer underneath
	               Both are cut into tiles (MapConfig.Tiles). Each tile is a ViewportFrame looking
	               straight down at flat triangles (FlatTriangles; a model per sub-territory or
	               feature, named by its id) with a camera that never moves: panning and zooming
	               move the frames exactly like the Canvas, because Roblox redraws a ViewportFrame
	               late when its camera moves and the colours would trail behind the borders.
	               Tiles off the screen are hidden. The container behind them is the sea
	  PaintedLand  map-sized frame of the painted pictures (UI/PaintedLand), shown as above
	  DragCatcher  transparent button that receives pan, click and hover input
	  Canvas       map-sized frame moved and resized with the view; its children are placed in
	               scale units, so panning and zooming need no per-element work:
	                 duchy borders and black realm borders (Path2D: constant on-screen width; the
	                 Terrain atlas uses kingdom borders in the house colours instead), hover
	                 outlines, selection and own-province outlines, location icons and labels,
	                 realm, duchy and feature names, then army routes and army tokens
	                 (UI/ArmyLayer, mounted here with a small surface interface)
	  Overlay      map modes, legend, duchy border toggle, zoom buttons

	Whose colour. A province shows its own region's realm colour while the region's great house or
	one of its vassals (HouseDefinitions.liege) holds it, else the colour of the realm that took it.

	Zoom levels (MapConfig.Zoom, multiples of the wide view's zoom). Realms below BlendStart.
	Across the blend zone (BlendStart to BlendEnd) the realm names fade; once the zoom passes
	Zoom.BorderSwitch of the way, the duchies' colours, names and borders replace the realms' at
	once, and hovering lights up one duchy (zoomed out it outlines the realm). The colours do not
	cross-fade: tiles overlap to hide their seams, and a half-transparent tile shows its overlap as
	a grid. Atlas from Zoom.Atlas, Close from Zoom.Close (settlements come with Part C of the map
	upgrade). This applies in the houses and terrain modes only: the data modes (realm, relations, wealth,
	military) keep their colours at every zoom and always show duchy borders.

	Camera. The view is framed by MapConfig.View.Bounds. The wide view fills the map area's width
	and is what the map opens on; the [ ] button switches between it and all of Westeros, which is
	as far out as the zoom goes. The view never pans out of the frame: on an axis where the frame is
	larger than the map area the view stays inside the frame; where it is smaller (the sides of all
	of Westeros), the frame stays wholly on screen but may slide.
	Flights (showWide, toggleView, focusProvince, focusStart, focusArmy and the + / - buttons) are
	eased, and the mouse wheel zooms smoothly towards the pointer; both run on RenderStepped,
	connected only while the camera moves. A press on the map, a pinch, a new wheel notch or a new
	flight stops the running motion, while dragging during a wheel glide carries the glide along.
	A pinch zooms about the two-finger midpoint and pans with it; afterwards the finger still down
	pans on.
	Wheel and pinch keep the map point under the pointer fixed wherever these limits allow it;
	near Westeros's edges the view shifts just enough to stay within them.

	Interaction: hovering a sub-territory outlines its whole region, lights up its duchy when
	duchies are shown, and shows a tooltip; clicking it (or a location) selects its province through options.onSelect; clicking
	the sea clears the selection. Clicking an army token selects the army (options.onSelectArmy).
	A right-click on land or a location reports the province under the pointer through
	options.onCommand, and a right-click on a token reports that army (options.onCommandArmy);
	UIController turns both into march orders. A token is drawn raised above its army's point,
	so the land under it is not where the army stands and is never the target. Drag or touch to
	pan, wheel or pinch to zoom, within limits.

	Map modes: "houses" (the great realms and their duchies, the default), "realm" (current owner),
	"relations" (towards your house), "wealth" (income), "terrain" (the land's lore colours, as in
	the atlas look) and "military" (men present: the garrison plus the armies standing in each
	province, with a garrison label under every holding icon).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Content = require(ReplicatedStorage.Shared.Data.Content)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local MapData = require(ReplicatedStorage.Shared.Data.World.MapData)
local Polygon = require(ReplicatedStorage.Shared.Util.Polygon)
local ArmyLayer = require(script.Parent.Parent.UI.ArmyLayer)
local TerrainMarks = require(script.Parent.Parent.UI.TerrainMarks)
local FlatTriangles = require(script.Parent.Parent.UI.FlatTriangles)
local PaintedBorders = require(script.Parent.Parent.UI.PaintedBorders)
local PaintedLand = require(script.Parent.Parent.UI.PaintedLand)
local Format = require(script.Parent.Parent.UI.Format)
local MapConfig = require(script.Parent.Parent.UI.MapConfig)
local MapIcons = require(script.Parent.Parent.UI.MapIcons)
local Theme = require(script.Parent.Parent.UI.Theme)
local Tooltip = require(script.Parent.Parent.UI.Tooltip)
local UI = require(script.Parent.Parent.UI.UIComponents)
local ReplicaStore = require(script.Parent.ReplicaStore)

local Colors = Theme.Colors
local Fonts = Theme.Fonts

export type MapMode = "houses" | "realm" | "relations" | "wealth" | "terrain" | "military"

export type Options = {
	store: ReplicaStore.ReplicaStore,
	getScale: () -> number,
	-- A click selects a province; `point` is where on the map (nil for its castle icon).
	onSelect: (provinceId: string?, point: Vector2?) -> (),
	-- A click on an army token.
	onSelectArmy: (armyId: string) -> (),
	-- A right-click on land: the province and point under the pointer (a march order for the
	-- selected army; no point for a castle icon).
	onCommand: (provinceId: string, point: Vector2?) -> (),
	-- A right-click on an army token (a march order to where that army stands).
	onCommandArmy: (armyId: string) -> (),
	isBlocked: () -> boolean, -- something modal covers the map: ignore wheel and pinch
}

-- Path2D strokes are opaque (scripts cannot set Path2D.Transparency).
type Stroke = { color: Color3, thickness: number }

type Sub = {
	data: MapData.SubTerritory,
	region: MapData.Region,
	color: Color3, -- on the top layer: the realm's, or the data mode's
	wedges: { WedgePart },
	atlasColor: Color3, -- its colour in the atlas look (Terrain mode, zoomed in)
	detail: Color3, -- on the layer underneath, shown zoomed in: the duchy's, or the atlas colour
	detailWedges: { WedgePart },
	bounds: { Polygon.Bounds },
}

-- A special feature's triangles on both layers: its own colour, or its lore colour in the terrain
-- mode.
type FeatureFill = { color: Color3, terrainColor: Color3, shown: Color3, wedges: { WedgePart } }

type RealmLabel = { label: TextLabel, halo: UIStroke, size: number, houseId: string } -- size: sqrt of its area
-- repeatsDuchy: its duchy's name stands over the icon and is the same word.
type LocationNode = { button: TextButton, label: TextLabel, garrison: TextLabel?, provinceId: string?, repeatsDuchy: boolean }
type FeatureLabel = { label: TextLabel }

-- A camera flight: the view centre (map units) and the zoom, eased from start to target.
type Flight = { fromCentre: Vector2, toCentre: Vector2, fromZoom: number, toZoom: number, duration: number, elapsed: number }

local MapController = {}

local MAP_WIDTH = MapData.width
local MAP_HEIGHT = MapData.height
local FIELD_OF_VIEW = 40
-- Before the map area has a size its whole-map zoom would be zero; the zoom never goes below this.
local ZOOM_FLOOR = 0.01

-- One tile of the land: its rectangle in map units (overlap included) and the two looks' views.
type Tile = { minX: number, minY: number, maxX: number, maxY: number, political: ViewportFrame, detail: ViewportFrame }

local options: Options
local container: Frame
local fillsLayer: Frame
local detailLayer: Frame
local tiles: { Tile } = {}
local canvas: Frame
local duchyBorderLayer: Frame
local duchyLabelLayer: Frame
local regionBorderLayer: Frame
local kingdomBorderLayer: Frame
local selectionLayer: Frame
local mineLayer: Frame
local conquestLayer: Frame
local featureBorderLayer: Frame
local paintLayer: Frame
local paintedBorderLayer: Frame
local paintedHoverLayer: Frame
local warLayer: Frame
local legend: Frame
local bordersToggle: TextButton
local modeButtons: { [string]: TextButton } = {}

local houses: { [string]: MapData.House } = {}
local regions: { [string]: MapData.Region } = {}
local regionColors: { [string]: Color3 } = {} -- each region's house colour (kingdom borders, hover fill)
local subs: { Sub } = {}
local subsByProvince: { [string]: { Sub } } = {}
local subsByRegion: { [string]: { Sub } } = {}
local featureFills: { FeatureFill } = {}
local glowByRegion: { [string]: Frame } = {}
local kingdomHoverByRegion: { [string]: Frame } = {}
local realmLabels: { RealmLabel } = {}
local duchyLabels: { TextLabel } = {}
local duchyShade: { [string]: number } = {} -- province id -> its share of light or dark
local provinceOutlines: { [string]: { Polygon.Path } } = {}
local featureLabels: { FeatureLabel } = {}
local locations: { LocationNode } = {}

local zoom = 0.35
local offset = Vector2.zero
local styledZoom = -1
local styledBlend = -1
local styledMode = ""
local atlasLook = false -- kingdom borders and the atlas hover: Terrain mode past Zoom.BorderSwitch
local zoomedIn = false -- duchies are shown (the zoom is past Zoom.BorderSwitch)
local painted = false -- they are shown as painted land
-- Every name on the map with its flat-map look, which painted land changes.
local mapNames: { { label: TextLabel, halo: UIStroke, color: Color3, haloColor: Color3, thickness: number } } = {}
local mode: MapMode = "houses"
local selectedId: string? = nil
local hoveredSub: Sub? = nil
local hoveredRegionId: string? = nil
local pointerInside = false
local overLocation: TextButton? = nil -- location icon under the pointer (its tooltip wins)
local duchyBordersVisible = true
local mineKey = ""
local maxIncome = 1
local menByProvince: { [string]: number } = {} -- military mode: garrison plus armies standing there
local maxMen = 1

-- Camera motion: one flight or one wheel glide at a time.
local flight: Flight? = nil
local wheelTarget: number? = nil -- the zoom the wheel glides to
local wheelAnchor = Vector2.zero -- container-local point the wheel zooms about
local wheelPoint = Vector2.zero -- the map point kept under it
local cameraConnection: RBXScriptConnection? = nil
local lastSize = Vector2.zero -- map area size (virtual px) the view was last laid out for
local lastOpen, lastWhole = 0, 0 -- the two views' zooms at that size
local wideCentre: Vector2? = nil -- where the wide view was when [ ] showed all of Westeros
local lastMiddle = Vector2.zero -- middle of the uncovered map area when last laid out
-- Screen px of the map area that panels lie over (the home screen's): the camera works in the rest.
local insets = { left = 0, top = 0, right = 0, bottom = 0 }
local modesPanel: Frame
local zoomBox: Frame
local previewHouseId: string? = nil -- a house looked at on the home screen: its lands stand out
local onHome = false -- the map is on the home screen, which opens closer than all of Westeros

-- Helpers ----------------------------------------------------------------------------------------

local function fromHex(hex: string): Color3
	return Color3.fromHex(hex)
end

local function scalePosition(x: number, y: number): UDim2
	return UDim2.fromScale(x / MAP_WIDTH, y / MAP_HEIGHT)
end

-- `color` made lighter (amount > 0) or darker (amount < 0).
local function shade(color: Color3, amount: number): Color3
	if amount >= 0 then
		return color:Lerp(Color3.new(1, 1, 1), amount)
	end
	return color:Lerp(Color3.new(0, 0, 0), -amount)
end

-- Names are light with a dark outline on painted land, to read on snow and sand.
local function styleNames()
	for _, name in mapNames do
		name.label.TextColor3 = if painted then MapConfig.Paper else name.color
		name.halo.Color = if painted then MapConfig.Ink else name.haloColor
		name.halo.Thickness = if painted then math.max(name.thickness, 2) else name.thickness
		name.halo.Transparency = if painted then 0 else MapConfig.HaloTransparency
	end
end

-- The realm a house belongs to: its liege's, else its own.
local function realmOf(houseId: string): string
	local definition = Content.houses[houseId]
	return if definition and definition.liege then definition.liege else houseId
end

-- For the borders on painted land: the realm holding a duchy, the colour the flat map shows it in,
-- and its region while the region's own realm holds it.
local function realmSide(provinceId: string): (string, Color3, string?)
	local view = options.store:province(provinceId)
	local region = regions[Content.provinces[provinceId].regionId]
	local realm = realmOf(if view then view.ownerHouseId else region.houseId)
	if realm == region.houseId then
		return realm, regionColors[region.id], region.id
	end
	local house = Content.houses[realm]
	return realm, if house then Theme.fromRGB(house.mapColor) else Colors.Disabled, nil
end

local function paramountOf(sub: Sub): string
	local view = options.store:province(sub.data.provinceId)
	return realmOf(if view then view.ownerHouseId else sub.region.houseId)
end

local function faded(sub: Sub, color: Color3): Color3
	local picked = previewHouseId
	if picked == nil or paramountOf(sub) == realmOf(picked) then
		return color
	end
	return color:Lerp(MapConfig.Sea, MapConfig.PickedFade)
end

-- The colour of the realm a province belongs to: its own region's while the region's great house
-- (or a vassal of it) holds it, else the colour of whoever took it.
-- The colour of the realm occupying the province, when that is not its owner's own.
local function occupierColor(provinceId: string): Color3?
	local view = options.store:province(provinceId)
	local occupier = view and view.occupierHouseId
	if not occupier or realmOf(occupier) == realmOf((view :: any).ownerHouseId) then
		return nil
	end
	return Theme.fromRGB(Content.houses[realmOf(occupier)].mapColor)
end

local function occupied(provinceId: string, color: Color3): Color3
	local over = occupierColor(provinceId)
	return if over then color:Lerp(over, MapConfig.OccupiedBlend) else color
end

local function realmColor(sub: Sub): Color3
	local paramount = paramountOf(sub)
	if paramount == sub.region.houseId then
		return occupied(sub.data.provinceId, regionColors[sub.region.id])
	end
	local house = Content.houses[paramount]
	return occupied(sub.data.provinceId, if house then Theme.fromRGB(house.mapColor) else Colors.Disabled)
end

-- A sub-territory's atlas colour: its province's lore colour, a little lighter or darker by its
-- shade so that neighbouring sub-territories differ slightly.
local function atlasColorOf(data: MapData.SubTerritory): Color3
	local base = MapConfig.terrainColor(data.provinceId)
	local share = (((data.shade - 1) % 3) - 1) * MapConfig.Atlas.ShadeVariation
	if share > 0 then
		return base:Lerp(Color3.new(1, 1, 1), share)
	end
	return base:Lerp(Color3.new(0, 0, 0), -share)
end

local function layer(name: string, zIndex: number): Frame
	return UI.create("Frame", {
		Name = name,
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ZIndex = zIndex,
		Parent = canvas,
	})
end

-- Draws a polygon outline with a Path2D (several when the path exceeds the point limit); `open`
-- draws the points as a line with two ends instead.
local function outline(parent: GuiObject, path: Polygon.Path, style: Stroke, open: boolean?, z: number?)
	local n = #path // 2
	local points: { Path2DControlPoint } = {}
	for i = 1, n do
		points[i] = Path2DControlPoint.new(scalePosition(path[2 * i - 1], path[2 * i]))
	end
	local probe = Instance.new("Path2D")
	local limit = probe:GetMaxControlPoints()
	local chunks: { { Path2DControlPoint } } = {}
	local closed = not open
	if limit > 0 and n > limit then
		if closed then
			table.insert(points, points[1])
		end
		closed = false
		local start = 1
		while start < #points do
			local stop = math.min(#points, start + limit - 1)
			local chunk: { Path2DControlPoint } = {}
			for i = start, stop do
				table.insert(chunk, points[i])
			end
			table.insert(chunks, chunk)
			start = stop
		end
	else
		chunks = { points }
	end
	for index, chunk in chunks do
		local line = if index == 1 then probe else Instance.new("Path2D")
		line.Color3 = style.color
		line.Thickness = style.thickness
		line.Closed = closed
		line.ZIndex = z or 1
		line:SetControlPoints(chunk)
		line.Parent = parent
	end
end

-- Colouring --------------------------------------------------------------------------------------

local function recomputeMaxIncome()
	maxIncome = 1
	for _, provinceId in Content.provinceIds do
		local view = options.store:province(provinceId)
		local income = if view then view.income else nil
		if type(income) == "number" and income > maxIncome then
			maxIncome = income
		end
	end
end

--[[
	Men present in every province, for the military mode: its garrison plus the troops of the
	armies standing there (ReplicaStore.armiesIn places the marching ones). Returns true when any
	count changed, so the map is recoloured only then.
]]
local function recomputeMen(): boolean
	local store = options.store
	local counts: { [string]: number } = {}
	for _, provinceId in Content.provinceIds do
		local view = store:province(provinceId)
		counts[provinceId] = if view then view.garrisonTroops or 0 else 0
		for _, army in store:armiesIn(provinceId) do
			counts[provinceId] += army.troops or 0
		end
	end
	local changed = false
	local highest = 1
	for _, provinceId in Content.provinceIds do
		if counts[provinceId] ~= menByProvince[provinceId] then
			changed = true
		end
		highest = math.max(highest, counts[provinceId])
	end
	menByProvince = counts
	maxMen = highest
	return changed
end

local function modeColor(sub: Sub): Color3
	if mode == "houses" then
		return realmColor(sub)
	end
	local store = options.store
	local provinceId = sub.data.provinceId
	local color: Color3
	if mode == "terrain" then
		-- The land's lore colour, the same as in the atlas look.
		color = MapConfig.terrainColor(provinceId)
	else
		local view = store:province(provinceId)
		if not view then
			return Colors.Disabled
		end
		if mode == "realm" then
			local owner = Content.houses[view.ownerHouseId]
			color = occupied(provinceId, if owner then Theme.fromRGB(owner.mapColor) else Colors.Disabled)
		elseif mode == "relations" then
			local myHouseId = store:myHouseId()
			if not myHouseId then
				color = Colors.Disabled
			elseif view.ownerHouseId == myHouseId then
				color = Colors.Gold
			else
				local relation = store:relation(myHouseId, view.ownerHouseId)
				color = Theme.relationColor(if relation then relation.score else 0)
			end
		elseif mode == "wealth" then
			local t = math.clamp((view.income or 0) / maxIncome, 0, 1)
			color = Theme.mix(MapConfig.WealthPoor, MapConfig.WealthRich, t ^ MapConfig.WealthCurve)
		else
			local t = math.clamp((menByProvince[provinceId] or 0) / maxMen, 0, 1)
			color = Theme.mix(MapConfig.MenFew, MapConfig.MenMany, t ^ MapConfig.MenCurve)
		end
	end
	-- Keep sub-territories of one province distinguishable.
	return color:Lerp(Color3.new(0, 0, 0), ((sub.data.shade - 1) % 3) * MapConfig.ModeShadeStep)
end

local function paint(wedges: { WedgePart }, color: Color3)
	for _, wedge in wedges do
		wedge.Color = color
	end
end

-- The layer shown zoomed in: the atlas colours in the Terrain mode, else the duchy shades.
local function detailColor(sub: Sub): Color3
	if mode == "terrain" then
		return sub.atlasColor
	end
	return shade(realmColor(sub), duchyShade[sub.data.provinceId] or 0)
end

local function hovered(sub: Sub): boolean
	return hoveredSub ~= nil and hoveredSub.data.provinceId == sub.data.provinceId
end

-- On screen colours: the hovered duchy is lightened. The realm view stays one solid colour (the
-- hover shows as the realm's glowing outline), and the atlas look tints the region instead.
local function displayColor(sub: Sub): Color3
	local color = faded(sub, sub.color)
	if hovered(sub) and not atlasLook and (zoomedIn or mode ~= "houses") then
		return color:Lerp(Color3.new(1, 1, 1), MapConfig.HoverLighten)
	end
	return color
end

local function detailDisplayColor(sub: Sub): Color3
	local color = faded(sub, sub.detail)
	if hovered(sub) and zoomedIn and mode ~= "terrain" then
		return color:Lerp(Color3.new(1, 1, 1), MapConfig.HoverLighten)
	end
	return color
end

local function recolorSub(sub: Sub)
	local color = modeColor(sub)
	if color ~= sub.color then
		sub.color = color
		paint(sub.wedges, displayColor(sub))
	end
	local detail = detailColor(sub)
	if detail ~= sub.detail then
		sub.detail = detail
		paint(sub.detailWedges, detailDisplayColor(sub))
	end
end

local function recolorAll()
	for _, sub in subs do
		recolorSub(sub)
	end
end

local function recolorProvince(provinceId: string)
	for _, sub in subsByProvince[provinceId] or {} do
		recolorSub(sub)
	end
end

-- The special features keep their own colours, except in the terrain mode (their lore colours).
local function recolorFeatures()
	for _, fill in featureFills do
		local color = if mode == "terrain" then fill.terrainColor else fill.color
		if color ~= fill.shown then
			fill.shown = color
			paint(fill.wedges, color)
		end
	end
end

-- Outlines of the lands the player's house holds (thin gold) and of the selection (thick).
local function rebuildMine()
	local myHouseId = previewHouseId or options.store:myHouseId()
	local owned = {}
	if myHouseId then
		for _, provinceId in Content.provinceIds do
			local view = options.store:province(provinceId)
			if view and view.ownerHouseId == myHouseId then
				table.insert(owned, provinceId)
			end
		end
	end
	local key = `{if painted then "painted " else ""}{if previewHouseId then "picked " else ""}{table.concat(owned, ",")}`
	if key == mineKey then
		return
	end
	mineKey = key
	mineLayer:ClearAllChildren()
	-- On painted land no line runs along the sea (a house picked on the home screen is a highlight,
	-- not a border, and keeps its whole outline).
	if painted and not previewHouseId then
		local set: { [string]: boolean } = {}
		for _, provinceId in owned do
			set[provinceId] = true
		end
		for _, stretch in PaintedBorders.landOutline(set) do
			outline(mineLayer, stretch.path, MapConfig.OwnProvinces, not stretch.closed)
		end
		return
	end
	-- One outline around all of them, so your lands do not break up the realm view.
	local paths = {}
	for _, provinceId in owned do
		for _, sub in subsByProvince[provinceId] or {} do
			for _, path in sub.data.paths do
				table.insert(paths, path)
			end
		end
	end
	for _, path in Polygon.unionOutline(paths) do
		outline(mineLayer, path, if previewHouseId then MapConfig.Picked else MapConfig.OwnProvinces)
	end
end

-- Land that changed hands keeps a realm border of its own; occupied land is ringed in the
-- occupier's colour.
local conquestKey = ""
local function rebuildConquests()
	local found: { { id: string, style: Stroke } } = {}
	local parts = {}
	for _, provinceId in Content.provinceIds do
		local first = subsByProvince[provinceId] and subsByProvince[provinceId][1]
		local view = options.store:province(provinceId)
		if not first or not view then
			continue
		end
		local over = occupierColor(provinceId)
		if over then
			table.insert(found, { id = provinceId, style = { color = over, thickness = MapConfig.OccupiedThickness } })
			table.insert(parts, `{provinceId}:{view.occupierHouseId}`)
		elseif realmOf(view.ownerHouseId) ~= first.region.houseId and (not painted or PaintedBorders.isIsland(provinceId)) then
			-- (On painted land the border colours show a conquest, but an island has no border.)
			local _, color = realmSide(provinceId)
			local style = if painted then { color = color, thickness = MapConfig.OccupiedThickness } else MapConfig.RegionBorder
			table.insert(found, { id = provinceId, style = style })
			table.insert(parts, `{provinceId}={view.ownerHouseId}`)
		end
	end
	local key = `{if painted then "painted " else ""}{table.concat(parts, ",")}`
	if key == conquestKey then
		return
	end
	conquestKey = key
	conquestLayer:ClearAllChildren()
	for _, entry in found do
		for _, path in provinceOutlines[entry.id] or {} do
			outline(conquestLayer, path, entry.style)
		end
	end
end

-- A label over every province where a battle is fought or walls are besieged.
local function rebuildWarMarkers()
	warLayer:ClearAllChildren()
	local campaign = options.store.campaign
	local function mark(name: string, provinceId: string, text: string, color: Color3, lift: number)
		local position = Content.provinces[provinceId].position
		local label = UI.create("TextLabel", {
			Name = name,
			Text = text,
			TextSize = Theme.TextSize.Small,
			FontFace = Theme.Fonts.BodyBold,
			TextColor3 = MapConfig.WarMarker.text,
			BackgroundColor3 = color,
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(scalePosition(position.x, position.y).X.Scale, 0, scalePosition(position.x, position.y).Y.Scale, -lift),
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 20),
			Parent = warLayer,
		})
		UI.padding(label, 0, 6)
		UI.corner(label, 4)
	end
	for _, provinceId in Content.provinceIds do
		if (campaign.battles or {})[provinceId] then
			mark(`Battle_{provinceId}`, provinceId, "Battle", MapConfig.WarMarker.battle, 44)
		end
		local siege = (campaign.sieges or {})[provinceId]
		if siege then
			mark(`Siege_{provinceId}`, provinceId, `Siege {siege.progress // 10}%`, MapConfig.WarMarker.siege, 22)
		end
	end
end

local function rebuildSelection()
	selectionLayer:ClearAllChildren()
	local provinceId = selectedId
	if not provinceId then
		return
	end
	for _, path in provinceOutlines[provinceId] or {} do
		if painted then
			outline(selectionLayer, path, { color = MapConfig.Painted.Rim.color, thickness = MapConfig.Painted.SelectionRim }, false, 1)
		end
		outline(selectionLayer, path, MapConfig.Selection, false, 2)
	end
end

-- Hover ------------------------------------------------------------------------------------------

local function subAt(x: number, y: number): Sub?
	for _, sub in subs do
		for index, path in sub.data.paths do
			local b = sub.bounds[index]
			if x >= b.minX and x <= b.maxX and y >= b.minY and y <= b.maxY and Polygon.contains(path, x, y) then
				return sub
			end
		end
	end
	return nil
end

--[[
	Shows or hides the highlight of a hovered region. Political map: a light glow around it.
	Atlas look: its kingdom outline drawn thicker and a faint fill in its house colour (its atlas
	triangles tinted by 1 - Atlas.HoverFillTransparency toward that colour).
]]
local function highlightRegion(regionId: string, on: boolean)
	if atlasLook then
		local hover = kingdomHoverByRegion[regionId]
		if hover then
			hover.Visible = on
		end
		local fill = 1 - MapConfig.Atlas.HoverFillTransparency
		for _, sub in subsByRegion[regionId] or {} do
			paint(sub.detailWedges, if on then sub.detail:Lerp(regionColors[regionId], fill) else sub.detail)
		end
	else
		local glow = glowByRegion[regionId]
		if glow then
			glow.Visible = on
		end
	end
end

-- Repaints a province on both layers (its hover highlight came or went).
local function repaintProvince(provinceId: string)
	for _, sub in subsByProvince[provinceId] or {} do
		paint(sub.wedges, displayColor(sub))
		if not atlasLook then
			paint(sub.detailWedges, detailDisplayColor(sub))
		end
	end
end

-- On painted land the duchy under the pointer is ringed instead of lightened.
local function rebuildPaintedHover()
	paintedHoverLayer:ClearAllChildren()
	local sub = hoveredSub
	if not painted or not sub then
		return
	end
	local style = MapConfig.Painted
	for _, path in provinceOutlines[sub.data.provinceId] or {} do
		outline(paintedHoverLayer, path, { color = style.Rim.color, thickness = style.HoverRim }, false, 1)
		outline(paintedHoverLayer, path, style.Hover, false, 2)
	end
end

local function setHover(sub: Sub?)
	if sub == hoveredSub then
		return
	end
	local previous = hoveredSub
	hoveredSub = sub
	local before = previous and previous.data.provinceId
	local after = sub and sub.data.provinceId
	if before ~= after then
		if before then
			repaintProvince(before)
		end
		if after then
			repaintProvince(after)
		end
		rebuildPaintedHover()
	end
	local regionId = if sub then sub.region.id else nil
	if regionId ~= hoveredRegionId then
		if hoveredRegionId then
			highlightRegion(hoveredRegionId, false)
		end
		hoveredRegionId = regionId
		if regionId then
			highlightRegion(regionId, true)
		end
	end
end

local function provinceLines(provinceId: string): string?
	local view = options.store:province(provinceId)
	local definition = Content.provinces[provinceId]
	if not view or not definition then
		return nil
	end
	local owner = Content.houses[view.ownerHouseId]
	local terrain = Content.terrains[definition.terrainId]
	local holding = Content.holdingKinds[definition.holding.kind]
	return `{Format.escape(definition.name)}: {holding.name} of {Format.escape(definition.holding.name)} · {terrain.name}\nHeld by {owner and owner.name or "?"} · Development {view.development}/{GameConfig.Economy.MaxDevelopment} · Income {Format.gold(view.income)} gold/month`
end

local function subTooltip(): string?
	local sub = hoveredSub
	if not sub then
		return nil
	end
	local paramount = Content.houses[paramountOf(sub)]
	local header = `<b>{Format.escape(sub.region.name)}</b> · {Format.escape(if paramount then paramount.name else "?")}`
	local details = provinceLines(sub.data.provinceId)
	return if details then `{header}\n{details}` else header
end

-- Framing ----------------------------------------------------------------------------------------

local function viewSize(): Vector2
	return container.AbsoluteSize / options.getScale()
end

local function visibleMiddle(): Vector2
	local size = viewSize()
	return Vector2.new((insets.left + size.X - insets.right) / 2, (insets.top + size.Y - insets.bottom) / 2)
end

-- Loads and draws what is on screen of the painted land.
local function paintView()
	local size = viewSize()
	local minX, minY = -offset.X / zoom, -offset.Y / zoom
	local maxX, maxY = (size.X - offset.X) / zoom, (size.Y - offset.Y) / zoom
	PaintedLand.update(minX, minY, maxX, maxY, zoom * options.getScale())
	PaintedBorders.cull(minX, minY, maxX, maxY)
end

-- The zoom that shows all of Westeros: the frame's height fits the uncovered map area.
local function wholeZoom(): number
	local bounds = MapConfig.View.Bounds
	local height = viewSize().Y - insets.top - insets.bottom
	return math.max(height / (bounds.maxY - bounds.minY) * MapConfig.View.FitMargin, ZOOM_FLOOR)
end

-- The wide view's zoom: the frame fills the uncovered width (on a tall screen, its height).
local function wideZoom(): number
	local bounds = MapConfig.View.Bounds
	local width = viewSize().X - insets.left - insets.right
	return math.max(width / (bounds.maxX - bounds.minX) * MapConfig.View.FitMargin, wholeZoom())
end

-- The view a screen opens on, and that [ ] returns to: the wide view in the game, and about two
-- thirds of Westeros on the home screen.
local function openZoom(): number
	return if onHome then wholeZoom() / MapConfig.View.HomeShare else wideZoom()
end

-- The zoom as a multiple of the wide view's, the unit of the zoom levels (MapConfig.Zoom).
local function relativeZoom(): number
	local size = viewSize()
	if size.X <= 0 or size.Y <= 0 then
		return 1 -- no map area yet: count the view as the wide view
	end
	return zoom / wideZoom()
end

-- Zoom levels ------------------------------------------------------------------------------------

-- How far the atlas look has faded in: by zoom in the houses and terrain modes, never in the
-- data modes.
local function currentBlend(): number
	if mode == "houses" or mode == "terrain" then
		return MapConfig.blend(relativeZoom())
	end
	return 0
end

-- Which border layers show: duchy borders zoomed in (and always in the data modes, which colour
-- by province); in the Terrain atlas, kingdom borders in the house colours instead of black ones.
local function updateBorders()
	local data = mode ~= "houses" and mode ~= "terrain"
	duchyBorderLayer.Visible = duchyBordersVisible and (zoomedIn or data) and not atlasLook and not painted
	regionBorderLayer.Visible = not atlasLook and not painted
	kingdomBorderLayer.Visible = atlasLook and not painted
	featureBorderLayer.Visible = not painted
	paintedBorderLayer.Visible = painted
end

-- Swaps the flat land's look for the painted one, or back.
local function setPainted(on: boolean)
	if on == painted then
		return
	end
	painted = on
	paintLayer.Visible = on
	styleNames()
	rebuildMine()
	rebuildConquests()
	rebuildSelection()
	if on then
		PaintedBorders.update(realmSide, duchyBordersVisible)
		paintView()
	else
		PaintedLand.release()
	end
end

--[[
	Past Zoom.BorderSwitch the top layer turns transparent, uncovering the duchies (one property
	per tile, no per-triangle work): all at once, never half, or the overlaps would show as a grid.
	The layer underneath is shown from the start of the blend zone so it is already drawn by then.
	Names, borders and the hover switch at the same moment.
]]
local function applyBlend(t: number, detailed: boolean)
	local uncovered = t > 0 and t >= MapConfig.Zoom.BorderSwitch
	for _, tile in tiles do
		tile.political.ImageTransparency = if uncovered then 1 else 0
	end
	fillsLayer.Visible = not uncovered
	detailLayer.Visible = t > 0
	container.BackgroundColor3 = if mode == "terrain" then MapConfig.Sea:Lerp(MapConfig.Atlas.Sea, t) else MapConfig.Sea
	local atlas = mode == "terrain" and detailed
	local paint = detailed and (mode == "houses" or mode == "terrain")
	if atlas ~= atlasLook or detailed ~= zoomedIn or paint ~= painted then
		local sub = hoveredSub
		setHover(nil)
		atlasLook = atlas
		zoomedIn = detailed
		setPainted(paint)
		updateBorders()
		setHover(sub)
	else
		updateBorders()
	end
end

-- Sizes and fades that follow the zoom: realm and duchy names, which location details are shown,
-- and the blend between the two layers.
local function styleForZoom()
	local t = currentBlend()
	if math.abs(zoom - styledZoom) < 1e-4 and t == styledBlend and mode == styledMode then
		return
	end
	styledZoom = zoom
	styledBlend = t
	styledMode = mode
	local zoomBlend = MapConfig.blend(relativeZoom())
	local switch = math.max(MapConfig.Zoom.BorderSwitch, 1e-3)
	local detailed = zoomBlend >= switch
	applyBlend(t, detailed)
	-- Realm names fade as the duchies come in (in BlendSteps steps); then duchy names replace them.
	local steps = MapConfig.Zoom.BlendSteps
	local faded = math.clamp(math.floor(zoomBlend / switch * steps + 0.5) / steps, 0, 1)
	for _, entry in realmLabels do
		entry.label.Visible = not detailed
		entry.label.TextSize = math.floor(math.clamp(entry.size * zoom * MapConfig.RealmTextScale, MapConfig.RealmTextMin, MapConfig.RealmTextMax) + 0.5)
		local picked = previewHouseId
		local dim = if picked and entry.houseId ~= realmOf(picked) then math.max(faded, MapConfig.PickedFade) else faded
		entry.label.TextTransparency = dim
		entry.halo.Transparency = MapConfig.HaloTransparency + (1 - MapConfig.HaloTransparency) * dim
	end
	duchyLabelLayer.Visible = detailed
	local duchyText = math.floor(MapConfig.clamp(MapConfig.DuchyTextUnits, zoom, MapConfig.DuchyTextMin, MapConfig.DuchyTextMax) + 0.5)
	for _, label in duchyLabels do
		label.TextSize = duchyText
	end
	local featureText = math.floor(MapConfig.clamp(MapConfig.FeatureTextUnits, zoom, MapConfig.FeatureTextMin, MapConfig.FeatureTextMax) + 0.5)
	for _, entry in featureLabels do
		entry.label.TextSize = featureText
	end
	local showIcons = relativeZoom() >= MapConfig.LocationIconZoom
	local showLabels = relativeZoom() >= MapConfig.LocationLabelZoom
	for _, node in locations do
		node.button.Visible = showIcons
		node.label.Visible = showLabels and not (detailed and node.repeatsDuchy)
		local garrison = node.garrison
		if garrison then
			-- Under the holding's name when names are shown, else right under the icon.
			garrison.Position = UDim2.new(0.5, 0, 1, if node.label.Visible then MapConfig.GarrisonBelowName else 1)
			garrison.Visible = mode == "military"
		end
	end
	ArmyLayer.setZoom(zoom)
end

-- Military mode: "Garrison 1,800" under every holding icon (the icons appear from LocationIconZoom).
local function updateGarrisonLabels()
	for _, node in locations do
		local garrison = node.garrison
		if garrison and node.provinceId then
			local view = options.store:province(node.provinceId)
			garrison.Text = `Garrison {Format.troops(if view then view.garrisonTroops or 0 else 0)}`
			garrison.Visible = mode == "military"
		end
	end
end

-- View transform ---------------------------------------------------------------------------------

local function minZoom(): number
	return math.max(wholeZoom() * MapConfig.View.MinZoomFactor, ZOOM_FLOOR)
end

-- View.MaxZoom (Paint.MaxZoom on the painted maps), or further in where the Close zoom level lies
-- beyond it, so it can be reached.
local function maxZoom(): number
	local paints = mode == "houses" or mode == "terrain"
	local limit = if paints then MapConfig.Paint.MaxZoom else MapConfig.View.MaxZoom
	return math.max(limit, wideZoom() * MapConfig.Zoom.Close, minZoom())
end

--[[
	One axis of clampOffset: the uncovered map area from `near` to `far` (screen px) showing map
	units [low, high] of the frame at zoom `z`. The two limits are the offsets that put the frame's
	near edge (low) and its far edge (high) on the area's edges. Keeping the offset between them
	keeps a frame larger than the area covering it (no empty sea in view), and a smaller one wholly
	inside it (free to slide, never off the screen).
]]
local function clampAxis(value: number, near: number, far: number, low: number, high: number, z: number): number
	local nearEdge = near - low * z
	local farEdge = far - high * z
	return math.clamp(value, math.min(nearEdge, farEdge), math.max(nearEdge, farEdge))
end

-- The canvas offset that keeps the view within the frame at zoom `z` (see clampAxis).
local function clampOffset(value: Vector2, z: number): Vector2
	local size = viewSize()
	local bounds = MapConfig.View.Bounds
	return Vector2.new(
		clampAxis(value.X, insets.left, size.X - insets.right, bounds.minX, bounds.maxX, z),
		clampAxis(value.Y, insets.top, size.Y - insets.bottom, bounds.minY, bounds.maxY, z)
	)
end

local function clampView()
	zoom = math.clamp(zoom, minZoom(), maxZoom())
	offset = clampOffset(offset, zoom)
end

-- Draws only the tiles on or near the screen (within half a tile, so none pops in while panning).
local function cullTiles(origin: Vector2)
	local size = viewSize()
	for _, tile in tiles do
		local marginX, marginY = (tile.maxX - tile.minX) / 2, (tile.maxY - tile.minY) / 2
		local visible = origin.X + (tile.minX - marginX) * zoom < size.X
			and origin.X + (tile.maxX + marginX) * zoom > 0
			and origin.Y + (tile.minY - marginY) * zoom < size.Y
			and origin.Y + (tile.maxY + marginY) * zoom > 0
		tile.political.Visible = visible
		tile.detail.Visible = visible
	end
end

local function applyView()
	clampView()
	-- The land and the canvas of borders and labels are placed alike (GUI offsets are whole
	-- pixels), so the colours move as one with everything drawn over them.
	local origin = Vector2.new(math.round(offset.X), math.round(offset.Y))
	local position = UDim2.fromOffset(origin.X, origin.Y)
	local size = UDim2.fromOffset(math.round(MAP_WIDTH * zoom), math.round(MAP_HEIGHT * zoom))
	for _, frame in { detailLayer, fillsLayer, paintLayer, canvas } do
		frame.Position = position
		frame.Size = size
	end
	cullTiles(origin)
	styleForZoom()
	if painted then
		paintView()
	end
end

-- The map point at the middle of the uncovered map area.
local function viewCentre(): Vector2
	return (visibleMiddle() - offset) / zoom
end

-- Shows map point `centre` in the middle of the map area at `newZoom` (then kept in the frame).
local function setView(centre: Vector2, newZoom: number)
	zoom = newZoom
	offset = visibleMiddle() - centre * newZoom
	applyView()
end

-- Zooms by `factor`, keeping the map point under `anchor` (container-local virtual px) fixed.
local function zoomAt(factor: number, anchor: Vector2)
	local mapPoint = (anchor - offset) / zoom
	zoom = math.clamp(zoom * factor, minZoom(), maxZoom())
	offset = anchor - mapPoint * zoom
	applyView()
end

local function toLocal(screenPosition: Vector3 | Vector2): Vector2
	return (Vector2.new(screenPosition.X, screenPosition.Y) - container.AbsolutePosition) / options.getScale()
end

local function mapPointAt(screenPosition: Vector3 | Vector2): Vector2
	return (toLocal(screenPosition) - offset) / zoom
end

-- Whether a point of the map area lies under one of the panels laid over it.
local function underPanels(point: Vector2): boolean
	local size = viewSize()
	return point.X < insets.left or point.Y < insets.top or point.X > size.X - insets.right or point.Y > size.Y - insets.bottom
end

local function boundsCentre(): Vector2
	local bounds = MapConfig.View.Bounds
	return Vector2.new((bounds.minX + bounds.maxX) / 2, (bounds.minY + bounds.maxY) / 2)
end

-- Camera motion ----------------------------------------------------------------------------------

local function stopCamera()
	flight = nil
	wheelTarget = nil
	local connection = cameraConnection
	if connection then
		connection:Disconnect()
		cameraConnection = nil
	end
end

-- One frame of the running flight or wheel glide; disconnects when the motion has ended.
local function stepCamera(deltaTime: number)
	local current = flight
	local target = wheelTarget
	if current then
		current.elapsed += deltaTime
		local t = math.clamp(current.elapsed / current.duration, 0, 1)
		if t >= 1 then
			flight = nil
			setView(current.toCentre, current.toZoom)
		else
			local eased = 1 - (1 - t) ^ 3 -- ease-out cubic
			local logZoom = math.log(current.fromZoom) + (math.log(current.toZoom) - math.log(current.fromZoom)) * eased
			setView(current.fromCentre:Lerp(current.toCentre, eased), math.exp(logZoom))
		end
	elseif target then
		-- The zoom range moves when the map area changes size: the target follows it, so the
		-- glide always arrives.
		target = math.clamp(target, minZoom(), maxZoom())
		wheelTarget = target
		-- Exponential approach in log-zoom, keeping the map point under the pointer.
		local share = 1 - math.exp(-deltaTime / MapConfig.Camera.WheelSmoothing)
		local nextZoom = math.exp(math.log(zoom) + (math.log(target) - math.log(zoom)) * share)
		if math.abs(math.log(target / nextZoom)) < 1e-3 then
			nextZoom = target
			wheelTarget = nil
		end
		zoom = nextZoom
		offset = wheelAnchor - wheelPoint * zoom
		applyView()
	end
	if flight == nil and wheelTarget == nil then
		stopCamera()
	end
end

local function startCamera()
	if cameraConnection == nil then
		cameraConnection = RunService.RenderStepped:Connect(stepCamera)
	end
end

--[[
	Flies the view to map point `centre` at `targetZoom` over `duration` seconds (ease-out cubic,
	the zoom in log space), stopping any other camera motion. The target is first limited to what
	the frame allows, so the flight ends where it aims. A duration of zero jumps there, and so does
	a flight to where the view already is.
]]
local function flyTo(centre: Vector2, targetZoom: number, duration: number)
	stopCamera()
	local toZoom = math.clamp(targetZoom, minZoom(), maxZoom())
	local half = visibleMiddle()
	local toCentre = (half - clampOffset(half - centre * toZoom, toZoom)) / toZoom
	local already = math.abs(toZoom - zoom) < 1e-6 and (toCentre - viewCentre()).Magnitude < 1e-3
	if duration <= 0 or already then
		setView(toCentre, toZoom)
		return
	end
	flight = { fromCentre = viewCentre(), toCentre = toCentre, fromZoom = zoom, toZoom = toZoom, duration = duration, elapsed = 0 }
	startCamera()
end

-- A mouse wheel notch (+1 in, -1 out): the target zoom moves by WheelStep, anchored at the map
-- point under `anchor`; the view glides there (WheelSmoothing).
local function wheelZoom(notches: number, anchor: Vector2)
	flight = nil
	local settings = MapConfig.Camera
	local target = math.clamp((wheelTarget or zoom) * settings.WheelStep ^ notches, minZoom(), maxZoom())
	wheelAnchor = anchor
	wheelPoint = (anchor - offset) / zoom
	if settings.WheelSmoothing <= 0 then
		stopCamera()
		zoom = target
		offset = anchor - wheelPoint * zoom
		applyView()
		return
	end
	wheelTarget = target
	startCamera()
end

-- The + and - buttons: one ButtonStep about the middle of the view, building on a step still
-- under way so that quick clicks add up.
local function zoomStep(direction: number)
	local current = flight
	local fromZoom = if current then current.toZoom else zoom
	local centre = if current then current.toCentre else viewCentre()
	local step = MapConfig.Camera.ButtonStep
	flyTo(centre, if direction > 0 then fromZoom * step else fromZoom / step, MapConfig.Camera.ButtonTime)
end

-- The map area changed size (the panel was hidden or shown, the window resized): the map point
-- in the middle stays there. The wide view stays wide and all of Westeros stays whole; any other
-- zoom is kept, unless it is now below the view of all Westeros.
local function onResize()
	local size = viewSize()
	local previous = lastSize
	local wasOpen = math.abs(zoom - lastOpen) < 1e-6
	local wasWhole = math.abs(zoom - lastWhole) < 1e-6
	local middle = (lastMiddle - offset) / zoom
	local previousOpen, previousWhole = lastOpen, lastWhole
	lastSize, lastMiddle, lastOpen, lastWhole = size, visibleMiddle(), openZoom(), wholeZoom()
	-- A flight on its way to one of the two views ends at that view's new zoom.
	local current = flight
	if current then
		if math.abs(current.toZoom - previousOpen) < 1e-6 then
			current.toZoom = lastOpen
		elseif math.abs(current.toZoom - previousWhole) < 1e-6 then
			current.toZoom = lastWhole
		end
	end
	if previous.X <= 0 or previous.Y <= 0 then
		setView(boundsCentre(), openZoom())
		return
	end
	setView(middle, if wasOpen then openZoom() elseif wasWhole then wholeZoom() else math.max(zoom, minZoom()))
end

-- Flies to the view the screen opens on, centred on `point` (else on Westeros).
function MapController.showWide(point: Vector2?)
	flyTo(point or boundsCentre(), openZoom(), MapConfig.Camera.FlyTime)
end

-- The [ ] button: all of Westeros at once, and again to go back to the opening view where it was.
function MapController.toggleView()
	local current = flight
	if (if current then current.toZoom else zoom) <= wholeZoom() * 1.001 then
		MapController.showWide(wideCentre)
	else
		wideCentre = viewCentre()
		flyTo(boundsCentre(), wholeZoom(), MapConfig.Camera.FlyTime)
	end
end

-- Flies to a map point, zooming in to at least Camera.FocusZoom unless a zoom is given.
local function focusPoint(point: Vector2, targetZoom: number?)
	flyTo(point, targetZoom or math.max(zoom, MapConfig.Camera.FocusZoom * wideZoom()), MapConfig.Camera.FlyTime)
end

-- Flies to a province; `targetZoom` is in pixels per map unit.
function MapController.focusProvince(provinceId: string, targetZoom: number?)
	local definition = Content.provinces[provinceId]
	if not definition then
		return
	end
	focusPoint(Vector2.new(definition.position.x, definition.position.y), targetZoom)
end

-- The first view of a campaign: a flight to the house seat at Camera.StartZoom.
function MapController.focusStart(provinceId: string)
	MapController.focusProvince(provinceId, MapConfig.Camera.StartZoom * openZoom())
end

-- Centres the view on an army (where it is today, also on the road).
function MapController.focusArmy(armyId: string)
	local point = ArmyLayer.pointOf(armyId)
	if point then
		focusPoint(point, nil)
	end
end

-- The zoom level of the view: "political", "blend", "atlas" or "close" (MapConfig.level).
function MapController.zoomLevel(): MapConfig.ZoomLevel
	return MapConfig.level(relativeZoom())
end

-- How far the atlas look has faded in, from 0 to 1 (always 0 in the data modes).
function MapController.blend(): number
	return currentBlend()
end

-- Input ------------------------------------------------------------------------------------------

local beginDrag: (input: InputObject, onLocation: boolean?) -> ()

-- Pointer travel of the current or last press, in virtual px. A press that moved at least
-- Camera.ClickSlop is a drag: releasing it over a token or a holding icon (which moved along with
-- the map) must not count as a click on it. A press joined by a second finger is never a click.
local pressTravel = 0

local function wasClick(): boolean
	return pressTravel < MapConfig.Camera.ClickSlop
end

-- A right-click (mouse button 2) gives an order at the pointer: the province under it, if land.
-- Other inputs are ignored. Touch has no right-click; the army panel's Move button covers it.
local function rightClick(input: InputObject)
	if input.UserInputType ~= Enum.UserInputType.MouseButton2 then
		return
	end
	local point = mapPointAt(input.Position)
	local sub = subAt(point.X, point.Y)
	if sub then
		options.onCommand(sub.data.provinceId, point)
	end
end

local function bindInput(dragCatcher: TextButton)
	local dragging = false
	local dragInput: InputObject? = nil
	local otherTouch: InputObject? = nil -- a second finger pressed on the map while dragging
	local resync = false -- the dragging finger's next move only sets lastPosition (after a pinch)
	local lastPosition = Vector2.zero
	local pinching = false
	local pinchStartZoom = zoom
	local pinchMidpoint: Vector2? = nil -- container-local, for the two-finger pan
	local pressedLocation = false -- the press started on a location icon, which selects on its own

	beginDrag = function(input: InputObject, onLocation: boolean?)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			if dragging then
				if input.UserInputType == Enum.UserInputType.Touch and input ~= dragInput and otherTouch == nil then
					-- A second finger: the start of a pinch, not a tap. It takes over the drag if
					-- the first finger lifts first.
					otherTouch = input
					pressTravel = math.huge
				end
				return
			end
			stopCamera() -- grabbing the map stops a flight or a wheel glide
			dragging = true
			dragInput = input
			resync = false
			lastPosition = Vector2.new(input.Position.X, input.Position.Y)
			pressTravel = 0
			pressedLocation = onLocation == true
			if input.UserInputType == Enum.UserInputType.Touch then
				local point = mapPointAt(input.Position)
				setHover(subAt(point.X, point.Y))
			end
		end
	end
	dragCatcher.InputBegan:Connect(function(input)
		beginDrag(input, false)
		rightClick(input)
	end)

	UserInputService.InputChanged:Connect(function(input)
		if dragging and not pinching then
			local isMouse = input.UserInputType == Enum.UserInputType.MouseMovement and dragInput
				and dragInput.UserInputType == Enum.UserInputType.MouseButton1
			if isMouse or input == dragInput then
				local position = Vector2.new(input.Position.X, input.Position.Y)
				if resync then
					resync = false
				else
					local delta = (position - lastPosition) / options.getScale()
					pressTravel += delta.Magnitude
					offset += delta
					applyView()
					if wheelTarget then
						-- A wheel glide under way follows the drag: it zooms about the pointer,
						-- keeping the map point now under it.
						wheelAnchor += delta
						wheelPoint = (wheelAnchor - offset) / zoom
					end
				end
				lastPosition = position
			end
		elseif input.UserInputType == Enum.UserInputType.MouseMovement and pointerInside then
			local point = mapPointAt(input.Position)
			setHover(subAt(point.X, point.Y))
			if not overLocation then
				Tooltip.refresh(dragCatcher)
			end
		end
		if input.UserInputType == Enum.UserInputType.MouseWheel and pointerInside and not options.isBlocked() and not underPanels(toLocal(input.Position)) then
			wheelZoom(if input.Position.Z > 0 then 1 else -1, toLocal(input.Position))
		end
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then
			setHover(nil) -- touch has no hover: the highlight lasts only while a finger is down
		end
		if input == otherTouch then
			otherTouch = nil
			return
		end
		if not dragging then
			return
		end
		if input == dragInput or (input.UserInputType == Enum.UserInputType.MouseButton1 and dragInput
			and dragInput.UserInputType == Enum.UserInputType.MouseButton1) then
			local other = otherTouch
			if other then
				-- The first finger lifted while a second one is still down: that one pans on.
				otherTouch = nil
				dragInput = other
				resync = true
				return
			end
			dragging = false
			dragInput = nil
			if wasClick() and not pinching and not pressedLocation then
				-- A click selects the province under the pointer; the sea clears the selection.
				local point = mapPointAt(input.Position)
				local sub = subAt(point.X, point.Y)
				options.onSelect(if sub then sub.data.provinceId else nil, point)
			end
		end
	end)

	-- Two fingers: the zoom follows the pinch about the fingers' midpoint, and the map follows the
	-- midpoint as it moves (two-finger pan). When the pinch ends, the finger still down drags on.
	UserInputService.TouchPinch:Connect(function(positions, pinchScale, _velocity, state)
		if (not pointerInside or options.isBlocked()) and state == Enum.UserInputState.Begin then
			return
		end
		if state == Enum.UserInputState.Begin then
			stopCamera()
			setHover(nil)
			pinching = true
			pressTravel = math.huge -- a pinch is never a click
			pinchStartZoom = zoom
			pinchMidpoint = if #positions >= 2 then toLocal((positions[1] + positions[2]) / 2) else nil
		elseif state == Enum.UserInputState.Change and pinching then
			local anchor = viewSize() / 2
			if #positions >= 2 then
				anchor = toLocal((positions[1] + positions[2]) / 2)
				local previous = pinchMidpoint
				if previous then
					offset += anchor - previous
				end
				pinchMidpoint = anchor
			end
			zoomAt((pinchStartZoom * pinchScale) / zoom, anchor)
		elseif state == Enum.UserInputState.End or state == Enum.UserInputState.Cancel then
			if pinching then
				-- The finger still down moved during the pinch: its next move starts the drag afresh.
				resync = true
			end
			pinching = false
			pinchMidpoint = nil
		end
	end)

	container.MouseEnter:Connect(function()
		pointerInside = true
	end)
	container.MouseLeave:Connect(function()
		pointerInside = false
		setHover(nil)
		Tooltip.refresh(dragCatcher)
	end)
	container.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then
			pointerInside = true
		end
	end)

	Tooltip.bind(dragCatcher, subTooltip)
end

-- Construction -----------------------------------------------------------------------------------

-- A view of one tile: its camera looks straight down on exactly the tile's rectangle, for good.
local function tileView(name: string, minX: number, minY: number, maxX: number, maxY: number, parent: Instance): ViewportFrame
	local view = UI.create("ViewportFrame", {
		Name = name,
		Position = scalePosition(minX, minY),
		Size = UDim2.fromScale((maxX - minX) / MAP_WIDTH, (maxY - minY) / MAP_HEIGHT),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Parent = parent,
	})
	FlatTriangles.setupViewport(view)
	local camera = Instance.new("Camera")
	camera.FieldOfView = FIELD_OF_VIEW
	camera.CFrame = FlatTriangles.topDownCFrame((minX + maxX) / 2, (minY + maxY) / 2, 1, maxY - minY, FIELD_OF_VIEW)
	camera.Parent = view
	view.CurrentCamera = camera
	return view
end

local function buildTiles()
	local grid = MapConfig.Tiles
	local width, height = MAP_WIDTH / grid.columns, MAP_HEIGHT / grid.rows
	for row = 0, grid.rows - 1 do
		for column = 0, grid.columns - 1 do
			local minX, minY = column * width - grid.overlap, row * height - grid.overlap
			local maxX, maxY = (column + 1) * width + grid.overlap, (row + 1) * height + grid.overlap
			local name = `Tile_{column}_{row}`
			table.insert(tiles, {
				minX = minX,
				minY = minY,
				maxX = maxX,
				maxY = maxY,
				political = tileView(name, minX, minY, maxX, maxY, fillsLayer),
				detail = tileView(name, minX, minY, maxX, maxY, detailLayer),
			})
		end
	end
end

-- The triangles of a flat list that reach into a tile.
local function trianglesIn(tile: { minX: number, minY: number, maxX: number, maxY: number }, triangles: { number }): { number }
	local reached: { number } = {}
	for i = 1, #triangles - 5, 6 do
		local ax, ay, bx, by, cx, cy = triangles[i], triangles[i + 1], triangles[i + 2], triangles[i + 3], triangles[i + 4], triangles[i + 5]
		if math.max(ax, bx, cx) >= tile.minX and math.min(ax, bx, cx) <= tile.maxX and math.max(ay, by, cy) >= tile.minY and math.min(ay, by, cy) <= tile.maxY then
			for _, value in { ax, ay, bx, by, cx, cy } do
				table.insert(reached, value)
			end
		end
	end
	return reached
end

-- Draws the small terrain marks over the land, in both looks. They are part of the tile pictures,
-- so they cost nothing while the map moves.
local function addMarks()
	local triangles = TerrainMarks.triangles()
	for _, tile in tiles do
		local reached = trianglesIn(tile, triangles)
		if #reached > 0 then
			for _, view in { tile.political, tile.detail } do
				local parts: { WedgePart } = {}
				FlatTriangles.addList(parts, reached, 1, MapConfig.Ink)
				local model = Instance.new("Model")
				model.Name = "Marks"
				for _, part in parts do
					part.Transparency = MapConfig.MarkTransparency
				end
				FlatTriangles.parentAll(parts, model)
				model.Parent = view
			end
		end
	end
end

-- Draws one sub-territory or feature (its outlines triangulated once) into every tile it reaches,
-- in both looks, and collects its wedges for repainting.
local function addLand(id: string, paths: { Polygon.Path }, color: Color3, atlasColor: Color3, wedges: { WedgePart }, detailWedges: { WedgePart })
	local triangles: { number } = {}
	for _, path in paths do
		for _, value in Polygon.triangulate(path) do
			table.insert(triangles, value)
		end
	end
	for _, tile in tiles do
		local reached = trianglesIn(tile, triangles)
		if #reached > 0 then
			for _, look in { { view = tile.political, color = color, into = wedges }, { view = tile.detail, color = atlasColor, into = detailWedges } } do
				local parts: { WedgePart } = {}
				FlatTriangles.addList(parts, reached, 0, look.color)
				local model = Instance.new("Model")
				model.Name = id
				FlatTriangles.parentAll(parts, model)
				model.Parent = look.view
				for _, part in parts do
					table.insert(look.into, part)
				end
			end
		end
	end
end

-- The political and atlas pictures: the same triangles, in each look's colours.
local function buildFills()
	buildTiles()
	for _, sub in subs do
		addLand(sub.data.id, sub.data.paths, sub.color, sub.detail, sub.wedges, sub.detailWedges)
	end
	for _, feature in MapData.specialFeatures do
		local color = MapConfig.FeatureColors[feature.id] or fromHex(feature.color)
		local fill: FeatureFill = { color = color, terrainColor = MapConfig.featureColor(feature.id), shown = color, wedges = {} }
		addLand(feature.id, feature.paths, color, color, fill.wedges, fill.wedges)
		table.insert(featureFills, fill)
	end
	addMarks()
end

local function buildBorders()
	duchyBorderLayer = layer("DuchyBorders", 1)
	duchyBorderLayer.Visible = false
	for _, provinceId in Content.provinceIds do
		for _, path in provinceOutlines[provinceId] or {} do
			outline(duchyBorderLayer, path, MapConfig.DuchyBorder)
		end
	end
	for _, barrier in MapData.barriers do
		for _, path in provinceOutlines[barrier[1]] do
			for _, run in Polygon.sharedRuns(path, provinceOutlines[barrier[2]], 2) do
				outline(duchyBorderLayer, run, MapConfig.Barrier, true)
			end
		end
	end
	featureBorderLayer = layer("FeatureBorders", 2)
	for _, feature in MapData.specialFeatures do
		for _, path in feature.paths do
			outline(featureBorderLayer, path, MapConfig.FeatureBorder)
		end
	end
	paintedBorderLayer = layer("PaintedBorders", 3)
	paintedBorderLayer.Visible = false
	PaintedBorders.mount(paintedBorderLayer, provinceOutlines)
	regionBorderLayer = layer("RegionBorders", 3)
	for _, region in MapData.regions do
		for _, path in region.paths do
			outline(regionBorderLayer, path, MapConfig.RegionBorder)
		end
	end
	-- The atlas look's outlines: every region in its ruling house's colour (shown instead of the
	-- black borders from the middle of the blend zone).
	kingdomBorderLayer = layer("KingdomBorders", 3)
	kingdomBorderLayer.Visible = false
	local border = MapConfig.Atlas.KingdomBorder
	for _, region in MapData.regions do
		local style = { color = regionColors[region.id]:Lerp(MapConfig.Ink, border.darken), thickness = border.thickness }
		for _, path in region.paths do
			outline(kingdomBorderLayer, path, style)
		end
	end
	local glowLayer = layer("RegionGlow", 4)
	local hoverBorder = MapConfig.Atlas.KingdomHover
	for _, region in MapData.regions do
		local glow = UI.create("Frame", {
			Name = `Glow_{region.id}`,
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Visible = false,
			Parent = glowLayer,
		})
		for _, path in region.paths do
			outline(glow, path, MapConfig.RegionGlow)
		end
		for _, path in region.paths do
			outline(glow, path, MapConfig.RegionGlowCore)
		end
		glowByRegion[region.id] = glow
		-- The atlas look's hover outline, in the house colour.
		local hover = UI.create("Frame", {
			Name = `KingdomHover_{region.id}`,
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Visible = false,
			Parent = glowLayer,
		})
		local style = { color = regionColors[region.id]:Lerp(MapConfig.Ink, hoverBorder.darken), thickness = hoverBorder.thickness }
		for _, path in region.paths do
			outline(hover, path, style)
		end
		kingdomHoverByRegion[region.id] = hover
	end
	conquestLayer = layer("Conquests", 4)
	mineLayer = layer("OwnProvinces", 5)
	paintedHoverLayer = layer("PaintedHover", 5)
	selectionLayer = layer("Selection", 6)
end

-- A map label with a halo; returns the label and its halo (UIStroke).
local function textLabel(props: { [string]: any }, halo: Color3): (TextLabel, UIStroke)
	local label = UI.create("TextLabel", {
		BackgroundTransparency = 1,
		AutomaticSize = Enum.AutomaticSize.XY,
		Size = UDim2.fromOffset(0, 0),
		FontFace = props.FontFace or Fonts.Heading,
		TextColor3 = props.TextColor3,
		TextSize = props.TextSize or 14,
		Text = props.Text,
		Name = props.Name,
		LayoutOrder = props.LayoutOrder or 0,
		Parent = props.Parent,
	})
	local stroke = UI.create("UIStroke", {
		Color = halo,
		Thickness = props.HaloThickness or 1.5,
		Transparency = MapConfig.HaloTransparency,
		LineJoinMode = Enum.LineJoinMode.Round,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
		Parent = label,
	})
	table.insert(mapNames, { label = label, halo = stroke, color = props.TextColor3, haloColor = halo, thickness = stroke.Thickness })
	return label, stroke
end

-- Where a duchy's name goes: the middle of its largest piece, or above the holding's icon when
-- that would cover it.
local function duchySpot(provinceId: string): (Vector2, boolean)
	local largest, area = nil :: Polygon.Path?, 0
	for _, sub in subsByProvince[provinceId] or {} do
		for _, path in sub.data.paths do
			local own = Polygon.area(path)
			if own > area then
				largest, area = path, own
			end
		end
	end
	local x, y = 0, 0
	if largest then
		x, y = Polygon.centroid(largest)
	end
	local spot = Vector2.new(x, y)
	for _, location in MapData.locations do
		if location.provinceId == provinceId and (Vector2.new(location.x, location.y) - spot).Magnitude < MapConfig.DuchyTextClearance then
			return Vector2.new(location.x, location.y), true
		end
	end
	return spot, false
end

-- A realm or duchy name as the map letters it: capitals, with a leading "THE" on its own line so
-- the name is narrower than the land under it.
local function mapName(name: string): string
	return (string.gsub(string.upper(name), "^THE ", "THE\n"))
end

local function buildLabels()
	local labelLayer = layer("Labels", 9)
	for _, feature in MapData.specialFeatures do
		local spot = feature.label
		if spot then
			local fill = MapConfig.FeatureColors[feature.id] or fromHex(feature.color)
			local textColor, halo = MapConfig.contrast(fill)
			local label = textLabel({ Name = `Feature_{feature.id}`, Text = string.upper(feature.name), TextColor3 = textColor, Parent = labelLayer }, halo)
			label.AnchorPoint = Vector2.new(0.5, 0.5)
			label.Position = scalePosition(spot.x, spot.y)
			table.insert(featureLabels, { label = label })
		end
	end
	-- One name per great realm: in the middle of its land, or where MapData puts it when the realm
	-- is scattered (islands) or the middle falls outside it.
	for _, region in MapData.regions do
		local house = houses[region.houseId]
		local area, largest, largestArea = 0, nil :: Polygon.Path?, 0
		for _, path in region.paths do
			local own = Polygon.area(path)
			area += own
			if own > largestArea then
				largest, largestArea = path, own
			end
		end
		local spot: MapData.Point? = region.label or (house and house.label)
		if largest and largestArea >= MapConfig.RealmNameOnLargestShare * area then
			local x, y = Polygon.centroid(largest)
			if Polygon.contains(largest, x, y) then
				spot = { x = x, y = y }
			end
		end
		if spot then
			local textColor, halo = MapConfig.contrast(regionColors[region.id])
			local name = mapName(MapConfig.RealmNames[region.id] or region.name)
			local label, stroke = textLabel({ Name = `RealmLabel_{region.id}`, Text = name, TextColor3 = textColor, HaloThickness = 2, Parent = labelLayer }, halo)
			label.AnchorPoint = Vector2.new(0.5, 0.5)
			label.Position = scalePosition(spot.x, spot.y)
			table.insert(realmLabels, { label = label, halo = stroke, size = math.sqrt(area), houseId = region.houseId })
		end
	end
	duchyLabelLayer = layer("DuchyLabels", 9)
	duchyLabelLayer.Visible = false
	for _, provinceId in Content.provinceIds do
		local spot, overIcon = duchySpot(provinceId)
		local label = textLabel({
			Name = `DuchyLabel_{provinceId}`,
			Text = mapName(Content.provinces[provinceId].name),
			TextColor3 = MapConfig.Ink,
			HaloThickness = 1.5,
			Parent = duchyLabelLayer,
		}, MapConfig.Paper)
		label.AnchorPoint = Vector2.new(0.5, if overIcon then 1 else 0.5)
		local shift = MapConfig.DuchyNameShift[provinceId] or 0
		label.Position = scalePosition(spot.X + shift, spot.Y) + UDim2.fromOffset(0, if overIcon then -(MapConfig.IconSize // 2 + 1) else 0)
		table.insert(duchyLabels, label)
	end
end

local function locationTooltip(location: MapData.Location): string
	local provinceId = location.provinceId
	local details = if provinceId then provinceLines(provinceId) else nil
	local title = `<b>{Format.escape(location.name)}</b>`
	return if details then `{title}\n{details}` else title
end

local function buildLocations()
	local locationLayer = layer("Locations", 8)
	for _, location in MapData.locations do
		local provinceId = location.provinceId
		local button = UI.create("TextButton", {
			Name = if provinceId then `Province_{provinceId}` else `Location_{location.id}`,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = scalePosition(location.x, location.y),
			Size = UDim2.fromOffset(MapConfig.IconSize, MapConfig.IconSize),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 1,
			Parent = locationLayer,
		})
		local icon = UI.create("Frame", { Name = "Icon", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 1, Parent = button })
		MapIcons.build(icon, location.type, MapConfig.Ink, MapConfig.Paper)
		-- A gold ring marks a gate castle: enemies cannot pass it until they take it.
		local province = provinceId and Content.provinces[provinceId]
		if province and province.gate and location.name == province.holding.name then
			local ring = UI.create("Frame", {
				Name = "GateRing",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.new(1, 14, 1, 14),
				BackgroundTransparency = 1,
				Active = false,
				Parent = button,
			})
			UI.create("UICorner", { CornerRadius = UDim.new(1, 0), Parent = ring })
			UI.stroke(ring, Colors.Gold, 2.5)
		end
		local label = textLabel({
			Name = "Label",
			Text = location.name,
			TextSize = MapConfig.LocationTextSize,
			FontFace = Fonts.Serif,
			TextColor3 = MapConfig.Ink,
			HaloThickness = 1.2,
			Parent = button,
		}, MapConfig.Paper)
		label.AnchorPoint = Vector2.new(0.5, 0)
		label.Position = UDim2.new(0.5, 0, 1, 1)
		label.ZIndex = 4
		-- Military mode only: the province's garrison, under the icon (and its name when shown).
		local garrison: TextLabel? = nil
		if provinceId then
			local garrisonLabel = textLabel({
				Name = "Garrison",
				Text = "",
				TextSize = MapConfig.GarrisonTextSize,
				FontFace = Fonts.BodyBold,
				TextColor3 = MapConfig.Ink,
				HaloThickness = 1.2,
				Parent = button,
			}, MapConfig.Paper)
			garrisonLabel.AnchorPoint = Vector2.new(0.5, 0)
			garrisonLabel.Position = UDim2.new(0.5, 0, 1, 1)
			garrisonLabel.ZIndex = 4
			garrisonLabel.Visible = false
			garrison = garrisonLabel
		end

		button.InputBegan:Connect(function(input)
			beginDrag(input, true)
			if provinceId and input.UserInputType == Enum.UserInputType.MouseButton2 then
				options.onCommand(provinceId)
			elseif not provinceId then
				rightClick(input)
			end
		end)
		button.MouseEnter:Connect(function()
			overLocation = button
		end)
		button.MouseLeave:Connect(function()
			if overLocation == button then
				overLocation = nil
			end
		end)
		button.Activated:Connect(function()
			if provinceId and wasClick() then
				options.onSelect(provinceId)
			end
		end)
		Tooltip.bind(button, function()
			return locationTooltip(location)
		end)
		local repeatsDuchy = false
		if provinceId and location.name == Content.provinces[provinceId].name then
			local spot, overIcon = duchySpot(provinceId)
			repeatsDuchy = overIcon and spot.X == location.x and spot.Y == location.y
		end
		table.insert(locations, { button = button, label = label, garrison = garrison, provinceId = provinceId, repeatsDuchy = repeatsDuchy })
	end
end

-- Army tokens and routes, drawn by UI/ArmyLayer on canvas layers above the labels.
local function buildArmies()
	ArmyLayer.mount({
		store = options.store,
		layer = layer,
		scalePosition = scalePosition,
		beginDrag = function(input: InputObject, onLocation: boolean?)
			beginDrag(input, onLocation)
		end,
		commandArmy = function(armyId: string)
			options.onCommandArmy(armyId)
		end,
		hover = function(button: TextButton, inside: boolean)
			if inside then
				overLocation = button
			elseif overLocation == button then
				overLocation = nil
			end
		end,
		onSelectArmy = function(armyId: string)
			if wasClick() then
				options.onSelectArmy(armyId)
			end
		end,
	})
end

-- Overlay ----------------------------------------------------------------------------------------

local function legendRow(text: string, color: Color3, order: number, parent: Instance?)
	local row = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = order, Parent = parent or legend })
	local swatch = UI.create("Frame", {
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Size = UDim2.fromOffset(12, 12),
		Position = UDim2.fromOffset(0, 2),
		Parent = row,
	})
	UI.corner(swatch, 3)
	UI.stroke(swatch, Colors.Ink, 1, 0.5)
	local label = UI.label({ text = text, size = Theme.TextSize.Small, color = Colors.Ink, parent = row, height = 16 })
	label.Position = UDim2.fromOffset(18, 0)
	label.Size = UDim2.new(1, -18, 1, 0)
end

local function rebuildLegend()
	for _, child in legend:GetChildren() do
		if child:IsA("Frame") or child:IsA("TextLabel") then
			child:Destroy()
		end
	end
	if mode == "houses" then
		UI.label({ text = "The great realms, one colour each. Zoom in to see their duchies.", size = Theme.TextSize.Small, wrap = true, color = Colors.Ink, order = 1, parent = legend })
	elseif mode == "realm" then
		UI.label({ text = "Colour shows the house that holds each province today.", size = Theme.TextSize.Small, wrap = true, color = Colors.Ink, order = 1, parent = legend })
	elseif mode == "relations" then
		legendRow("Your house", Colors.Gold, 1)
		legendRow("Friendly (+100)", Theme.relationColor(100), 2)
		legendRow("Neutral (0)", Theme.relationColor(0), 3)
		legendRow("Hostile (-100)", Theme.relationColor(-100), 4)
	elseif mode == "wealth" then
		legendRow("Poor", MapConfig.WealthPoor, 1)
		legendRow(`Rich ({Format.gold(maxIncome)} gold/month)`, MapConfig.WealthRich, 2)
	elseif mode == "military" then
		legendRow("Few men", MapConfig.MenFew, 1)
		legendRow(`Many men ({Format.troops(maxMen)})`, MapConfig.MenMany, 2)
		UI.label({ text = "Men present: the garrison plus the armies standing in the province. Zoom in to read each garrison.", size = Theme.TextSize.Small, wrap = true, color = Colors.Ink, order = 3, parent = legend })
	else
		-- Terrain: a typical colour for each terrain type in two columns, then the regional looks.
		local grid = UI.create("Frame", {
			Name = "TerrainTypes",
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 1,
			Parent = legend,
		})
		UI.create("UIGridLayout", {
			CellSize = UDim2.new(0.5, -3, 0, 16),
			CellPadding = UDim2.fromOffset(6, 3),
			SortOrder = Enum.SortOrder.LayoutOrder,
			Parent = grid,
		})
		for index, terrain in Content.raw.terrains do
			legendRow(terrain.name, MapConfig.TerrainSwatch[terrain.id] or Theme.fromRGB(terrain.color), index, grid)
		end
		for index, extra in MapConfig.TerrainLegendExtras do
			legendRow(extra.label, extra.color, 1 + index)
		end
	end
	UI.label({ text = "Gold outlines: your provinces (thin), the selection (thick).", size = Theme.TextSize.Small, wrap = true, color = Colors.InkMuted, order = 99, parent = legend })
end

local function setDuchyBordersVisible(visible: boolean)
	duchyBordersVisible = visible
	updateBorders()
	if painted then
		PaintedBorders.update(realmSide, visible)
	end
	bordersToggle.Text = if visible then "Duchy borders: on" else "Duchy borders: off"
	UI.setSelected(bordersToggle, visible)
end

local function buildOverlay()
	local modes = UI.create("Frame", {
		Name = "MapModes",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 10, 1, -10),
		Size = UDim2.fromOffset(204, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = Colors.Parchment,
		BackgroundTransparency = 0.05,
		Active = true, -- sink clicks so they do not reach the map underneath
		ZIndex = 20,
		Parent = container,
	})
	modesPanel = modes
	UI.corner(modes)
	UI.stroke(modes, Colors.ParchmentEdge)
	UI.padding(modes, 8)
	UI.list(modes, "vertical", 6)
	UI.sectionHeader("Map mode", 1, modes)

	local grid = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 96), LayoutOrder = 2, Parent = modes })
	UI.create("UIGridLayout", {
		CellSize = UDim2.new(0.5, -3, 0, 28),
		CellPadding = UDim2.fromOffset(6, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		Parent = grid,
	})
	local modeInfo: { { id: MapMode, label: string, tip: string } } = {
		{ id = "houses", label = "Houses", tip = "The great realms. Zoom in to see their duchies." },
		{ id = "realm", label = "Realm", tip = "Who holds each province today." },
		{ id = "relations", label = "Relations", tip = "How each owner regards your house." },
		{ id = "wealth", label = "Wealth", tip = "Monthly income of each province." },
		{ id = "terrain", label = "Terrain", tip = "The land itself. Terrain affects income, development cost and marching time." },
		{ id = "military", label = "Military", tip = "Men present in each province: its garrison and the armies standing there." },
	}
	for index, info in modeInfo do
		local button = UI.button({
			text = info.label,
			variant = "ghost",
			textSize = Theme.TextSize.Small,
			order = index,
			parent = grid,
			onActivated = function()
				MapController.setMode(info.id)
			end,
		})
		-- "Military" is also the name of a navigation tab: the name tells the two buttons apart.
		button.Name = `Mode_{info.id}`
		Tooltip.setText(button, info.tip)
		modeButtons[info.id] = button
	end

	bordersToggle = UI.button({
		text = "Duchy borders: on",
		variant = "ghost",
		textSize = Theme.TextSize.Small,
		size = UDim2.new(1, 0, 0, 26),
		order = 3,
		parent = modes,
		onActivated = function()
			setDuchyBordersVisible(not duchyBordersVisible)
		end,
	})
	Tooltip.setText(bordersToggle, "Show or hide the thin borders between duchies (seen zoomed in).")

	legend = UI.create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 4, Parent = modes })
	UI.list(legend, "vertical", 3)

	zoomBox = UI.create("Frame", {
		Name = "Zoom",
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -10, 1, -10),
		Size = UDim2.fromOffset(40, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		ZIndex = 20,
		Parent = container,
	})
	UI.list(zoomBox, "vertical", 6)
	local function zoomButton(text: string, tip: string, order: number, action: () -> ())
		local button = UI.button({ text = text, variant = "chrome", size = UDim2.fromOffset(40, 36), textSize = 20, order = order, parent = zoomBox, onActivated = action })
		Tooltip.setText(button, tip)
	end
	zoomButton("+", "Zoom in", 1, function()
		zoomStep(1)
	end)
	zoomButton("-", "Zoom out", 2, function()
		zoomStep(-1)
	end)
	zoomButton("[ ]", "All of Westeros, or back to the wide view", 3, function()
		MapController.toggleView()
	end)
end

local function indexData()
	for _, house in MapData.houses do
		houses[house.id] = house
	end
	for _, region in MapData.regions do
		regions[region.id] = region
		local house = Content.houses[region.houseId]
		regionColors[region.id] = MapConfig.RealmColors[region.id] or Theme.fromRGB(house.mapColor)
		-- The duchies of a realm take the shades in turn, in province id order.
		local count = 0
		for _, provinceId in Content.provinceIds do
			if Content.provinces[provinceId].regionId == region.id then
				duchyShade[provinceId] = MapConfig.DuchyShades[count % #MapConfig.DuchyShades + 1]
				count += 1
			end
		end
	end
	for _, data in MapData.subTerritories do
		local region = regions[data.regionId]
		local bounds = {}
		for index, path in data.paths do
			bounds[index] = Polygon.bounds(path)
		end
		local realm = regionColors[data.regionId]
		local sub: Sub = {
			data = data,
			region = region,
			color = realm,
			wedges = {},
			atlasColor = atlasColorOf(data),
			detail = shade(realm, duchyShade[data.provinceId] or 0),
			detailWedges = {},
			bounds = bounds,
		}
		table.insert(subs, sub)
		local list = subsByProvince[data.provinceId]
		if not list then
			list = {}
			subsByProvince[data.provinceId] = list
		end
		table.insert(list, sub)
		local inRegion = subsByRegion[data.regionId]
		if not inRegion then
			inRegion = {}
			subsByRegion[data.regionId] = inRegion
		end
		table.insert(inRegion, sub)
	end
	for _, provinceId in Content.provinceIds do
		local paths = {}
		for _, sub in subsByProvince[provinceId] or {} do
			for _, path in sub.data.paths do
				table.insert(paths, path)
			end
		end
		provinceOutlines[provinceId] = Polygon.unionOutline(paths)
	end
end

function MapController.mount(parent: Frame, mapOptions: Options)
	options = mapOptions
	indexData()
	container = UI.create("Frame", {
		Name = "Map",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = MapConfig.Sea,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Parent = parent,
	})
	-- The two looks of the land, each a map-sized frame moved with the canvas (see the header).
	detailLayer = UI.create("Frame", { Name = "DetailFills", BackgroundTransparency = 1, Visible = false, ZIndex = 1, Parent = container })
	fillsLayer = UI.create("Frame", { Name = "Fills", BackgroundTransparency = 1, ZIndex = 2, Parent = container })
	paintLayer = UI.create("Frame", { Name = "PaintedLand", BackgroundTransparency = 1, Visible = false, ZIndex = 3, Parent = container })
	PaintedLand.mount(paintLayer)

	local dragCatcher = UI.create("TextButton", {
		Name = "DragCatcher",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 4,
		Parent = container,
	})

	canvas = UI.create("Frame", {
		Name = "Canvas",
		Size = UDim2.fromOffset(MAP_WIDTH * zoom, MAP_HEIGHT * zoom),
		BackgroundTransparency = 1,
		ZIndex = 5,
		Parent = container,
	})

	buildFills()
	buildBorders()
	bindInput(dragCatcher)
	buildLabels()
	buildLocations()
	buildArmies()
	warLayer = layer("WarMarkers", 20)
	buildOverlay()

	container:GetPropertyChangedSignal("AbsoluteSize"):Connect(onResize)
	MapController.setMode("houses")
	-- The wide view, at once.
	lastSize, lastMiddle, lastOpen, lastWhole = viewSize(), visibleMiddle(), openZoom(), wholeZoom()
	flyTo(boundsCentre(), openZoom(), 0)
end

-- Puts the one map inside `parent`. On the home screen (`home`) it shows the realms, without its
-- map mode box.
function MapController.moveTo(parent: GuiObject, home: boolean)
	setHover(nil)
	onHome = home
	modesPanel.Visible = not home
	if home then
		MapController.setMode("houses")
	end
	container.Parent = parent
end

-- Panels lie over the map along its edges (screen px): the camera keeps to what is left, so the
-- land under them can be panned out. The zoom buttons move clear of them.
function MapController.setInsets(left: number, top: number, right: number, bottom: number)
	if insets.left == left and insets.top == top and insets.right == right and insets.bottom == bottom then
		return
	end
	insets.left, insets.top, insets.right, insets.bottom = left, top, right, bottom
	zoomBox.Position = UDim2.new(1, -10 - right, 1, -10 - bottom)
	onResize()
end

-- Looks at a house: its lands get a thick outline and the other realms fade (nil: back to normal,
-- with your own lands outlined).
function MapController.highlight(houseId: string?)
	if previewHouseId == houseId then
		return
	end
	previewHouseId = houseId
	for _, sub in subs do
		paint(sub.wedges, displayColor(sub))
		paint(sub.detailWedges, detailDisplayColor(sub))
	end
	styledZoom = -1 -- the realm names fade with their land
	styleForZoom()
	rebuildMine()
end

function MapController.setMode(newMode: MapMode)
	local centre = viewCentre()
	mode = newMode
	for id, button in modeButtons do
		UI.setSelected(button, id == mode)
	end
	recomputeMaxIncome()
	recomputeMen()
	rebuildLegend()
	recolorAll()
	recolorFeatures()
	rebuildMine()
	updateGarrisonLabels()
	-- The blend between the political and atlas looks depends on the mode.
	styleForZoom()
	-- The data modes do not zoom in as far as the painted ones.
	if zoom > maxZoom() then
		stopCamera()
		setView(centre, maxZoom())
	end
end

function MapController.select(provinceId: string?)
	selectedId = provinceId
	rebuildSelection()
end

-- Draws the routes of an order being chosen (nil clears them).
function MapController.preview(plans: { any }?)
	ArmyLayer.preview(plans)
end

-- Where an army is drawn now, in map units.
function MapController.armyPoint(armyId: string): Vector2?
	return ArmyLayer.pointOf(armyId)
end

-- Highlights an army's token and shows its route (nil clears the army selection).
function MapController.selectArmy(armyId: string?)
	ArmyLayer.select(armyId)
end

-- Applies replicated changes: only affected provinces are recoloured unless the mode depends on
-- data that changed globally (relations, men present, the player's house, full resync). Army
-- tokens and routes follow every change (and every day, while armies march).
function MapController.refresh(changes: ReplicaStore.ChangeSet)
	local all = changes.full or changes.session
	if mode == "relations" and next(changes.relations) ~= nil then
		all = true
	end
	if mode == "wealth" and next(changes.provinces) ~= nil then
		recomputeMaxIncome()
		rebuildLegend()
		all = true
	end
	if mode == "military" and (all or changes.clock or next(changes.provinces) ~= nil or next(changes.armies) ~= nil) then
		if recomputeMen() or all then
			rebuildLegend()
			all = true
		end
		if all or next(changes.provinces) ~= nil then
			updateGarrisonLabels()
		end
	end
	if all then
		recolorAll()
	else
		for provinceId in changes.provinces do
			recolorProvince(provinceId)
		end
	end
	if all or next(changes.provinces) ~= nil then
		rebuildMine()
		conquestKey = if changes.full then "" else conquestKey
		rebuildConquests()
		if painted then
			PaintedBorders.update(realmSide, duchyBordersVisible)
		end
	end
	if all or changes.war then
		rebuildWarMarkers()
	end
	ArmyLayer.refresh(changes)
end

return MapController
