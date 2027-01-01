--!strict
--[[
	MovementRules — marching and sailing over the hidden grid (Rules/MapGrid), used by the server to
	order and move armies and by the client to preview a trip, so both always agree. Also where an
	army is along its trip and what it is doing there.
]]

local Content = require(script.Parent.Parent.Data.Content)
local MapGrid = require(script.Parent.MapGrid)
local MilitaryRules = require(script.Parent.MilitaryRules)
local WarRules = require(script.Parent.WarRules)

local MovementRules = {}

-- Free movement ----------------------------------------------------------------------------------

--[[
	A trip: the points an army passes, the days (from departure) it reaches each, and what it does
	on each stretch between two points: "march", "load", "sail" or "unload". Loading and unloading
	are stretches that stay on one spot.
]]
export type Plan = {
	points: { number },
	days: { number },
	kinds: { string },
	-- Voyages: the days of each part.
	parts: { march: number, load: number, sail: number, unload: number }?,
}

export type World = {
	-- Gate castles held by an enemy of the army's realm (hostileGates).
	gates: { [string]: boolean }?,
	-- The province the army came into its present one from: the only way back out of a hostile gate.
	cameFrom: string?,
	-- Voyages: whether a port's holder is no enemy, and whether the fleet is too small (islands).
	friendly: ((provinceId: string) -> boolean)?,
	shortOfShips: boolean?,
}

type Point = { x: number, y: number, day: number, cell: number }

local weightCache: { [MapGrid.Grid]: { road: number, off: number, weight: { number } } } = {}

-- A coastal city, a port holding or an island castle.
function MovementRules.isPort(provinceId: string): boolean
	local definition = Content.provinces[provinceId]
	local kind = definition.holding.kind
	return kind == "port" or definition.terrainId == "island" or (kind == "city" and definition.terrainId == "coast")
end

-- The gate castles held against `realmId`.
function MovementRules.hostileGates(
	provinces: { [string]: any },
	wars: { [string]: any },
	realmId: string
): { [string]: boolean }
	local gates: { [string]: boolean } = {}
	for _, provinceId in Content.provinceIds do
		local province = provinces[provinceId]
		if province and Content.provinces[provinceId].gate and WarRules.atWar(wars, realmId, WarRules.controller(province)) then
			gates[provinceId] = true
		end
	end
	return gates
end

-- Where a province's castle stands: its drawn spot, or the nearest land when that is in the water.
function MovementRules.castle(provinceId: string): (number, number)
	local position = Content.provinces[provinceId].position
	if MapGrid.provinceAt(position.x, position.y) == provinceId then
		return position.x, position.y
	end
	return MapGrid.center(MapGrid.get().castle[provinceId])
end

-- Whether a point is land an army can be sent to.
function MovementRules.onLand(x: number, y: number): boolean
	return MapGrid.provinceAt(x, y) ~= nil
end

-- Whether the land at a point is cut off from the mainland.
function MovementRules.onIsland(x: number, y: number): boolean
	local grid = MapGrid.get()
	local cell = MapGrid.cellAt(x, y)
	return cell ~= nil and grid.province[cell] > 0 and grid.component[cell] ~= grid.mainland
end

-- The land cell at or beside a point.
local function landCell(grid: MapGrid.Grid, x: number, y: number): number?
	local cell = MapGrid.cellAt(x, y)
	if cell and grid.province[cell] > 0 then
		return cell
	end
	local best: number? = nil
	local bestDistance = math.huge
	for dx = -1, 1 do
		for dy = -1, 1 do
			local other = MapGrid.cellAt(x + dx * MapGrid.CELL, y + dy * MapGrid.CELL)
			if other and grid.province[other] > 0 then
				local ox, oy = MapGrid.center(other)
				local distance = (ox - x) ^ 2 + (oy - y) ^ 2
				if distance < bestDistance then
					best, bestDistance = other, distance
				end
			end
		end
	end
	return best
end

-- Whether a point is within a cell of land, which orders count as ashore.
function MovementRules.ashore(x: number, y: number): boolean
	return landCell(MapGrid.get(), x, y) ~= nil
end

