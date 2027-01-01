--!strict
--!native
--[[
	MapGrid — the hidden grid armies move on, built from the drawn map on first use (server and
	client build the same one).

	Cells are CELL map units square. Each is the province drawn under its centre, sea (0) or
	impassable land (-1, the Wall and the Gift). Land steps never cross a mountain barrier
	(MapData.barriers) or a corner closed in CLOSED_CORNERS. Roads run straight between the castles
	of provinces joined by a road or river. `search` is the one shortest-path routine, used for
	marching, sailing and the map checks; it is deterministic (ties go to the lower cell).
]]

local Content = require(script.Parent.Parent.Data.Content)
local MapData = require(script.Parent.Parent.Data.World.MapData)

local CELL = 10

-- Borders that only meet at a corner and must not be walked through.
local CLOSED_CORNERS = { { "moat_cailin", "seagard" }, { "highgarden", "kingsgrave" } }

local COLS = math.ceil(MapData.width / CELL)
local ROWS = math.ceil(MapData.height / CELL)

export type Graph = {
	-- The steps out of cell c are to[first[c]] .. to[first[c + 1] - 1], each of length[edge].
	first: { number },
	to: { number },
	length: { number },
}

export type Grid = {
	-- Per cell: index into Content.provinceIds, 0 sea, -1 impassable land.
	province: { number },
	ocean: { boolean },
	road: { boolean },
	-- Per land cell: which piece of connected land it belongs to; `mainland` is the largest.
	component: { number },
	mainland: number,
	castle: { [string]: number },
	index: { [string]: number },
	blocked: { [number]: boolean },
	land: Graph,
	sea: Graph,
}

local MapGrid = {}
MapGrid.CELL = CELL
MapGrid.COLS = COLS
MapGrid.ROWS = ROWS

