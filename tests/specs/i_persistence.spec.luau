-- Scenario I — Persistence: the versioned save format round-trips through JSON, malformed saves
-- are rejected without touching live state, transient failures retry with backoff, concurrent
-- writers cannot overwrite newer data, and unavailable storage does not affect gameplay.

return function(t)
	local fx, expect, vr = t.fx, t.expect, t.vr
	local Codes = fx.Protocol.ResultCodes
	local Commands = fx.Protocol.Commands
	local MovementRules = vr.require("ReplicatedStorage.Shared.Rules.MovementRules")
	local Serializer = fx.CampaignSerializer

	local function jsonRoundTrip(value)
		return fx.codec.decode(fx.codec.encode(value))
	end

	t.test("a fresh campaign round-trips through serialize -> JSON -> deserialize", function()
		local state = fx.newState()
		local record = jsonRoundTrip(Serializer.serialize(state, 1700000000, "stark"))
		local result = Serializer.deserialize(record, fx.GameConfig)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		expect.deepEqual(result.warnings, {})
		expect.deepEqual(result.state, state)
	end)

	t.test("a campaign after years of AI play round-trips exactly", function()
		local sim = fx.newSim({ seed = 31 })
		for _ = 1, 30 do
			sim:advanceToNextMonth()
		end
		sim.state.clock.paused = true -- loaded campaigns always start paused
		local record = jsonRoundTrip(Serializer.serialize(sim.state, 1700000000, nil))
		local result = Serializer.deserialize(record, fx.GameConfig)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		expect.deepEqual(result.state, sim.state)
	end)

	t.test("malformed saves are rejected with a reason", function()
		local good = Serializer.serialize(fx.newState(), 1, nil)
		local function broken(mutate)
			local record = jsonRoundTrip(good)
			mutate(record)
			return Serializer.deserialize(record, fx.GameConfig)
		end
		local cases = {
			{ "wrong format", function(r) r.format = "Other" end, "not an Iron Throne campaign save" },
			{ "newer schema", function(r) r.schemaVersion = 99 end, "newer than this server" },
			{ "unknown province", function(r) r.campaign.provinces.atlantis = { ownerHouseId = "stark", development = 1 } end, "no longer exists" },
			{ "bad treasury", function(r) r.campaign.houses.stark.treasury = "lots" end, "house 'stark' is malformed" },
			{ "bad owner", function(r) r.campaign.provinces.winterfell.ownerHouseId = "targaryen" end, "owner 'targaryen' does not exist" },
			{ "bad development", function(r) r.campaign.provinces.winterfell.development = 99 end, "out of range" },
			{ "inconsistent clock", function(r) r.campaign.clock.lastProcessedMonthIndex = 0 end, "lastProcessedMonthIndex" },
			{ "bad rng", function(r) r.campaign.rngState = 0 end, "rng state is invalid" },
			{ "unknown trait", function(r) r.campaign.characters.eddard_stark.traits = { "telepathic" } end, "unknown trait" },
		}
		for _, case in cases do
			local result = broken(case[2])
			expect.falsy(result.ok, `{case[1]} should be rejected`)
			expect.anyContains(result.errors, case[3], case[1])
		end
	end)

	-- A campaign with armies in every state: marching, sailing, loading from an island without
	-- ships enough, gathering, leaderless, idle; plus emptied and refilling levy pools.
	local function campaignWithArmies()
		local sim = fx.newSim({
			seed = 77,
			config = fx.config({ ["AI.MaxEvaluationsPerMonth"] = 0, ["Military.ShipCapacity"] = 30 }),
			human = { stark = true, greyjoy = true },
		})
		local stark = { kind = "player", userId = 1, houseId = "stark" }
		local greyjoy = { kind = "player", userId = 2, houseId = "greyjoy" }
		local function order(actor, command, payload)
			expect.result(sim:submit(actor, command, payload), Codes.Ok, command)
		end
		order(stark, Commands.RaiseAllLevies, { provinceId = "white_harbor" })
		order(stark, Commands.SplitArmy, { armyId = "army_1" })
		order(greyjoy, Commands.RaiseArmy, { provinceId = "pyke" })
		order(greyjoy, Commands.RaiseArmy, { provinceId = "harlaw" })
		local x, y = MovementRules.castle("lannisport")
		order(greyjoy, Commands.SailArmy, { armyId = "army_7", x = x, y = y })
		order(greyjoy, Commands.SailArmy, { armyId = "army_8", x = x, y = y })
		for _ = 1, 6 do
			sim:advanceDay()
		end
		sim.state.clock.paused = true -- loaded campaigns always start paused
		return sim
	end

	t.test("a campaign with armies on the march round-trips exactly", function()
		local sim = campaignWithArmies()
		local armies = sim.state.armies
		local today = fx.CalendarDate.toDayNumber(sim.state.clock.date)
		expect.equal(MovementRules.activity(armies.army_7, today), "sail", "one fleet at sea")
		expect.equal(MovementRules.activity(armies.army_8, today), "load", "one army still loading its boats")
		expect.truthy(armies.army_2.gather and armies.army_2.trip ~= nil, "levies marching to the rally")
		expect.equal(armies.army_6.commanderId, nil, "a leaderless army")
		local record = jsonRoundTrip(Serializer.serialize(sim.state, 1700000000, "stark"))
		expect.equal(record.schemaVersion, sim.config.SchemaVersion)
		local result = Serializer.deserialize(record, sim.config)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		expect.deepEqual(result.warnings, {})
		expect.deepEqual(result.state, sim.state)
	end)

	t.test("a schema 1 save loads with full levy pools and no armies", function()
		local state = fx.newState()
		local record = jsonRoundTrip(Serializer.serialize(state, 1, nil))
		record.schemaVersion = 1
		record.campaign.armies = nil
		record.campaign.nextArmySerial = nil
		for _, province in record.campaign.provinces do
			province.levies = nil
			province.garrisonTroops = nil
		end
		local result = Serializer.deserialize(record, fx.GameConfig)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		expect.deepEqual(result.warnings, {}, "no warnings for the new fields")
		expect.deepEqual(result.state, state, "identical to a fresh campaign")
		expect.equal(result.state.schemaVersion, fx.GameConfig.SchemaVersion)

		-- Pools are sized to the saved development, not the bookmark's.
		record = jsonRoundTrip(Serializer.serialize(state, 1, nil))
		record.schemaVersion = 1
		record.campaign.armies = nil
		record.campaign.nextArmySerial = nil
		for _, province in record.campaign.provinces do
			province.levies = nil
			province.garrisonTroops = nil
		end
		record.campaign.provinces.winterfell.development = 6
		result = Serializer.deserialize(record, fx.GameConfig)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		local winterfell = result.state.provinces.winterfell
		expect.equal(winterfell.levies, 15400, "(1,200 + 1,700 * 6) * 1.35, full")
		expect.equal(winterfell.garrisonTroops, 1100)
		expect.deepEqual(result.state.armies, {})
		expect.equal(result.state.nextArmySerial, 1)
	end)

	t.test("malformed armies and pools are rejected with a reason", function()
		local sim = campaignWithArmies()
		local good = Serializer.serialize(sim.state, 1, nil)
		local function broken(mutate)
			local record = jsonRoundTrip(good)
			mutate(record)
			return Serializer.deserialize(record, sim.config)
		end
		local cases = {
			{ "armies missing", function(r) r.campaign.armies = nil end, "armies are missing" },
			{ "bad army counter", function(r) r.campaign.nextArmySerial = "nine" end, "army id counter is invalid" },
			{ "army counter behind", function(r) r.campaign.nextArmySerial = 3 end, "serial is not below" },
			{ "bad army id", function(r) r.campaign.armies["army x"] = r.campaign.armies.army_1 end, "not of the form army_<serial>" },
			{ "unknown army house", function(r) r.campaign.armies.army_1.houseId = "targaryen" end, "unknown house 'targaryen'" },
			{ "unknown army province", function(r) r.campaign.armies.army_1.locationId = "atlantis" end, "unknown province 'atlantis'" },
			{ "unknown unit", function(r) r.campaign.armies.army_1.units.dragons = 3 end, "unknown unit 'dragons'" },
			{ "fractional men", function(r) r.campaign.armies.army_1.units.archers = 1.5 end, "invalid head count" },
			{ "no men", function(r) r.campaign.armies.army_1.units = {} end, "has no units" },
			{ "zero men", function(r) r.campaign.armies.army_1.units.archers = 0 end, "has 0 men" },
			{ "unknown commander", function(r) r.campaign.armies.army_1.commanderId = "aegon_targaryen" end, "unknown commander" },
			{ "foreign commander", function(r) r.campaign.armies.army_1.commanderId = "balon_greyjoy" end, "is not of house 'stark'" },
			{ "commander twice", function(r) r.campaign.armies.army_2.commanderId = r.campaign.armies.army_1.commanderId end, "already commands" },
			{ "morale out of range", function(r) r.campaign.armies.army_1.morale = -1 end, "morale -1 is out of range" },
			{ "supply not a number", function(r) r.campaign.armies.army_1.supply = "full" end, "morale or supply invalid" },
			{ "off the map", function(r) r.campaign.armies.army_2.x = -5 end, "is off the map" },
			{ "no position", function(r) r.campaign.armies.army_2.y = nil end, "position invalid" },
			{ "came from nowhere", function(r) r.campaign.armies.army_2.cameFrom = "atlantis" end, "came from an unknown province" },
			{ "trip not a trip", function(r) r.campaign.armies.army_2.trip = "east" end, "trip is malformed" },
			{ "days out of order", function(r) r.campaign.armies.army_2.trip.days[2] = -1 end, "trip stretch 2 is invalid" },
			{ "a point short", function(r) table.remove(r.campaign.armies.army_2.trip.points) end, "disagree" },
			{ "unknown stretch", function(r) r.campaign.armies.army_2.trip.kinds[1] = "fly" end, "unknown trip stretch" },
			{ "negative fare", function(r) r.campaign.armies.army_2.trip.fare = -1 end, "trip numbers are invalid" },
			{ "bad fleeing flag", function(r) r.campaign.armies.army_1.fleeing = "yes" end, "flags invalid" },
			{ "bad flag", function(r) r.campaign.armies.army_1.gather = "yes" end, "flags invalid" },
			{ "levies missing", function(r) r.campaign.provinces.winterfell.levies = nil end, "province 'winterfell' is malformed" },
			{ "negative levies", function(r) r.campaign.provinces.wolfswood.levies = -1 end, "levies -1 are outside" },
			{ "fractional garrison", function(r) r.campaign.provinces.wolfswood.garrisonTroops = 10.5 end, "province 'wolfswood' is malformed" },
			{ "bad accrued upkeep", function(r) r.campaign.houses.stark.armyUpkeepAccrued = -3 end, "invalid accrued army upkeep" },
			{ "negative garrison", function(r) r.campaign.provinces.winterfell.garrisonTroops = -1 end, "garrison -1 is outside" },
		}
		for _, case in cases do
			local result = broken(case[2])
			expect.falsy(result.ok, `{case[1]} should be rejected`)
			expect.anyContains(result.errors, case[3], case[1])
		end
	end)

	-- An army as saves before schema 5 held it: a province and a route of provinces.
	local function laneArmy(data, provinceId: string, route: { string }, legStart: number?, legEnd: number?)
		data.x, data.y, data.trip, data.cameFrom, data.fleeing, data.landedDay = nil, nil, nil, nil, nil, nil
		data.locationId, data.route, data.legStartDay, data.legEndDay = provinceId, route, legStart, legEnd
	end

	local function laneSave(sim, version: number)
		local record = jsonRoundTrip(Serializer.serialize(sim.state, 1, nil))
		record.schemaVersion = version
		for _, data in record.campaign.armies do
			laneArmy(data, data.locationId, {})
		end
		return record
	end

	local function castleOf(provinceId: string): { number }
		local x, y = MovementRules.castle(provinceId)
		return { x, y }
	end

	t.test("a march saved over a route that no longer exists stops before it", function()
		local sim = campaignWithArmies()
		local record = laneSave(sim, 2)
		-- As saved before schema 3: one army marching Winterfell -> Barrowlands -> White Harbor, another
		-- setting out over a removed route.
		local today = fx.CalendarDate.toDayNumber(sim.state.clock.date)
		laneArmy(record.campaign.armies.army_2, "winterfell", { "barrowlands", "white_harbor" }, today - 1, today + 900)
		laneArmy(record.campaign.armies.army_1, "riverrun", { "seagard" }, today - 1, today + 900)
		local result = Serializer.deserialize(record, sim.config)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		local marching, halted = result.state.armies.army_2, result.state.armies.army_1
		local x, y = MovementRules.destination(marching.trip)
		expect.deepEqual({ x, y }, castleOf("barrowlands"), "as far as the route that is left")
		expect.equal(halted.trip, nil)
		expect.deepEqual({ halted.x, halted.y }, castleOf("riverrun"))
		expect.equal(sim.config.SchemaVersion, 5)
	end)

	t.test("a march saved on the old lanes resumes from its castle over the land", function()
		local sim = campaignWithArmies()
		local record = laneSave(sim, 4)
		local today = fx.CalendarDate.toDayNumber(sim.state.clock.date)
		-- Past halfway from Winterfell to White Harbor, on the way to Moat Cailin.
		laneArmy(record.campaign.armies.army_2, "winterfell", { "white_harbor", "moat_cailin" }, today - 10, today + 2)
		-- A fleet's voyage cannot be resumed on foot.
		laneArmy(record.campaign.armies.army_7, "pyke", { "lannisport" }, today - 1, today + 8)
		local result = Serializer.deserialize(record, sim.config)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		local army = result.state.armies.army_2
		expect.equal(army.locationId, "white_harbor")
		expect.deepEqual({ army.x, army.y }, castleOf("white_harbor"))
		local x, y = MovementRules.destination(army.trip)
		expect.deepEqual({ x, y }, castleOf("moat_cailin"))
		expect.equal(result.state.armies.army_7.trip, nil)
		expect.anyContains(result.warnings, "could not be resumed")
	end)

	t.test("a save made before the coasts were redrawn puts stranded armies back ashore", function()
		local MapGrid = vr.require("ReplicatedStorage.Shared.Rules.MapGrid")
		local sim = campaignWithArmies()
		local record = jsonRoundTrip(Serializer.serialize(sim.state, 1, nil))
		local armies = record.campaign.armies
		local today = fx.CalendarDate.toDayNumber(sim.state.clock.date)

		-- Open sea off a castle: no land within a cell of the spot.
		local function offshore(provinceId: string): (number, number)
			local cx, cy = MovementRules.castle(provinceId)
			for reach = 20, 600, 10 do
				for _, way in { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
					local x, y = cx + way[1] * reach, cy + way[2] * reach
					local wet = MapGrid.cellAt(x, y) ~= nil
					for dx = -10, 10, 10 do
						for dy = -10, 10, 10 do
							wet = wet and MapGrid.provinceAt(x + dx, y + dy) == nil
						end
					end
					if wet then
						return x, y
					end
				end
			end
			error(`no sea off {provinceId}`)
		end
		local sx, sy = offshore("white_harbor")
		local wx, wy = MovementRules.castle("white_harbor")

		-- Standing where there is now water.
		armies.army_1.x, armies.army_1.y, armies.army_1.locationId, armies.army_1.trip = sx, sy, "white_harbor", nil
		-- Marching to a spot that is now water.
		armies.army_2.x, armies.army_2.y, armies.army_2.locationId = wx, wy, "white_harbor"
		armies.army_2.trip = { points = { wx, wy, sx, sy }, days = { 0, 30 }, kinds = { "march" }, depart = today - 1, fare = 0, ships = 0 }
		-- Still loading at a spot that is now water.
		local loading = armies.army_8.trip
		loading.points[1], loading.points[2] = offshore("harlaw")
		local gold = record.campaign.houses.greyjoy.treasury
		-- At sea, bound for a landing that is now water.
		local sailing = armies.army_7.trip
		local landing = table.find(sailing.kinds, "unload") :: number
		local lx, ly = offshore("lannisport")
		for i = landing, #sailing.days do
			sailing.points[2 * i - 1], sailing.points[2 * i] = lx, ly
		end

		local result = Serializer.deserialize(record, sim.config)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		local state = result.state :: any
		local standing = state.armies.army_1
		expect.equal(MapGrid.provinceAt(standing.x, standing.y), "white_harbor", "ashore in its own duchy")
		local kept = state.armies.army_2
		expect.equal(MapGrid.provinceAt(kept.x, kept.y), "white_harbor")
		local ex, ey = MovementRules.destination(kept.trip)
		expect.truthy(MovementRules.onLand(ex, ey), "the march now ends on land")
		local stopped = state.armies.army_8
		expect.equal(stopped.trip, nil, "a voyage not yet sailed is called off")
		expect.equal(MapGrid.provinceAt(stopped.x, stopped.y), "harlaw")
		expect.near(state.houses.greyjoy.treasury, gold + loading.fare, 1e-9, "and its fare returned")
		local fleet = state.armies.army_7
		local fx2, fy2 = MovementRules.destination(fleet.trip)
		expect.truthy(MovementRules.onLand(fx2, fy2), "the fleet lands on the nearest shore")
		expect.equal(fleet.trip.kinds[#fleet.trip.kinds], "unload")
		expect.anyContains(result.warnings, "the coast was redrawn")
		expect.deepEqual(fx.StateInvariants.check(state, sim.config), {}, "and the campaign is still valid")
	end)

	t.test("a save loads after a retune lowered the pool, morale and supply maximums", function()
		local MilitaryRules = t.vr.require("ReplicatedStorage.Shared.Rules.MilitaryRules")
		local sim = campaignWithArmies()
		local record = jsonRoundTrip(Serializer.serialize(sim.state, 1, nil))
		local armies = sim.state.armies
		expect.equal(record.campaign.provinces.bitterbridge.levies, 11050, "a full pool")

		-- The balance patch: fewer levies per development, smaller garrisons, lower maximums.
		local retuned = fx.config({
			["AI.MaxEvaluationsPerMonth"] = 0,
			["Military.ShipCapacity"] = 30,
			["Military.LevyPerDevelopment"] = sim.config.Military.LevyPerDevelopment - 50,
			["Military.MoraleMax"] = 60,
			["Military.SupplyMax"] = 80,
		})
		local result = Serializer.deserialize(record, retuned)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		local state = result.state :: any
		local bitterbridge = state.provinces.bitterbridge
		expect.equal(bitterbridge.levies, MilitaryRules.levyMax("bitterbridge", bitterbridge.development, retuned.Military), "lowered to the new maximum")
		expect.anyContains(result.warnings, "province 'bitterbridge': levies 11050 lowered to the current maximum 10750")
		expect.equal(state.provinces.white_harbor.levies, 0, "an emptied pool stays empty")
		for armyId, army in state.armies do
			expect.truthy(army.morale <= 60 and army.supply <= 80, `{armyId}: morale and supply within the new maximums`)
			expect.equal(army.morale, math.min(armies[armyId].morale, 60), `{armyId}: morale`)
		end
		expect.anyContains(result.warnings, "army 'army_1': supply 100 lowered to the current maximum 80")
		expect.deepEqual(fx.StateInvariants.check(state, retuned), {}, "the loaded campaign is valid")

		-- The campaign goes on under the new tuning.
		local continued = fx.Simulation.new({ state = state, config = retuned })
		continued:advanceToNextMonth()
		expect.deepEqual(fx.StateInvariants.check(continued.state, retuned), {}, "still valid a month later")
	end)

	t.test("content added after a save is initialised from the bookmark with a warning", function()
		local record = jsonRoundTrip(Serializer.serialize(fx.newState(), 1, nil))
		record.campaign.provinces.the_arbor = nil
		local result = Serializer.deserialize(record, fx.GameConfig)
		expect.truthy(result.ok)
		expect.anyContains(result.warnings, "province 'the_arbor' was not in the save")
		expect.equal(result.state.provinces.the_arbor.ownerHouseId, "tyrell")
	end)

	t.test("transient storage failures are retried with backoff", function()
		local inner = fx.InMemoryBackend.new(fx.codec)
		local failuresLeft = 2
		local flaky = {
			name = "Flaky",
			persistent = true,
			get = function(_, key)
				return inner:get(key)
			end,
			update = function(_, key, transform)
				if failuresLeft > 0 then
					failuresLeft -= 1
					error("503: throttled")
				end
				return inner:update(key, transform)
			end,
		}
		local sleeps = {}
		local repository = fx.CampaignRepository.new({
			backend = flaky,
			codec = fx.codec,
			config = fx.GameConfig.Persistence,
			sleep = function(seconds)
				table.insert(sleeps, seconds)
			end,
			sessionId = "s1",
		})
		local write = repository:write(1, Serializer.serialize(fx.newState(), 1, nil), 0)
		expect.truthy(write.ok, `write failed: {write.message}`)
		expect.equal(write.revision, 1)
		expect.deepEqual(sleeps, { 1, 2 }, "backoff between attempts")

		failuresLeft = 10
		local failed = repository:write(1, Serializer.serialize(fx.newState(), 2, nil), 1)
		expect.result(failed, "StorageUnavailable", "gives up after MaxAttempts")
		expect.equal(inner:get("host_1").revision, 1, "stored data untouched by the failed write")
	end)

	t.test("an older session cannot overwrite a newer save", function()
		local backend = fx.InMemoryBackend.new(fx.codec)
		local function repo(sessionId)
			return fx.CampaignRepository.new({
				backend = backend,
				codec = fx.codec,
				config = fx.GameConfig.Persistence,
				sleep = function() end,
				sessionId = sessionId,
			})
		end
		local serverA, serverB = repo("A"), repo("B")
		-- Both saw an empty slot.
		expect.truthy(serverA:write(1, Serializer.serialize(fx.newState(nil, 1), 1, nil), 0).ok)
		local conflict = serverB:write(1, Serializer.serialize(fx.newState(nil, 2), 2, nil), 0)
		expect.result(conflict, "SaveConflict")
		local stored = backend:get("host_1")
		expect.equal(stored.writerSessionId, "A", "server A's newer data survived")
		expect.equal(stored.campaign.seed, 1)
		-- After re-reading, B knows the current revision and may save again.
		local seen = serverB:read(1).record.revision
		expect.truthy(serverB:write(1, Serializer.serialize(fx.newState(nil, 2), 3, nil), seen).ok)
		expect.equal(backend:get("host_1").revision, 2)
	end)

	t.test("oversized saves are refused before writing", function()
		local backend = fx.InMemoryBackend.new(fx.codec)
		local repository = fx.CampaignRepository.new({
			backend = backend,
			codec = fx.codec,
			config = fx.config({ ["Persistence.MaxSerializedBytes"] = 100 }).Persistence,
			sleep = function() end,
			sessionId = "s",
		})
		expect.result(repository:write(1, Serializer.serialize(fx.newState(), 1, nil), 0), "InvalidSave")
		expect.equal(backend:get("host_1"), nil)
	end)

	t.test("save then load through the host restores the campaign", function()
		local host, controls = fx.newHost()
		host:playerJoined(1, "Alys")
		host:handleRequest(1, Commands.SelectHouse, { houseId = "stark" })
		host:handleRequest(1, Commands.DevelopProvince, { provinceId = "winterfell" })
		host.sim:advanceToNextMonth()
		local saved = fx.TableUtil.deepCopy(host.sim.state)
		expect.result(host:handleRequest(1, Commands.SaveCampaign, nil), Codes.Ok)

		for _ = 1, 4 do
			host.sim:advanceToNextMonth()
		end
		expect.notEqual(host.sim.state.clock.date.month, saved.clock.date.month)
		controls.advance(fx.GameConfig.Network.PersistenceCooldownSeconds + 1)
		host:collectReplication(true)

		local info = host:handleRequest(1, Commands.GetSaveInfo, nil)
		expect.result(info, Codes.Ok)
		expect.deepEqual(info.data.summary.date, saved.clock.date)
		expect.equal(info.data.summary.hostHouseId, "stark")

		local load = host:handleRequest(1, Commands.LoadCampaign, nil)
		expect.result(load, Codes.Ok)
		saved.clock.paused = true
		expect.deepEqual(host.sim.state, saved, "the loaded state equals the saved state")
		expect.equal(host.sessions:houseOf(1), "stark", "the host leads the saved house")

		local messages = host:collectReplication(true)
		expect.equal(#messages, 1)
		expect.equal(messages[1].payload.resync, true, "clients are told to resynchronise")
	end)

	t.test("loading a corrupt slot leaves the live campaign untouched", function()
		local host, controls = fx.newHost()
		host:playerJoined(1, "Alys")
		host:handleRequest(1, Commands.SelectHouse, { houseId = "stark" })
		controls.backend.store[controls.repository:slotKey(1)] = fx.codec.encode({ format = "IronThroneCampaign", schemaVersion = 1, campaign = { bookmarkId = "long_summer_297" } })
		local before = fx.TableUtil.deepCopy(host.sim.state)
		expect.result(host:handleRequest(1, Commands.LoadCampaign, nil), Codes.InvalidSave)
		expect.deepEqual(host.sim.state, before)
	end)

	t.test("unavailable storage is reported and gameplay continues", function()
		local host = fx.newHost({ backend = "none" })
		host:playerJoined(1, "Alys")
		host:handleRequest(1, Commands.SelectHouse, { houseId = "stark" })
		expect.result(host:handleRequest(1, Commands.SaveCampaign, nil), Codes.StorageUnavailable)
		expect.result(host:handleRequest(1, Commands.LoadCampaign, nil), Codes.StorageUnavailable)
		expect.result(host:handleRequest(1, Commands.DevelopProvince, { provinceId = "winterfell" }), Codes.Ok)
		local session = host:syncPayload(1).session
		expect.equal(session.persistence.available, false)
	end)

	t.test("development and production use different storage names", function()
		local persistence = fx.GameConfig.Persistence
		expect.notEqual(persistence.DevelopmentDataStoreName, persistence.ProductionDataStoreName)
	end)
end