-- The centre of the land cell nearest a point, of one duchy when given.
function MovementRules.nearestLand(x: number, y: number, provinceId: string?): (number, number)
	local grid = MapGrid.get()
	local wanted = if provinceId then grid.index[provinceId] else nil
	local best, bestDistance = 0, math.huge
	for cell = 1, MapGrid.COLS * MapGrid.ROWS do
		local province = grid.province[cell]
		if province > 0 and (wanted == nil or province == wanted) then
			local cx, cy = MapGrid.center(cell)
			local distance = (cx - x) ^ 2 + (cy - y) ^ 2
			if distance < bestDistance then
				best, bestDistance = cell, distance
			end
		end
	end
	return MapGrid.center(best)
end

-- Refuses the steps that leave a hostile gate castle; nil when no gate is hostile. `reverse` judges
-- a search that walks a path from its end back to its start.
local function gateRule(grid: MapGrid.Grid, world: World, start: number?, reverse: boolean): ((number, number) -> boolean)?
	if not world.gates or next(world.gates) == nil then
		return nil
	end
	local gates: { [number]: boolean } = {}
	for provinceId in world.gates do
		gates[grid.index[provinceId]] = true
	end
	local startProvince = if start then grid.province[start] else 0
	local back = if world.cameFrom then grid.index[world.cameFrom] else nil
	return function(from: number, to: number): boolean
		local a, b = grid.province[from], grid.province[to]
		if reverse then
			a, b = b, a
		end
		-- Out of a hostile gate only by the way the army came in, and only if it is in there now.
		if a ~= b and gates[a] then
			return a == startProvince and (back == nil or b == back)
		end
		return true
	end
end

-- How hard each land cell is to cross: its terrain, eased on a road.
local function weights(grid: MapGrid.Grid, config: MilitaryRules.MilitaryConfig): { number }
	local cached = weightCache[grid]
	if cached and cached.road == config.RoadCost and cached.off == config.OffRoadCost then
		return cached.weight
	end
	local weight = table.create(MapGrid.COLS * MapGrid.ROWS, 0) :: { number }
	for cell = 1, MapGrid.COLS * MapGrid.ROWS do
		local provinceId = MapGrid.provinceOf(grid, cell)
		if provinceId then
			local terrain = Content.terrains[Content.provinces[provinceId].terrainId].movementCost
			weight[cell] = terrain * (if grid.road[cell] then config.RoadCost else config.OffRoadCost)
		end
	end
	weightCache[grid] = { road = config.RoadCost, off = config.OffRoadCost, weight = weight }
	return weight
end

-- Days from `source` over land to every cell (up to the goals, when given).
local function landSearch(
	grid: MapGrid.Grid,
	source: number,
	units: MilitaryRules.Units,
	config: MilitaryRules.MilitaryConfig,
	rule: ((number, number) -> boolean)?,
	goals: { number }?
): ({ number }, { number })
	local perDay = config.MarchUnitsPerDay * MilitaryRules.armySpeed(units)
	local dist, prev = MapGrid.search(grid.land, { { cell = source, cost = 0 } }, weights(grid, config), rule, goals)
	for cell, value in dist do
		dist[cell] = value / perDay
	end
	return dist, prev
end

-- Whether the straight line between two points of a path may replace the cells between them.
local function clear(grid: MapGrid.Grid, path: { Point }, i: number, j: number, atSea: boolean): boolean
	local allowed: { [number]: boolean } = {}
	for k = i, j do
		allowed[grid.province[path[k].cell]] = true
	end
	local a, b = path[i], path[j]
	local steps = math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) / (MapGrid.CELL / 2))
	local previous = a.cell
	for step = 1, steps - 1 do
		local cell = MapGrid.cellAt(a.x + (b.x - a.x) * step / steps, a.y + (b.y - a.y) * step / steps)
		if not cell then
			return false
		end
		if atSea then
			if not grid.ocean[cell] then
				return false
			end
		else
			if not allowed[grid.province[cell]] or (cell ~= previous and not MapGrid.walkable(grid, previous, cell)) then
				return false
			end
			previous = cell
		end
	end
	return true
end

