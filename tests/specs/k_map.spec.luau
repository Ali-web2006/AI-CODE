-- Scenario K — World map configuration (Data/World/MapData, SigilArt) and the polygon helpers the
-- map renderer relies on. Presentation data only, but every reference must resolve: a broken id
-- would leave land unclickable or unpainted.

return function(t)
	local fx, expect, vr = t.fx, t.expect, t.vr
	local MapData = vr.require("ReplicatedStorage.Shared.Data.World.MapData")
	local SigilArt = vr.require("ReplicatedStorage.Shared.Data.World.SigilArt")
	local Polygon = vr.require("ReplicatedStorage.Shared.Util.Polygon")
	local Content = fx.Content

	local SEATS = {
		stark = "Winterfell", arryn = "The Eyrie", tully = "Riverrun", greyjoy = "Pyke", lannister = "Casterly Rock",
		tyrell = "Highgarden", baratheon = "Storm's End", martell = "Sunspear",
	}

	local function isHex(value: any): boolean
		return type(value) == "string" and string.match(value, "^#%x%x%x%x%x%x$") ~= nil
	end

	local function insideCanvas(x: number, y: number): boolean
		return x >= 0 and y >= 0 and x <= MapData.width and y <= MapData.height
	end

	local function validPath(path: { number }, where: string)
		expect.truthy(#path >= 6 and #path % 2 == 0, `{where}: a path needs at least 3 points`)
		for i = 1, #path - 1, 2 do
			expect.truthy(insideCanvas(path[i], path[i + 1]), `{where}: point {path[i]},{path[i + 1]} is outside the canvas`)
		end
		expect.truthy(Polygon.area(path) > 0, `{where}: zero area`)
	end

	local houses, regions = {}, {}
	for _, house in MapData.houses do
		houses[house.id] = house
	end
	for _, region in MapData.regions do
		regions[region.id] = region
	end

	local boundsOf = setmetatable({}, { __mode = "k" })
	local function containedIn(paths: { { number } }, x: number, y: number): boolean
		for _, path in paths do
			local b = boundsOf[path]
			if not b then
				b = Polygon.bounds(path)
				boundsOf[path] = b
			end
			if x >= b.minX and x <= b.maxX and y >= b.minY and y <= b.maxY and Polygon.contains(path, x, y) then
				return true
			end
		end
		return false
	end

	t.test("the map has exactly the great houses of 297 AC", function()
		local great = 0
		for _, house in MapData.houses do
			if not house.minor then
				great += 1
			end
		end
		expect.equal(great, 8, "eight great houses; the Targaryens are in exile (minor houses are flagged minor)")
		expect.falsy(houses.targaryen, "House Targaryen is not on the 297 AC map")
		for id, seat in SEATS do
			local house = houses[id]
			expect.truthy(house ~= nil, `house {id} is on the map`)
			expect.truthy(#house.shadeColors >= 4, `{id} has a palette for the map generator`)
			expect.equal(house.seat, seat, `{id} seat`)
			for _, field in { "name", "regionName" } do
				expect.truthy(type(house[field]) == "string" and house[field] ~= "", `{id} has a {field}`)
			end
			expect.truthy(house.label and insideCanvas(house.label.x, house.label.y), `{id} label position`)
		end
	end)

	t.test("every region references a valid house, and regions match the game's regions", function()
		expect.equal(#MapData.regions, #Content.raw.regions, "one map region per game region")
		local claimed = {}
		for _, region in MapData.regions do
			expect.truthy(houses[region.houseId] ~= nil, `region {region.id} references house {region.houseId}`)
			expect.truthy(Content.regions[region.id] ~= nil, `region {region.id} is a game region`)
			claimed[region.houseId] = true
			-- The ruling house really holds land there at the start of the campaign.
			local holds = false
			for provinceId, setup in Content.getBookmark("long_summer_297").provinces do
				if Content.provinces[provinceId].regionId == region.id and setup.ownerHouseId == region.houseId then
					holds = true
				end
			end
			expect.truthy(holds, `{region.houseId} holds a province in {region.id} in 297 AC`)
			expect.truthy(#region.paths >= 1, `region {region.id} has an outline`)
			for index, path in region.paths do
				validPath(path, `region {region.id} path {index}`)
			end
		end
		for id in SEATS do
			expect.truthy(claimed[id], `{id} rules a region`)
		end
		local crownlands = regions.crownlands
		expect.equal(crownlands.houseId, "baratheon", "the Crownlands belong to the crown, House Baratheon")
		expect.truthy(crownlands.shadeColors and crownlands.label, "the Crownlands have their own palette and label spot")
	end)

	t.test("sub-territories split each region 4-10 ways and select real provinces of that region", function()
		local perRegion, perProvince, ids = {}, {}, {}
		for _, sub in MapData.subTerritories do
			expect.falsy(ids[sub.id], `duplicate sub-territory {sub.id}`)
			ids[sub.id] = true
			local region = regions[sub.regionId]
			expect.truthy(region ~= nil, `{sub.id} region`)
			local province = Content.provinces[sub.provinceId]
			expect.truthy(province ~= nil, `{sub.id} province {sub.provinceId}`)
			expect.equal(province.regionId, sub.regionId, `{sub.id} province lies in its region`)
			local house = houses[sub.houseId or region.houseId]
			expect.truthy(house ~= nil, `{sub.id} house`)
			local palette = if sub.houseId == nil and region.shadeColors then region.shadeColors else house.shadeColors
			expect.truthy(sub.shade >= 1 and sub.shade <= #palette, `{sub.id} shade index`)
			for index, path in sub.paths do
				validPath(path, `{sub.id} path {index}`)
			end
			perRegion[sub.regionId] = (perRegion[sub.regionId] or 0) + 1
			perProvince[sub.provinceId] = true
		end
		for _, region in MapData.regions do
			local count = perRegion[region.id] or 0
			expect.truthy(count >= 4 and count <= 10, `{region.id} has {count} sub-territories`)
		end
		for _, provinceId in Content.provinceIds do
			expect.truthy(perProvince[provinceId], `province {provinceId} has land on the map`)
		end
	end)

	t.test("areas never overlap and region outlines enclose exactly their sub-territories", function()
		local step = 9
		local checked = 0
		for y = 3, MapData.height, step do
			for x = 2, MapData.width, step do
				local owners = 0
				local subRegion = nil
				for _, sub in MapData.subTerritories do
					if containedIn(sub.paths, x, y) then
						owners += 1
						subRegion = sub.regionId
					end
				end
				for _, feature in MapData.specialFeatures do
					if containedIn(feature.paths, x, y) then
						owners += 1
					end
				end
				expect.truthy(owners <= 1, `point {x},{y} is covered {owners} times`)
				for _, region in MapData.regions do
					local inRegion = containedIn(region.paths, x, y)
					expect.equal(inRegion, subRegion == region.id, `point {x},{y}: region {region.id} outline agrees with its sub-territories`)
				end
				checked += 1
			end
		end
		expect.truthy(checked > 20000, "sampled the whole canvas")
	end)

	t.test("locations: required places, valid kinds, and each holding sits in its own province", function()
		local byName, ids, holdings = {}, {}, {}
		for _, location in MapData.locations do
			expect.falsy(ids[location.id], `duplicate location {location.id}`)
			ids[location.id] = true
			byName[location.name] = location
			expect.truthy(table.find({ "seat", "city", "port", "landmark" }, location.type) ~= nil, `{location.id} type`)
			expect.truthy(insideCanvas(location.x, location.y), `{location.id} position`)
			local provinceId = location.provinceId
			if provinceId then
				expect.falsy(holdings[provinceId], `{provinceId} has one holding on the map`)
				holdings[provinceId] = location
				local inside = false
				for _, sub in MapData.subTerritories do
					if sub.provinceId == provinceId and containedIn(sub.paths, location.x, location.y) then
						inside = true
					end
				end
				expect.truthy(inside, `{location.name} lies on its province's land`)
				local province = Content.provinces[provinceId]
				expect.equal(province.position.x, location.x, `{provinceId} position x matches the map`)
				expect.equal(province.position.y, location.y, `{provinceId} position y matches the map`)
				expect.equal(location.name, province.holding.name, `{provinceId} holding name`)
			end
		end
		for _, name in {
			"Castle Black", "Winterfell", "White Harbor", "Moat Cailin", "The Twins", "Riverrun", "The Eyrie", "Gulltown",
			"Pyke", "Casterly Rock", "Lannisport", "King's Landing", "Dragonstone", "Highgarden", "Oldtown", "Storm's End", "Sunspear",
		} do
			expect.truthy(byName[name] ~= nil, `location {name}`)
		end
		for _, provinceId in Content.provinceIds do
			expect.truthy(holdings[provinceId] ~= nil, `{provinceId} has a clickable holding`)
		end
		for id, seat in SEATS do
			local location = byName[seat]
			expect.truthy(location.type == "seat" or location.type == "city", `{seat} is drawn as a seat or city ({id})`)
		end
	end)

	t.test("special features: Beyond the Wall, the Wall band, the Gift and the Stepstones", function()
		local features = {}
		for _, feature in MapData.specialFeatures do
			features[feature.id] = feature
			expect.truthy(isHex(feature.color), `{feature.id} colour`)
			expect.truthy(#feature.paths >= 1, `{feature.id} has an outline`)
		end
		expect.equal(features.beyond_the_wall.color, "#9A9A9A")
		expect.equal(features.the_wall.color, "#000000")
		expect.equal(features.the_gift.color, "#000000")
		local wall = Polygon.bounds(features.the_wall.paths[1])
		expect.truthy(wall.maxY - wall.minY < 30, "the Wall is a thin line, not a band")
		expect.truthy(wall.maxX - wall.minX > 170 and wall.maxX - wall.minX < 220, "the Wall runs from the Gorge to Eastwatch")
		for _, location in MapData.locations do
			if location.id == "castle_black" then
				expect.truthy(location.x > wall.minX and location.x < wall.maxX and math.abs(location.y - wall.minY) < 15, "Castle Black stands at the Wall")
			end
		end
		local gift = features.the_gift.paths[1]
		local gx, gy = Polygon.centroid(gift)
		expect.truthy(gy > wall.minY and gy < 190, "the Gift lies just south of the Wall")
		expect.truthy(gx > wall.minX and gx < wall.maxX, "the Gift is under the Wall")
		expect.truthy(#features.stepstones.paths >= 3, "the Stepstones are a scatter of islets")
	end)

	t.test("province outlines are the union of their sub-territories", function()
		for _, provinceId in Content.provinceIds do
			local paths, total = {}, 0
			for _, sub in MapData.subTerritories do
				if sub.provinceId == provinceId then
					for _, path in sub.paths do
						table.insert(paths, path)
						total += Polygon.area(path)
					end
				end
			end
			local loops = Polygon.unionOutline(paths)
			local signed, edges = 0, 0
			for _, loop in loops do
				signed += Polygon.signedArea2(loop) / 2
				edges += #loop // 2
			end
			expect.near(math.abs(signed), total, 1e-6, `{provinceId}: the outline encloses exactly its land`)
			local own = 0
			for _, path in paths do
				own += #path // 2
			end
			expect.truthy(if #paths > 1 then edges <= own else edges == own, `{provinceId}: no more edges than its parts`)
		end
		-- Two squares sharing a side are one rectangle.
		local joined = Polygon.unionOutline({ { 0, 0, 1, 0, 1, 1, 0, 1 }, { 1, 0, 2, 0, 2, 1, 1, 1 } })
		expect.equal(#joined, 1)
		expect.equal(#joined[1], 12, "six corners; the shared side is gone")
	end)

	t.test("minor houses name the great house they are sworn to", function()
		expect.equal(Content.houses.frey.liege, "tully")
		expect.equal(Content.houses.bolton.liege, "stark")
		for _, houseId in Content.houseIds do
			local liege = Content.houses[houseId].liege
			expect.truthy(liege == nil or (Content.houses[liege] ~= nil and Content.houses[liege].liege == nil), `{houseId}: its liege is a sovereign house`)
		end
	end)

	t.test("crests: art for every great house, inside the 100x120 shield box", function()
		for id in SEATS do
			local art = SigilArt[id]
			expect.truthy(art ~= nil and #art.layers >= 3, `{id} has sigil art`)
			local triangles = 0
			for _, layer in art.layers do
				expect.truthy(isHex(layer.color), `{id} layer colour`)
				expect.equal(#layer.tris % 6, 0, `{id} triangles are complete`)
				for i = 1, #layer.tris - 1, 2 do
					local x, y = layer.tris[i], layer.tris[i + 1]
					expect.truthy(x >= 0 and x <= 100 and y >= 0 and y <= 120, `{id} art stays in its box`)
				end
				triangles += #layer.tris // 6
			end
			expect.truthy(triangles <= 260, `{id} art is light enough to render ({triangles} triangles)`)
			local low = 0
			for _, layer in art.low do
				expect.truthy(isHex(layer.color), `{id} low-detail layer colour`)
				expect.equal(#layer.tris % 6, 0, `{id} low-detail triangles are complete`)
				low += #layer.tris // 6
			end
			expect.truthy(low >= 10 and low <= 100, `{id} has a light low-detail variant for banners ({low} triangles)`)
		end
	end)

	t.test("polygon helpers: exact triangulation of every map outline and of awkward shapes", function()
		local function triangleArea(tris: { number }): number
			local sum = 0
			for i = 1, #tris, 6 do
				sum += math.abs((tris[i + 2] - tris[i]) * (tris[i + 5] - tris[i + 1]) - (tris[i + 3] - tris[i + 1]) * (tris[i + 4] - tris[i])) / 2
			end
			return sum
		end
		local shapes = {
			{ 0, 0, 10, 0, 10, 10, 0, 10 }, -- square
			{ 0, 0, 10, 0, 10, 4, 4, 4, 4, 10, 0, 10 }, -- concave L
			{ 0, 0, 5, 0, 10, 0, 10, 10, 0, 10 }, -- collinear point
			{ 0, 10, 10, 10, 10, 0, 0, 0 }, -- other winding
			{ 0, 0, 6, 2, 12, 0, 10, 6, 12, 12, 6, 9, 0, 12, 2, 6 }, -- star-like
		}
		for _, sub in MapData.subTerritories do
			for _, path in sub.paths do
				table.insert(shapes, path)
			end
		end
		for _, feature in MapData.specialFeatures do
			for _, path in feature.paths do
				table.insert(shapes, path)
			end
		end
		for index, path in shapes do
			local tris = Polygon.triangulate(path)
			local area = Polygon.area(path)
			expect.near(triangleArea(tris), area, area * 1e-6 + 1e-6, `shape {index} is covered exactly`)
		end
		expect.truthy(Polygon.contains({ 0, 0, 10, 0, 10, 4, 4, 4, 4, 10, 0, 10 }, 2, 8), "inside the L")
		expect.falsy(Polygon.contains({ 0, 0, 10, 0, 10, 4, 4, 4, 4, 10, 0, 10 }, 8, 8), "outside the L")
	end)

	-- What is drawn is what armies can cross (milestone 3). ------------------------------------

	-- Length of border (map units) each pair of provinces shares, measured on the drawn land.
	local function drawnBorders(): { [string]: number }
		local CELL, NEAR = 12, 1.5
		local cells: { [string]: { any } } = {}
		local segments = {}
		for _, piece in MapData.subTerritories do
			for _, path in piece.paths do
				local n = #path // 2
				for i = 1, n do
					local j = i % n + 1
					local segment = { piece.provinceId, path[2 * i - 1], path[2 * i], path[2 * j - 1], path[2 * j] }
					table.insert(segments, segment)
					for cx = math.floor((math.min(segment[2], segment[4]) - NEAR) / CELL), math.floor((math.max(segment[2], segment[4]) + NEAR) / CELL) do
						for cy = math.floor((math.min(segment[3], segment[5]) - NEAR) / CELL), math.floor((math.max(segment[3], segment[5]) + NEAR) / CELL) do
							local key = `{cx}:{cy}`
							cells[key] = cells[key] or {}
							table.insert(cells[key], segment)
						end
					end
				end
			end
		end
		local function distance(x: number, y: number, s: any): number
			local dx, dy = s[4] - s[2], s[5] - s[3]
			local length = dx * dx + dy * dy
			local at = if length > 0 then math.clamp(((x - s[2]) * dx + (y - s[3]) * dy) / length, 0, 1) else 0
			return math.sqrt((x - s[2] - at * dx) ^ 2 + (y - s[3] - at * dy) ^ 2)
		end
		local borders: { [string]: number } = {}
		for _, s in segments do
			local length = math.sqrt((s[4] - s[2]) ^ 2 + (s[5] - s[3]) ^ 2)
			local steps = math.max(1, math.ceil(length / 3))
			for step = 1, steps do
				local t_ = (step - 0.5) / steps
				local x, y = s[2] + (s[4] - s[2]) * t_, s[3] + (s[5] - s[3]) * t_
				local touched: { [string]: boolean } = {}
				for _, other in cells[`{math.floor(x / CELL)}:{math.floor(y / CELL)}`] or {} do
					if other[1] ~= s[1] and not touched[other[1]] and distance(x, y, other) <= NEAR then
						touched[other[1]] = true
						local key = if s[1] < other[1] then `{s[1]} {other[1]}` else `{other[1]} {s[1]}`
						borders[key] = (borders[key] or 0) + length / steps / 2 -- each side measures it once
					end
				end
			end
		end
		return borders
	end

	local borders = drawnBorders()
	local function pair(a: string, b: string): string
		return if a < b then `{a} {b}` else `{b} {a}`
	end
	local routes: { [string]: string } = {}
	for _, id in Content.provinceIds do
		for other, kind in Content.provinces[id].adjacent do
			if kind ~= "sea" then
				routes[pair(id, other)] = kind
			end
		end
	end
	local barriers: { [string]: boolean } = {}
	for _, barrier in MapData.barriers do
		barriers[pair(barrier[1], barrier[2])] = true
	end

	t.test("every border drawn can be marched across or is marked as mountains", function()
		local open = {}
		for key, length in borders do
			if length >= 15 and not routes[key] and not barriers[key] then
				table.insert(open, `{key} ({math.floor(length)})`)
			end
		end
		table.sort(open)
		expect.equal(table.concat(open, ", "), "", "drawn borders with no route and no barrier")
	end)

	t.test("every march route joins land that touches, and barriers stand on real borders", function()
		local apart = {}
		for key in routes do
			if (borders[key] or 0) <= 0 then
				table.insert(apart, key)
			end
		end
		table.sort(apart)
		expect.equal(table.concat(apart, ", "), "", "routes between provinces that do not touch")
		for key in barriers do
			expect.truthy((borders[key] or 0) >= 15, `barrier {key} is on no border`)
			expect.falsy(routes[key], `barrier {key} also has a route`)
		end
	end)

	t.test("sharedRuns keeps the stretches of one outline that run along another", function()
		local left = { 0, 0, 10, 0, 10, 5, 10, 10, 0, 10 }
		local right = { 11, 0, 20, 0, 20, 10, 11, 10 }
		expect.deepEqual(Polygon.sharedRuns(left, { right }, 2), { { 10, 0, 10, 5, 10, 10 } })
		-- A run that wraps past the first point stays one line.
		local turned = { 10, 5, 10, 10, 0, 10, 0, 0, 10, 0 }
		expect.deepEqual(Polygon.sharedRuns(turned, { right }, 2), { { 10, 0, 10, 5, 10, 10 } })
		expect.deepEqual(Polygon.sharedRuns(left, { { 30, 0, 40, 0, 40, 10 } }, 2), {})
	end)

	t.test("borders between neighbours: the land they share, never the sea, each once", function()
		-- Two squares side by side; the second has a point of its own along the shared side.
		local right = { 10, 0, 20, 0, 20, 10, 10, 10, 10, 5 }
		local expected = { { a = "left", b = "right", path = { 10, 0, 10, 5, 10, 10 } } }
		local left = { 0, 0, 10, 0, 10, 5, 10, 10, 0, 10 }
		expect.deepEqual(Polygon.borders({ left = { left }, right = { right } }, { "left", "right" }, 0.5), expected)
		-- A run that wraps past the first point stays one line.
		local turned = { 10, 5, 10, 10, 0, 10, 0, 0, 10, 0 }
		expect.deepEqual(Polygon.borders({ left = { turned }, right = { right } }, { "left", "right" }, 0.5), expected)
		-- A short piece of coast that ends on the border stays coast: only its far end is close.
		local stub = { 0, 0, 9.2, 0, 10, 0, 10, 10, 0, 10 }
		local square = { 10, 0, 20, 0, 20, 10, 10, 10 }
		expect.deepEqual(Polygon.borders({ left = { stub }, right = { square } }, { "left", "right" }, 0.5), { { a = "left", b = "right", path = { 10, 0, 10, 10 } } })

		local outlines = {}
		for _, id in Content.provinceIds do
			local paths = {}
			for _, piece in MapData.subTerritories do
				if piece.provinceId == id then
					for _, path in piece.paths do
						table.insert(paths, path)
					end
				end
			end
			outlines[id] = Polygon.unionOutline(paths)
		end
		local neighbours, total = {}, 0
		for _, border in Polygon.borders(outlines, Content.provinceIds, 0.5) do
			neighbours[border.a], neighbours[border.b] = true, true
			for i = 1, #border.path - 3, 2 do
				total += math.sqrt((border.path[i + 2] - border.path[i]) ^ 2 + (border.path[i + 3] - border.path[i + 1]) ^ 2)
			end
		end
		local islands = {}
		for _, id in Content.provinceIds do
			if not neighbours[id] then
				table.insert(islands, id)
			end
		end
		table.sort(islands)
		expect.deepEqual(islands, { "dragonstone", "harlaw", "pyke", "the_arbor" })
		expect.truthy(total > 8000 and total < 9000, `{total} map units of land border`)
	end)

	t.test("every barrier has a border line to draw", function()
		local outlines = {}
		for _, id in Content.provinceIds do
			local paths = {}
			for _, piece in MapData.subTerritories do
				if piece.provinceId == id then
					for _, path in piece.paths do
						table.insert(paths, path)
					end
				end
			end
			outlines[id] = Polygon.unionOutline(paths)
		end
		for _, barrier in MapData.barriers do
			local length = 0
			for _, path in outlines[barrier[1]] do
				for _, run in Polygon.sharedRuns(path, outlines[barrier[2]], 2) do
					for i = 3, #run - 1, 2 do
						length += math.sqrt((run[i] - run[i - 2]) ^ 2 + (run[i + 1] - run[i - 1]) ^ 2)
					end
				end
			end
			expect.truthy(length >= 12, `barrier {barrier[1]} {barrier[2]}: only {math.floor(length)} of border to draw`)
		end
	end)

	t.test("Dragonstone is only its island", function()
		for key, length in borders do
			expect.falsy(string.find(key, "dragonstone", 1, true) and length > 0, `dragonstone touches {key}`)
		end
	end)

	t.test("the chokepoints hold: Moat Cailin, the Bloody Gate and the two Dornish passes", function()
		local function crossings(regionId: string): string
			local doors = {}
			for _, id in Content.provinceIds do
				if Content.provinces[id].regionId == regionId then
					for other, kind in Content.provinces[id].adjacent do
						if kind ~= "sea" and Content.provinces[other].regionId ~= regionId then
							doors[id] = true
						end
					end
				end
			end
			local list = {}
			for id in doors do
				table.insert(list, id)
			end
			table.sort(list)
			return table.concat(list, " ")
		end
		expect.equal(crossings("north"), "moat_cailin")
		expect.equal(crossings("vale"), "bloody_gate")
		expect.equal(crossings("dorne"), "kingsgrave yronwood")
		expect.truthy(Content.provinces.yronwood.adjacent.the_marches, "the Boneway")
		expect.truthy(Content.provinces.kingsgrave.adjacent.the_marches, "the Prince's Pass")
	end)
end
