--!strict
--[[
	PaintedBorders — the lines drawn on painted land. Where two realms meet (or a realm meets the
	Gift) each side's colour runs along its own side of the border, on a dark rim. Between two
	duchies of one realm runs a thin dashed white line, on a dark rim too, so it does not read as a
	road. Nothing runs along the sea. The mountain borders keep their thick brown line underneath.
	The geometry is found once; which line a border shows follows who holds its two sides, and a
	line is made the first time it comes into view. Sizes are in MapConfig.Painted.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Content = require(ReplicatedStorage.Shared.Data.Content)
local MapData = require(ReplicatedStorage.Shared.Data.World.MapData)
local Polygon = require(ReplicatedStorage.Shared.Util.Polygon)
local MapConfig = require(script.Parent.MapConfig)
local UI = require(script.Parent.UIComponents)

local PaintedBorders = {}

type Stretch = {
	name: string,
	a: string,
	b: string?, -- nil: the other side is a special feature, which no realm holds
	path: Polygon.Path,
	bounds: Polygon.Bounds,
	barrier: boolean,
	dashed: Frame?, -- built when first needed
	lined: Frame?,
	sideA: { Path2D },
	sideB: { Path2D },
	duchy: boolean?, -- both sides in one realm: the dashed line shows (nil until update says)
	colorA: Color3,
	colorB: Color3,
	inView: boolean,
}

local root: Frame
local outlines: { [string]: { Polygon.Path } } = {}
local stretches: { Stretch } = {}
local islands: { [string]: boolean } = {} -- duchies with no land neighbour
local dashesOn = true

local function point(x: number, y: number, dx: number?, dy: number?): Path2DControlPoint
	return Path2DControlPoint.new(UDim2.new(x / MapData.width, dx or 0, y / MapData.height, dy or 0))
end

local function points(path: Polygon.Path): { Path2DControlPoint }
	local out = {}
	for i = 1, #path - 1, 2 do
		table.insert(out, point(path[i], path[i + 1]))
	end
	return out
end

-- One line through control points (several Path2Ds when too long for one).
local function line(parent: Frame, through: { Path2DControlPoint }, color: Color3, thickness: number, z: number): { Path2D }
	local made: { Path2D } = {}
	local first = Instance.new("Path2D")
	local limit = first:GetMaxControlPoints()
	local from = 1
	while from < #through do
		local to = if limit > 0 then math.min(#through, from + limit - 1) else #through
		local path = if from == 1 then first else Instance.new("Path2D")
		path.Color3 = color
		path.Thickness = thickness
		path.Closed = false
		path.ZIndex = z
		path:SetControlPoints(table.move(through, from, to, 1, {}))
		path.Parent = parent
		table.insert(made, path)
		from = to
	end
	return made
end

-- The pieces of a line of map points that are drawn when it is dashed.
local function dashes(path: Polygon.Path, on: number, off: number): { Polygon.Path }
	local pieces: { Polygon.Path } = {}
	local piece: Polygon.Path? = { path[1], path[2] }
	local left = on -- of the dash or the gap under way
	for i = 1, #path - 3, 2 do
		local ax, ay, bx, by = path[i], path[i + 1], path[i + 2], path[i + 3]
		local length = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
		local done = 0
		while length - done > left do
			done += left
			local x, y = ax + (bx - ax) * done / length, ay + (by - ay) * done / length
			if piece then
				table.insert(piece, x)
				table.insert(piece, y)
				table.insert(pieces, piece)
				piece, left = nil, off
			else
				piece, left = { x, y }, on
			end
		end
		left -= length - done
		if piece then
			table.insert(piece, bx)
			table.insert(piece, by)
		end
	end
	if piece and #piece >= 4 then
		table.insert(pieces, piece)
	end
	return pieces
end

-- Control points for a line `pixels` to one side of a stretch: the side where `provinceId` lies.
local function beside(path: Polygon.Path, provinceId: string, pixels: number): { Path2DControlPoint }
	local function normal(i: number): (number, number) -- of the segment from point i
		local dx, dy = path[2 * i + 1] - path[2 * i - 1], path[2 * i + 2] - path[2 * i]
		local length = math.sqrt(dx * dx + dy * dy)
		if length == 0 then
			return 0, 0
		end
		return -dy / length, dx / length
	end
	local n = #path // 2
	local longest, best = 1, -1
	for i = 1, n - 1 do
		local length = (path[2 * i + 1] - path[2 * i - 1]) ^ 2 + (path[2 * i + 2] - path[2 * i]) ^ 2
		if length > best then
			longest, best = i, length
		end
	end
	local nx, ny = normal(longest)
	local x = (path[2 * longest - 1] + path[2 * longest + 1]) / 2 + nx
	local y = (path[2 * longest] + path[2 * longest + 2]) / 2 + ny
	local side = -1
	for _, loop in outlines[provinceId] do
		if Polygon.contains(loop, x, y) then
			side = 1
		end
	end
	local out = {}
	for i = 1, n do
		local ax, ay = 0, 0
		if i > 1 then
			ax, ay = normal(i - 1)
		end
		if i < n then
			local bx, by = normal(i)
			ax, ay = ax + bx, ay + by
		end
		if ax == 0 and ay == 0 then -- the line doubles back here: take the side it leaves by
			ax, ay = normal(math.min(i, n - 1))
		end
		local length = math.sqrt(ax * ax + ay * ay)
		local scale = if length > 0 then side * pixels / length else 0
		-- Rounded: a UDim offset is a whole number, and cutting it down would stack the two colours.
		table.insert(out, point(path[2 * i - 1], path[2 * i], math.round(ax * scale), math.round(ay * scale)))
	end
	return out
end

local function group(name: string): Frame
	return UI.create("Frame", { Name = name, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = root })
end

local function buildDashed(stretch: Stretch): Frame
	local style = MapConfig.Painted
	local frame = group(`{stretch.name}_dashed`)
	if stretch.barrier then
		line(frame, points(stretch.path), MapConfig.Barrier.color, style.Barrier, 1)
	end
	for _, piece in dashes(stretch.path, style.Dash, style.Gap) do
		local through = points(piece)
		line(frame, through, style.Rim.color, style.Rim.thickness, 2)
		line(frame, through, style.Duchy.color, style.Duchy.thickness, 3)
	end
	return frame
end

local function buildLined(stretch: Stretch): Frame
	local style = MapConfig.Painted
	local frame = group(`{stretch.name}_lined`)
	if stretch.barrier then
		line(frame, points(stretch.path), MapConfig.Barrier.color, style.Barrier, 1)
	end
	line(frame, points(stretch.path), style.Rim.color, style.RealmRim, 2)
	stretch.sideA = line(frame, beside(stretch.path, stretch.a, style.RealmOffset), style.Rim.color, style.Realm, 3)
	if stretch.b then
		stretch.sideB = line(frame, beside(stretch.path, stretch.b, style.RealmOffset), style.Rim.color, style.Realm, 3)
	end
	return frame
end

-- Makes (when first needed) and shows the line this border wants now.
local function show(stretch: Stretch)
	if stretch.duchy == nil then
		return -- update has not said who holds it yet
	end
	local dashed = stretch.inView and stretch.duchy == true and dashesOn
	local lined = stretch.inView and stretch.duchy == false
	if dashed and not stretch.dashed then
		stretch.dashed = buildDashed(stretch)
	end
	if lined and not stretch.lined then
		stretch.lined = buildLined(stretch)
	end
	if stretch.dashed then
		stretch.dashed.Visible = dashed
	end
	if stretch.lined then
		stretch.lined.Visible = lined
		for _, path in stretch.sideA do
			path.Color3 = stretch.colorA
		end
		for _, path in stretch.sideB do
			path.Color3 = stretch.colorB
		end
	end
end

-- Finds the land borders between the duchies' outlines; the lines go into `parent`.
function PaintedBorders.mount(parent: Frame, provinceOutlines: { [string]: { Polygon.Path } })
	root = parent
	outlines = table.clone(provinceOutlines)
	local ids = table.clone(Content.provinceIds)
	for _, feature in MapData.specialFeatures do
		outlines[feature.id] = feature.paths
		table.insert(ids, feature.id)
	end
	local barriers: { [string]: boolean } = {}
	for _, pair in MapData.barriers do
		barriers[`{pair[1]}|{pair[2]}`] = true
		barriers[`{pair[2]}|{pair[1]}`] = true
	end
	table.clear(stretches)
	table.clear(islands)
	for _, provinceId in Content.provinceIds do
		islands[provinceId] = true
	end
	for index, border in Polygon.borders(outlines, ids, 0.5) do
		if not Content.provinces[border.a] then
			continue -- between two special features
		end
		local b: string? = if Content.provinces[border.b] then border.b else nil
		if b then
			islands[border.a], islands[b] = nil, nil
		end
		table.insert(stretches, {
			name = `{border.a}_{border.b}_{index}`,
			a = border.a,
			b = b,
			path = border.path,
			bounds = Polygon.bounds(border.path),
			barrier = barriers[`{border.a}|{border.b}`] == true,
			dashed = nil,
			lined = nil,
			sideA = {},
			sideB = {},
			duchy = nil,
			colorA = MapConfig.Painted.Rim.color,
			colorB = MapConfig.Painted.Rim.color,
			inView = false,
		})
	end
end

-- Says which line each border shows, for who holds the duchies now: `side` gives a duchy's realm and
-- colour, and its region while the region's own realm holds it. Two regions of one house (the
-- Crownlands and the Stormlands) still meet as two realms, as they do on the flat map.
function PaintedBorders.update(side: (provinceId: string) -> (string, Color3, string?), showDashes: boolean)
	dashesOn = showDashes
	for _, stretch in stretches do
		local realmA, colorA, homeA = side(stretch.a)
		local duchy = false
		stretch.colorA = colorA
		if stretch.b then
			local realmB, colorB, homeB = side(stretch.b)
			stretch.colorB = colorB
			duchy = realmA == realmB and (homeA == nil or homeB == nil or homeA == homeB)
		end
		stretch.duchy = duchy
		show(stretch)
	end
end

-- Draws only the borders on or near the screen (`minX`..`maxY` in map units).
function PaintedBorders.cull(minX: number, minY: number, maxX: number, maxY: number)
	for _, stretch in stretches do
		local b = stretch.bounds
		local inView = b.minX <= maxX + 20 and b.maxX >= minX - 20 and b.minY <= maxY + 20 and b.maxY >= minY - 20
		if inView ~= stretch.inView then
			stretch.inView = inView
			show(stretch)
		end
	end
end

-- The land borders around a set of duchies (nothing along the sea, save around an island, which has
-- no other edge to show it by).
function PaintedBorders.landOutline(owned: { [string]: boolean }): { { path: Polygon.Path, closed: boolean } }
	local out: { { path: Polygon.Path, closed: boolean } } = {}
	for _, stretch in stretches do
		local b = stretch.b
		if if b then owned[stretch.a] ~= owned[b] else owned[stretch.a] then
			table.insert(out, { path = stretch.path, closed = false })
		end
	end
	for provinceId in owned do
		if islands[provinceId] then
			for _, loop in outlines[provinceId] do
				table.insert(out, { path = loop, closed = true })
			end
		end
	end
	return out
end

function PaintedBorders.isIsland(provinceId: string): boolean
	return islands[provinceId] == true
end

return PaintedBorders