-- Drops the points a straight line covers, so paths do not zigzag from cell to cell.
local function straighten(grid: MapGrid.Grid, path: { Point }, atSea: boolean): { Point }
	local out = { path[1] }
	local i = 1
	while i < #path do
		local j = math.min(#path, i + 8)
		while j > i + 1 and not clear(grid, path, i, j, atSea) do
			j -= 1
		end
		table.insert(out, path[j])
		i = j
	end
	return out
end

local function round(value: number): number
	return math.floor(value * 1000 + 0.5) / 1000
end

local function append(plan: Plan, x: number, y: number, day: number, kind: string)
	table.insert(plan.points, round(x))
	table.insert(plan.points, round(y))
	table.insert(plan.days, round(day))
	table.insert(plan.kinds, kind)
end

-- Adds a straightened stretch after the plan's last point.
local function appendPath(plan: Plan, grid: MapGrid.Grid, path: { Point }, offset: number, kind: string)
	local points = straighten(grid, path, kind == "sail")
	for k = 2, #points do
		append(plan, points[k].x, points[k].y, offset + points[k].day, kind)
	end
end

local function newPlan(x: number, y: number): Plan
	return { points = { round(x), round(y) }, days = { 0 }, kinds = {} }
end

-- The cells of a search from its source to `cell`.
local function trail(prev: { number }, cell: number): { number }
	local cells = { cell }
	while prev[cells[1]] > 0 do
		table.insert(cells, 1, prev[cells[1]])
	end
	return cells
end

local function toPoints(cells: { number }, day: (cell: number) -> number): { Point }
	local points = {}
	for _, cell in cells do
		local x, y = MapGrid.center(cell)
		table.insert(points, { x = x, y = y, day = day(cell), cell = cell })
	end
	return points
end

-- Moves the ends of a path from cell centres to the exact spots.
local function pin(point: Point, x: number, y: number)
	point.x, point.y = x, y
end

--[[
	The quickest march from one point of land to another, or nil when there is none (sea between,
	mountains, or an enemy gate castle in the way).
]]
function MovementRules.march(
	fromX: number,
	fromY: number,
	toX: number,
	toY: number,
	units: MilitaryRules.Units,
	world: World,
	config: MilitaryRules.MilitaryConfig
): Plan?
	local grid = MapGrid.get()
	local start, goal = landCell(grid, fromX, fromY), landCell(grid, toX, toY)
	if not start or not goal or grid.component[start] ~= grid.component[goal] then
		return nil
	end
	local dist, prev = landSearch(grid, start, units, config, gateRule(grid, world, start, false), { goal })
	if dist[goal] == math.huge then
		return nil
	end
	local path = toPoints(trail(prev, goal), function(cell)
		return dist[cell]
	end)
	if #path == 1 then
		path[2] = { x = toX, y = toY, day = math.sqrt((toX - fromX) ^ 2 + (toY - fromY) ^ 2) / config.MarchUnitsPerDay, cell = goal }
	end
	pin(path[1], fromX, fromY)
	pin(path[#path], toX, toY)
	local plan = newPlan(fromX, fromY)
	appendPath(plan, grid, path, 0, "march")
	return plan
end

-- The enemy gate castle that stands between two points, if that is why there is no march.
function MovementRules.blockingGate(
	fromX: number,
	fromY: number,
	toX: number,
	toY: number,
	units: MilitaryRules.Units,
	world: World,
	config: MilitaryRules.MilitaryConfig
): string?
	local gates = world.gates or {}
	local open = MovementRules.march(fromX, fromY, toX, toY, units, {}, config)
	if not open then
		return nil
	end
	local length = open.days[#open.days]
	local final = MapGrid.provinceAt(toX, toY)
	for step = 0, 200 do
		local x, y = MovementRules.at(open, length * step / 200)
		local province = MapGrid.provinceAt(x, y)
		if province and gates[province] and province ~= final then
			return province
		end
	end
	return nil
end

-- Sea cells beside a port castle, so that a castle a little inland still has its harbour.
local harbours: { [string]: number }? = nil
local function harbourOf(grid: MapGrid.Grid): { [string]: number }
	if harbours then
		return harbours
	end
	local found: { [string]: number } = {}
	for _, provinceId in Content.provinceIds do
		if not MovementRules.isPort(provinceId) then
			continue
		end
		local cx, cy = MapGrid.center(grid.castle[provinceId])
		local best: number? = nil
		local bestDistance = math.huge
		for cell = 1, MapGrid.COLS * MapGrid.ROWS do
			if grid.ocean[cell] then
				local x, y = MapGrid.center(cell)
				local distance = (x - cx) ^ 2 + (y - cy) ^ 2
				if distance < bestDistance then
					best, bestDistance = cell, distance
				end
			end
		end
		found[provinceId] = best :: number
	end
	harbours = found
	return found
end

local function coastOf(grid: MapGrid.Grid, cell: number): { number }
	local sea = {}
	local x, y = MapGrid.center(cell)
	for dx = -1, 1 do
		for dy = -1, 1 do
			local other = MapGrid.cellAt(x + dx * MapGrid.CELL, y + dy * MapGrid.CELL)
			if other and grid.ocean[other] then
				table.insert(sea, other)
			end
		end
	end
	return sea
end

--[[
	The quickest voyage: march to a coast, load, sail, unload and march on. Nil when either end
	cannot reach the sea.
]]
function MovementRules.voyage(
	fromX: number,
	fromY: number,
	toX: number,
	toY: number,
	units: MilitaryRules.Units,
	world: World,
	config: MilitaryRules.MilitaryConfig
): Plan?
	local grid = MapGrid.get()
	local start, goal = landCell(grid, fromX, fromY), landCell(grid, toX, toY)
	if not start or not goal then
		return nil
	end
	local out, outPrev = landSearch(grid, start, units, config, gateRule(grid, world, start, false))
	local home, homePrev = landSearch(grid, goal, units, config, gateRule(grid, world, nil, true))
	local friendly = world.friendly or function(_id: string)
		return true
	end
	local harbour = harbourOf(grid)

	-- Days to load or unload at a land cell: a port's are for cells by its castle.
	local function days(cell: number): number
		local provinceId = MapGrid.provinceOf(grid, cell) :: string
		if MovementRules.isPort(provinceId) and friendly(provinceId) then
			local ax, ay = MapGrid.center(cell)
			local bx, by = MapGrid.center(grid.castle[provinceId])
			if (ax - bx) ^ 2 + (ay - by) ^ 2 <= config.CastleRange ^ 2 then
				return config.PortDays
			end
		end
		return config.CoastDays
	end
	local function loading(cell: number): number
		return days(cell) * (if world.shortOfShips then 2 else 1)
	end

	-- Every way down to the water: from any coast, or from a port castle to its harbour.
	local function shores(reached: { number }, each: (land: number, sea: number, crossing: number) -> ())
		for cell = 1, MapGrid.COLS * MapGrid.ROWS do
			if reached[cell] < math.huge then
				for _, sea in coastOf(grid, cell) do
					each(cell, sea, 0)
				end
			end
		end
		for _, provinceId in Content.provinceIds do
			local sea = harbour[provinceId]
			local castle = sea and grid.castle[provinceId]
			if castle and reached[castle] < math.huge then
				local ax, ay = MapGrid.center(castle)
				local bx, by = MapGrid.center(sea)
				each(castle, sea, math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2) / config.SailUnitsPerDay)
			end
		end
	end

	-- A voyage must really go by sea: put aboard nearer the start than the goal, and land nearer the
	-- goal. Without this, loading and unloading on one beach would count as one. No limit when there
	-- is no way overland.
	local half = home[start] / 2

	local embark: { [number]: { land: number, cost: number, crossing: number } } = {}
	local sources: { { cell: number, cost: number } } = {}
	shores(out, function(land, sea, crossing)
		if out[land] >= half then
			return
		end
		local total = out[land] + loading(land) + crossing
		if not embark[sea] or total < embark[sea].cost then
			embark[sea] = { land = land, cost = total, crossing = crossing }
		end
	end)
	for cell = 1, MapGrid.COLS * MapGrid.ROWS do
		if embark[cell] then
			table.insert(sources, { cell = cell, cost = embark[cell].cost })
		end
	end
	-- The sea search works in map units; the sources are turned into units and back.
	for _, source in sources do
		source.cost *= config.SailUnitsPerDay
	end
	local water, waterPrev = MapGrid.search(grid.sea, sources)
	for cell, value in water do
		water[cell] = value / config.SailUnitsPerDay
	end

	local bestTotal = math.huge
	local bestLand, bestSea, bestCrossing = 0, 0, 0
	shores(home, function(land, sea, crossing)
		if water[sea] < math.huge and home[land] < half then
			local total = water[sea] + crossing + days(land) + home[land]
			if total < bestTotal then
				bestTotal, bestLand, bestSea, bestCrossing = total, land, sea, crossing
			end
		end
	end)
	if bestLand == 0 then
		return nil
	end

	local lane = trail(waterPrev, bestSea)
	local from = embark[lane[1]]
	local plan = newPlan(fromX, fromY)
	local ashore = 0
	local landX, landY = fromX, fromY
	if from.land ~= start then
		local path = toPoints(trail(outPrev, from.land), function(cell)
			return out[cell]
		end)
		pin(path[1], fromX, fromY)
		appendPath(plan, grid, path, 0, "march")
		ashore = out[from.land]
		landX, landY = MapGrid.center(from.land)
	end
	local load = loading(from.land)
	append(plan, landX, landY, ashore + load, "load")

	local sea = toPoints(lane, function(cell)
		return water[cell] - from.cost + from.crossing
	end)
	table.insert(sea, 1, { x = landX, y = landY, day = 0, cell = from.land })
	local endX, endY = MapGrid.center(bestLand)
	local sail = water[bestSea] - from.cost + from.crossing + bestCrossing
	table.insert(sea, { x = endX, y = endY, day = sail, cell = bestLand })
	appendPath(plan, grid, sea, ashore + load, "sail")

	local unload = days(bestLand)
	local landed = ashore + load + sail + unload
	append(plan, endX, endY, landed, "unload")

	local inland = 0
	if bestLand ~= goal then
		local cells: { number } = { bestLand }
		while homePrev[cells[#cells]] > 0 do
			table.insert(cells, homePrev[cells[#cells]])
		end
		inland = home[bestLand]
		local path = toPoints(cells, function(cell)
			return inland - home[cell]
		end)
		pin(path[#path], toX, toY)
		appendPath(plan, grid, path, landed, "march")
	end
	plan.parts = { march = round(ashore + inland), load = load, sail = round(sail), unload = unload }
	return plan
end

-- Days over land from a point to each castle that can be reached, with one search.
function MovementRules.daysTo(
	fromX: number,
	fromY: number,
	provinceIds: { string },
	units: MilitaryRules.Units,
	world: World,
	config: MilitaryRules.MilitaryConfig
): { [string]: number }
	local grid = MapGrid.get()
	local start = landCell(grid, fromX, fromY)
	local out: { [string]: number } = {}
	if not start or #provinceIds == 0 then
		return out
	end
	local goals = {}
	for _, provinceId in provinceIds do
		if grid.component[grid.castle[provinceId]] == grid.component[start] then
			table.insert(goals, grid.castle[provinceId])
		end
	end
	if #goals == 0 then
		return out
	end
	local dist = landSearch(grid, start, units, config, gateRule(grid, world, start, false), goals)
	for _, provinceId in provinceIds do
		local days = dist[grid.castle[provinceId]]
		if days < math.huge then
			out[provinceId] = days
		end
	end
	return out
end

-- What an army is doing on `today`: "idle", "march", "load", "sail" or "unload".
function MovementRules.activity(army: any, today: number): string
	local trip = army.trip
	if not trip then
		return "idle"
	end
	local _, _, kind = MovementRules.at(trip, today - trip.depart)
	return kind
end

function MovementRules.atSea(army: any, today: number): boolean
	return MovementRules.activity(army, today) == "sail"
end

-- Where a trip ends.
function MovementRules.destination(trip: { points: { number } }): (number, number)
	return trip.points[#trip.points - 1], trip.points[#trip.points]
end

-- The day, counted from departure, on which a voyage's last stretch of sea is behind it (0 when it
-- never sails).
function MovementRules.sailedBy(trip: { days: { number }, kinds: { string } }): number
	local last = 0
	for segment, kind in trip.kinds do
		if kind == "sail" then
			last = trip.days[segment + 1]
		end
	end
	return last
end

-- Where a trip has got to after `elapsed` days, and what the army is doing there.
function MovementRules.at(plan: { points: { number }, days: { number }, kinds: { string } }, elapsed: number): (number, number, string, number)
	local days, points = plan.days, plan.points
	local last = #days
	if elapsed >= days[last] then
		return points[2 * last - 1], points[2 * last], plan.kinds[last - 1], last - 1
	end
	local segment = 1
	while segment < last - 1 and elapsed >= days[segment + 1] do
		segment += 1
	end
	local span = days[segment + 1] - days[segment]
	local share = if span > 0 then math.clamp((elapsed - days[segment]) / span, 0, 1) else 1
	local ax, ay = points[2 * segment - 1], points[2 * segment]
	local bx, by = points[2 * segment + 1], points[2 * segment + 2]
	return ax + (bx - ax) * share, ay + (by - ay) * share, plan.kinds[segment], segment
end

return MovementRules
