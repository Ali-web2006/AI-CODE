-- Scenario S — Free movement: the hidden grid built from the drawn map, march paths and their
-- timing, mountain barriers and gate castles, sea voyages, and positions along a trip.

return function(t)
	local fx, expect, vr = t.fx, t.expect, t.vr
	local Content = fx.Content
	local MapData = vr.require("ReplicatedStorage.Shared.Data.World.MapData")
	local MapGrid = vr.require("ReplicatedStorage.Shared.Rules.MapGrid")
	local MovementRules = vr.require("ReplicatedStorage.Shared.Rules.MovementRules")
	local military = fx.GameConfig.Military
	local UNITS = { levy_spearmen = 3000, archers = 1250, light_cavalry = 750 }
	local GATES = { "bloody_gate", "kingsgrave", "moat_cailin", "the_twins", "yronwood" }

	local function castle(provinceId: string): (number, number)
		local position = Content.provinces[provinceId].position
		return position.x, position.y
	end

	local function march(from: string, to: string, world: { [string]: any }?): any
		local ax, ay = castle(from)
		local bx, by = castle(to)
		return MovementRules.march(ax, ay, bx, by, UNITS, world or {}, military)
	end

	local function total(plan): number
		return plan.days[#plan.days]
	end

	local function provincesOf(plan): { [string]: boolean }
		local seen = {}
		local length = total(plan)
		for step = 0, 400 do
			local x, y = MovementRules.at(plan, length * step / 400)
			local province = MapGrid.provinceAt(x, y)
			if province then
				seen[province] = true
			end
		end
		return seen
	end

	local function hostile(list: { string }): { [string]: boolean }
		local set = {}
		for _, id in list do
			set[id] = true
		end
		return set
	end

	-- The grid -----------------------------------------------------------------------------------

	t.test("every castle stands on its own land in the grid", function()
		local grid = MapGrid.get()
		for _, id in Content.provinceIds do
			local cell = grid.castle[id]
			expect.truthy(cell, `{id} has a castle cell`)
			expect.equal(MapGrid.provinceOf(grid, cell), id)
			local x, y = MapGrid.center(cell)
			local px, py = castle(id)
			expect.truthy(math.sqrt((x - px) ^ 2 + (y - py) ^ 2) <= 30, `{id}'s castle cell is at its castle`)
		end
	end)

	t.test("land crosses exactly where the map draws a border, never over barriers or closed corners", function()
		local crossings = MapGrid.crossings(MapGrid.get())
		local function pair(a: string, b: string): string
			return if a < b then `{a} {b}` else `{b} {a}`
		end
		local missing = {}
		for _, id in Content.provinceIds do
			for other, kind in Content.provinces[id].adjacent do
				if kind ~= "sea" and not crossings[pair(id, other)] then
					table.insert(missing, pair(id, other))
				end
			end
		end
		table.sort(missing)
		expect.equal(table.concat(missing, ", "), "", "borders that armies cannot walk across")
		for _, barrier in MapData.barriers do
			expect.falsy(crossings[pair(barrier[1], barrier[2])], `barrier {barrier[1]} {barrier[2]}`)
		end
		expect.falsy(crossings[pair("moat_cailin", "seagard")], "the corner at Seagard is closed")
		expect.falsy(crossings[pair("highgarden", "kingsgrave")], "the corner by Highgarden is closed")
	end)

	t.test("the islands are cut off and the rest of Westeros is one land", function()
		local grid = MapGrid.get()
		for _, id in Content.provinceIds do
			local island = Content.provinces[id].terrainId == "island"
			expect.equal(grid.component[grid.castle[id]] ~= grid.mainland, island, id)
		end
	end)

	t.test("the grid's shortest paths are truly shortest", function()
		local grid = MapGrid.get()
		local source = grid.castle.riverrun
		local weight = {}
		for cell = 1, MapGrid.COLS * MapGrid.ROWS do
			weight[cell] = 1 + (cell % 7) / 5
		end
		local dist = MapGrid.search(grid.land, { { cell = source, cost = 0 } }, weight)
		-- Reference: relax every step until nothing improves.
		local best = { [source] = 0 }
		repeat
			local changed = false
			for cell = 1, MapGrid.COLS * MapGrid.ROWS do
				if best[cell] then
					for edge = grid.land.first[cell], grid.land.first[cell + 1] - 1 do
						local next = grid.land.to[edge]
						local total = best[cell] + grid.land.length[edge] * (weight[cell] + weight[next]) / 2
						if not best[next] or total < best[next] - 1e-9 then
							best[next] = total
							changed = true
						end
					end
				end
			end
		until not changed
		local checked = 0
		for cell = 1, MapGrid.COLS * MapGrid.ROWS do
			if best[cell] then
				expect.near(dist[cell], best[cell], 1e-6)
				checked += 1
			else
				expect.equal(dist[cell], math.huge)
			end
		end
		expect.truthy(checked > 3000)
	end)

	-- Marching -------------------------------------------------------------------------------------

	t.test("march times stay close to what they were over the old lanes", function()
		-- Today's days for the same army (average of the two directions).
		local before = {
			{ "lannisport", "kings_landing", 39 }, { "winterfell", "riverrun", 60 }, { "sunspear", "kings_landing", 86 },
			{ "winterfell", "white_harbor", 13 }, { "winterfell", "moat_cailin", 22 }, { "highgarden", "oldtown", 14 },
			{ "riverrun", "harrenhal", 15 }, { "harrenhal", "kings_landing", 10 }, { "kings_landing", "bronzegate", 9 },
			{ "casterly_rock", "riverrun", 35 }, { "bitterbridge", "highgarden", 19 }, { "winterfell", "dreadfort", 12 },
			{ "highgarden", "kings_landing", 33 }, { "winterfell", "kings_landing", 79 }, { "oldtown", "sunspear", 85 },
		}
		local ratios = {}
		for _, case in before do
			local plan = march(case[1], case[2])
			expect.truthy(plan, `{case[1]} to {case[2]}`)
			local ratio = total(plan) / case[3]
			expect.truthy(ratio > 0.7 and ratio < 1.35, `{case[1]} to {case[2]}: {string.format("%.0f", total(plan))} days, was {case[3]}`)
			table.insert(ratios, ratio)
		end
		table.sort(ratios)
		local median = ratios[math.ceil(#ratios / 2)]
		expect.truthy(median > 0.88 and median < 1.12, `typical journey: {string.format("%.2f", median)} of the old time`)
	end)

	t.test("a march goes to the exact point asked for, in a deterministic way", function()
		local x, y = castle("winterfell")
		local plan = MovementRules.march(x, y, 420, 500, UNITS, {}, military)
		expect.truthy(plan)
		local endX, endY = MovementRules.at(plan, total(plan))
		expect.near(endX, 420, 0.01)
		expect.near(endY, 500, 0.01)
		expect.deepEqual(MovementRules.march(x, y, 420, 500, UNITS, {}, military), plan)
		expect.equal(MovementRules.march(x, y, 40, 40, UNITS, {}, military), nil, "nobody marches into the sea")
	end)

	t.test("faster men arrive sooner", function()
		local ax, ay = castle("highgarden")
		local bx, by = castle("kings_landing")
		local horse = MovementRules.march(ax, ay, bx, by, { light_cavalry = 1000 }, {}, military)
		local foot = MovementRules.march(ax, ay, bx, by, { levy_spearmen = 1000 }, {}, military)
		expect.truthy(total(horse) < total(foot) * 0.8)
	end)

	t.test("positions along a trip run from the start to the end", function()
		local plan = march("highgarden", "kings_landing")
		local x, y, kind = MovementRules.at(plan, 0)
		expect.near(x, 315, 0.01)
		expect.near(y, 1553, 0.01)
		expect.equal(kind, "march")
		local previous, travelled = { x, y }, 0
		for day = 1, math.ceil(total(plan)) do
			local nx, ny = MovementRules.at(plan, day)
			travelled += math.sqrt((nx - previous[1]) ^ 2 + (ny - previous[2]) ^ 2)
			expect.truthy(math.sqrt((nx - previous[1]) ^ 2 + (ny - previous[2]) ^ 2) < 22, "no jumps")
			previous = { nx, ny }
		end
		expect.truthy(travelled > 300)
		expect.near(previous[1], 647, 0.01)
	end)

	-- Gate castles ---------------------------------------------------------------------------------

	t.test("the gate castles are the only doors to the North, the Vale and Dorne", function()
		for _, id in GATES do
			expect.truthy(Content.provinces[id].gate, `{id} is a gate`)
		end
		local shut = { gates = hostile(GATES) }
		expect.equal(march("winterfell", "riverrun", shut), nil)
		expect.equal(march("harrenhal", "the_eyrie", shut), nil)
		expect.equal(march("highgarden", "sunspear", shut), nil)
		expect.truthy(march("highgarden", "kings_landing", shut), "the south is still open to itself")
	end)

	t.test("an enemy cannot march through a gate castle, only up to it and back the way it came", function()
		local world = { gates = hostile({ "the_twins" }) }
		expect.equal(march("winterfell", "riverrun", world), nil)
		local ax, ay = castle("winterfell")
		local bx, by = castle("riverrun")
		expect.equal(MovementRules.blockingGate(ax, ay, bx, by, UNITS, world, military), "the_twins")
		expect.truthy(march("winterfell", "the_twins", world), "up to the gate")
		-- Standing at the Twins, having come down from Moat Cailin.
		local back = { gates = world.gates, cameFrom = "moat_cailin" }
		expect.truthy(march("the_twins", "winterfell", back), "back north")
		expect.equal(march("the_twins", "riverrun", back), nil, "not onwards")
		local plan = march("winterfell", "riverrun")
		expect.truthy(provincesOf(plan).the_twins, "with the castle taken, the road runs through")
	end)

	-- The sea --------------------------------------------------------------------------------------

	local function voyage(from: string, to: string, extra: { [string]: any }?): any
		local ax, ay = castle(from)
		local bx, by = castle(to)
		local world = { friendly = function()
			return true
		end }
		for key, value in extra or {} do
			(world :: any)[key] = value
		end
		return MovementRules.voyage(ax, ay, bx, by, UNITS, world, military)
	end

	t.test("a voyage loads, sails round the coast and unloads", function()
		local plan = voyage("sunspear", "kings_landing")
		expect.equal(plan.parts.load, 5, "a friendly port")
		expect.equal(plan.parts.unload, 5)
		expect.truthy(plan.parts.sail > 20 and plan.parts.sail < 32, `sail {plan.parts.sail}`)
		expect.near(total(plan), plan.parts.march + 5 + plan.parts.sail + 5, 0.01)
		expect.truthy(total(plan) < total(march("sunspear", "kings_landing")), "quicker than marching")
		local kinds = {}
		for _, kind in plan.kinds do
			kinds[kind] = true
		end
		expect.truthy(kinds.load and kinds.sail and kinds.unload)
		local length = total(plan)
		local ax, ay = castle("sunspear")
		local bx, by = castle("kings_landing")
		for step = 0, 200 do
			local x, y, kind = MovementRules.at(plan, length * step / 200)
			-- Beside the two quays the ships are still close inshore.
			local inshore = (x - ax) ^ 2 + (y - ay) ^ 2 < 60 ^ 2 or (x - bx) ^ 2 + (y - by) ^ 2 < 60 ^ 2
			if kind == "sail" and not inshore then
				local land = MapGrid.provinceAt(x, y)
				expect.equal(land, nil, `the fleet stays at sea (step {step})`)
			end
		end
	end)

	t.test("going by sea really goes by sea, even when walking is quicker", function()
		local function voyage(from: string, to: string): any
			local ax, ay = castle(from)
			local bx, by = castle(to)
			return MovementRules.voyage(ax, ay, bx, by, UNITS, {}, military)
		end
		-- West coast to east coast: the fleet has to round Dorne.
		local long = voyage("lannisport", "kings_landing")
		expect.truthy(long ~= nil and long.parts.sail > 30, `sailed {long and long.parts.sail} days`)
		for _, pair in { { "winterfell", "riverrun" }, { "oldtown", "highgarden" }, { "winterfell", "moat_cailin" }, { "gulltown", "duskendale" } } do
			local plan = voyage(pair[1], pair[2])
			expect.truthy(plan == nil or plan.parts.sail >= 1, `{pair[1]} to {pair[2]}: {plan and plan.parts.sail} days at sea`)
		end
	end)

	t.test("landing away from a port is slow, and a port held by an enemy is no port", function()
		local beach = voyage("pyke", "wolfswood")
		expect.equal(beach.parts.load, 5, "Pyke is an island castle")
		expect.equal(beach.parts.unload, 10, "a beach")
		expect.truthy(beach.parts.march > 0, "then overland to Deepwood Motte")
		local hostilePort = voyage("sunspear", "kings_landing", { friendly = function(id)
			return id ~= "kings_landing"
		end })
		expect.equal(hostilePort.parts.unload, 10)
		local crowded = voyage("pyke", "wolfswood", { shortOfShips = true })
		expect.equal(crowded.parts.load, 10, "ferried off in whatever boats there are")
	end)
end