function MapGrid.center(cell: number): (number, number)
	local i = cell - 1
	return (i % COLS) * CELL + CELL / 2, (i // COLS) * CELL + CELL / 2
end

function MapGrid.cellAt(x: number, y: number): number?
	if x < 0 or y < 0 or x >= MapData.width or y >= MapData.height then
		return nil
	end
	return (y // CELL) * COLS + (x // CELL) + 1
end

-- The eight neighbours: { cell offset column, offset row, step length }.
local STEPS = {
	{ 1, 0, CELL }, { -1, 0, CELL }, { 0, 1, CELL }, { 0, -1, CELL },
	{ 1, 1, CELL * math.sqrt(2) }, { -1, 1, CELL * math.sqrt(2) }, { 1, -1, CELL * math.sqrt(2) }, { -1, -1, CELL * math.sqrt(2) },
}

--[[
	Shortest paths over one of the grid's graphs (grid.land or grid.sea). `sources` are cells with
	their starting cost. A step costs its length, times the mean `weight` of its two cells when
	given. `allow` may refuse a step (gate castles). The search ends early once every cell of `goals`
	is settled. Returns the cost to every reached cell and, per cell, the cell it was reached from
	(nil at a source). Deterministic: ties go to the lower cell.
]]
function MapGrid.search(
	graph: Graph,
	sources: { { cell: number, cost: number } },
	weight: { number }?,
	allow: ((from: number, to: number) -> boolean)?,
	goals: { number }?
): ({ number }, { number })
	local first, to, length = graph.first, graph.to, graph.length
	local dist = table.create(COLS * ROWS, math.huge) :: { number }
	local prev = table.create(COLS * ROWS, 0) :: { number }
	local heapCost: { number } = {}
	local heapCell: { number } = {}
	local size = 0
	local function push(value: number, cell: number)
		size += 1
		local at = size
		while at > 1 do
			local up = at // 2
			local other = heapCost[up]
			if other < value or (other == value and heapCell[up] < cell) then
				break
			end
			heapCost[at], heapCell[at] = other, heapCell[up]
			at = up
		end
		heapCost[at], heapCell[at] = value, cell
	end
	local function pop(): (number, number)
		local topCost, topCell = heapCost[1], heapCell[1]
		local value, cell = heapCost[size], heapCell[size]
		size -= 1
		local at = 1
		while true do
			local child = 2 * at
			if child > size then
				break
			end
			if child < size and (heapCost[child + 1] < heapCost[child] or (heapCost[child + 1] == heapCost[child] and heapCell[child + 1] < heapCell[child])) then
				child += 1
			end
			if value < heapCost[child] or (value == heapCost[child] and cell < heapCell[child]) then
				break
			end
			heapCost[at], heapCell[at] = heapCost[child], heapCell[child]
			at = child
		end
		if size > 0 then
			heapCost[at], heapCell[at] = value, cell
		end
		return topCost, topCell
	end

	local waiting: { [number]: boolean } = {}
	local left = 0
	for _, goal in goals or {} do
		if not waiting[goal] then
			waiting[goal] = true
			left += 1
		end
	end
	for _, source in sources do
		if source.cost < dist[source.cell] then
			dist[source.cell] = source.cost
			push(source.cost, source.cell)
		end
	end
	while size > 0 do
		local value, cell = pop()
		if value > dist[cell] then
			continue
		end
		if waiting[cell] then
			waiting[cell] = nil
			left -= 1
			if left == 0 then
				break
			end
		end
		local here = if weight then weight[cell] else 1
		for edge = first[cell], first[cell + 1] - 1 do
			local next = to[edge]
			local total = value + length[edge] * (if weight then (here + weight[next]) / 2 else 1)
			if total < dist[next] and (not allow or allow(cell, next)) then
				dist[next] = total
				prev[next] = cell
				push(total, next)
			end
		end
	end
	return dist, prev
end

-- Building ------------------------------------------------------------------------------------

local function blockKey(a: number, b: number): number
	return if a < b then a * 1000 + b else b * 1000 + a
end

-- Marks every cell whose centre lies inside the polygon.
local function rasterize(cells: { number }, path: { number }, value: number)
	local n = #path // 2
	local heights: { number } = {}
	for i = 1, n do
		table.insert(heights, path[2 * i])
	end
	table.sort(heights)
	for row = math.max(0, math.floor(heights[1] / CELL)), math.min(ROWS - 1, math.floor(heights[n] / CELL)) do
		local y = row * CELL + CELL / 2
		local crossings: { number } = {}
		for i = 1, n do
			local j = i % n + 1
			local ax, ay, bx, by = path[2 * i - 1], path[2 * i], path[2 * j - 1], path[2 * j]
			if (ay > y) ~= (by > y) then
				table.insert(crossings, ax + (y - ay) / (by - ay) * (bx - ax))
			end
		end
		table.sort(crossings)
		for k = 1, #crossings - 1, 2 do
			local first = math.max(0, math.ceil((crossings[k] - CELL / 2) / CELL))
			local last = math.min(COLS - 1, math.floor((crossings[k + 1] - CELL / 2) / CELL))
			for column = first, last do
				cells[row * COLS + column + 1] = value
			end
		end
	end
end

local function neighbours(cell: number): { number }
	local column, row = (cell - 1) % COLS, (cell - 1) // COLS
	local list = {}
	for _, step in STEPS do
		local c, r = column + step[1], row + step[2]
		if c >= 0 and r >= 0 and c < COLS and r < ROWS then
			table.insert(list, r * COLS + c + 1)
		end
	end
	return list
end

-- A gap of a cell or two between traced outlines is not a bay: give it to its surroundings.
local function fillGaps(province: { number })
	for _ = 1, 2 do
		local fills: { [number]: number } = {}
		for cell = 1, COLS * ROWS do
			if province[cell] ~= 0 then
				continue
			end
			local counts: { [number]: number } = {}
			local land, best, most = 0, 0, 0
			for _, other in neighbours(cell) do
				local value = province[other]
				if value > 0 then
					land += 1
					counts[value] = (counts[value] or 0) + 1
					if counts[value] > most or (counts[value] == most and value < best) then
						best, most = value, counts[value]
					end
				end
			end
			if land >= 5 then
				fills[cell] = best
			end
		end
		for cell, value in fills do
			province[cell] = value
		end
	end
end

-- The sea that touches the edge of the map; lakes and inner water are not sailed.
local function findOcean(province: { number }): { boolean }
	local ocean = table.create(COLS * ROWS, false) :: { boolean }
	local queue: { number } = {}
	local function visit(cell: number)
		if province[cell] == 0 and not ocean[cell] then
			ocean[cell] = true
			table.insert(queue, cell)
		end
	end
	for column = 0, COLS - 1 do
		visit(column + 1)
		visit((ROWS - 1) * COLS + column + 1)
	end
	for row = 0, ROWS - 1 do
		visit(row * COLS + 1)
		visit(row * COLS + COLS)
	end
	local at = 1
	while queue[at] do
		local cell = queue[at]
		at += 1
		local column, row = (cell - 1) % COLS, (cell - 1) // COLS
		if column > 0 then
			visit(cell - 1)
		end
		if column < COLS - 1 then
			visit(cell + 1)
		end
		if row > 0 then
			visit(cell - COLS)
		end
		if row < ROWS - 1 then
			visit(cell + COLS)
		end
	end
	return ocean
end

-- Whether a land step from one cell to the next is allowed at all (gates are the caller's).
function MapGrid.walkable(grid: Grid, from: number, to: number): boolean
	local a, b = grid.province[from], grid.province[to]
	return a > 0 and b > 0 and (a == b or not grid.blocked[blockKey(a, b)])
end

function MapGrid.provinceOf(grid: Grid, cell: number): string?
	local index = grid.province[cell]
	return if index and index > 0 then Content.provinceIds[index] else nil
end

-- The graph of allowed steps. A diagonal step needs both ways round the corner to be allowed.
local function graphOf(passable: (from: number, to: number) -> boolean): Graph
	local graph: Graph = { first = table.create(COLS * ROWS + 1, 0) :: { number }, to = {}, length = {} }
	local count = 0
	for cell = 1, COLS * ROWS do
		graph.first[cell] = count + 1
		local column, row = (cell - 1) % COLS, (cell - 1) // COLS
		for _, step in STEPS do
			local c, r = column + step[1], row + step[2]
			if c < 0 or r < 0 or c >= COLS or r >= ROWS then
				continue
			end
			local next = r * COLS + c + 1
			if step[1] ~= 0 and step[2] ~= 0 then
				local side, up = row * COLS + c + 1, r * COLS + column + 1
				if not (passable(cell, side) and passable(side, next) and passable(cell, up) and passable(up, next)) then
					continue
				end
			elseif not passable(cell, next) then
				continue
			end
			count += 1
			graph.to[count] = next
			graph.length[count] = step[3]
		end
	end
	graph.first[COLS * ROWS + 1] = count + 1
	return graph
end

local function labelComponents(grid: Grid)
	local count, largest = 0, 0
	for start = 1, COLS * ROWS do
		if grid.province[start] <= 0 or grid.component[start] then
			continue
		end
		count += 1
		local queue = { start }
		grid.component[start] = count
		local at = 1
		while queue[at] do
			local cell = queue[at]
			at += 1
			for _, other in neighbours(cell) do
				if not grid.component[other] and MapGrid.walkable(grid, cell, other) then
					grid.component[other] = count
					table.insert(queue, other)
				end
			end
		end
		if #queue > largest then
			largest = #queue
			grid.mainland = count
		end
	end
end

local function findCastle(grid: Grid, provinceId: string): number?
	local position = Content.provinces[provinceId].position
	local want = grid.index[provinceId]
	local best: number? = nil
	local bestDistance = math.huge
	for cell = 1, COLS * ROWS do
		if grid.province[cell] == want then
			local x, y = MapGrid.center(cell)
			local distance = (x - position.x) ^ 2 + (y - position.y) ^ 2
			if distance < bestDistance then
				best, bestDistance = cell, distance
			end
		end
	end
	return best
end

local function layRoads(grid: Grid)
	for _, id in Content.provinceIds do
		for other, kind in Content.provinces[id].adjacent do
			if (kind == "road" or kind == "river") and id < other then
				local ax, ay = MapGrid.center(grid.castle[id])
				local bx, by = MapGrid.center(grid.castle[other])
				local steps = math.ceil(math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) / (CELL / 4))
				for step = 0, steps do
					local cell = MapGrid.cellAt(ax + (bx - ax) * step / steps, ay + (by - ay) * step / steps)
					if cell and grid.province[cell] > 0 then
						grid.road[cell] = true
					end
				end
			end
		end
	end
end

local function build(): Grid
	local province = table.create(COLS * ROWS, 0) :: { number }
	local index: { [string]: number } = {}
	for i, id in Content.provinceIds do
		index[id] = i
	end
	for _, feature in MapData.specialFeatures do
		for _, path in feature.paths do
			rasterize(province, path, -1)
		end
	end
	for _, piece in MapData.subTerritories do
		for _, path in piece.paths do
			rasterize(province, path, index[piece.provinceId])
		end
	end
	fillGaps(province)
	local blocked: { [number]: boolean } = {}
	for _, list in { MapData.barriers, CLOSED_CORNERS } do
		for _, pair in list do
			blocked[blockKey(index[pair[1]], index[pair[2]])] = true
		end
	end
	local grid: Grid = {
		province = province,
		ocean = findOcean(province),
		road = {},
		component = {},
		mainland = 0,
		castle = {},
		index = index,
		blocked = blocked,
		land = nil :: any,
		sea = nil :: any,
	}
	grid.land = graphOf(function(from, to)
		return MapGrid.walkable(grid, from, to)
	end)
	grid.sea = graphOf(function(from, to)
		return grid.ocean[from] and grid.ocean[to]
	end)
	labelComponents(grid)
	for _, id in Content.provinceIds do
		grid.castle[id] = findCastle(grid, id) :: number
	end
	layRoads(grid)
	return grid
end

local cached: Grid? = nil

function MapGrid.get(): Grid
	local grid = cached or build()
	cached = grid
	return grid
end

-- The province under a point, if it is land.
function MapGrid.provinceAt(x: number, y: number): string?
	local cell = MapGrid.cellAt(x, y)
	return if cell then MapGrid.provinceOf(MapGrid.get(), cell) else nil
end

-- Whether a mountain wall or a closed corner stands between two provinces.
function MapGrid.blocked(grid: Grid, a: string, b: string): boolean
	return grid.blocked[blockKey(grid.index[a], grid.index[b])] == true
end

-- Every pair of provinces ("a b", a < b) that one step can take an army between.
function MapGrid.crossings(grid: Grid): { [string]: boolean }
	local found: { [string]: boolean } = {}
	for cell = 1, COLS * ROWS do
		local a = grid.province[cell]
		if a <= 0 then
			continue
		end
		for _, other in neighbours(cell) do
			local b = grid.province[other]
			if b > 0 and a ~= b and MapGrid.walkable(grid, cell, other) then
				local first, second = Content.provinceIds[a], Content.provinceIds[b]
				found[if first < second then `{first} {second}` else `{second} {first}`] = true
			end
		end
	end
	return found
end

return MapGrid
