-- Scenario R — War (milestone M4): declaring war and making peace, battles over several days,
-- retreat, sieges and occupation, the province that changes hands, and war through saves.

return function(t)
	local fx, expect, vr = t.fx, t.expect, t.vr
	local Codes = fx.Protocol.ResultCodes
	local Commands = fx.Protocol.Commands
	local WarRules = vr.require("ReplicatedStorage.Shared.Rules.WarRules")
	local BattleRules = vr.require("ReplicatedStorage.Shared.Rules.BattleRules")
	local MovementRules = vr.require("ReplicatedStorage.Shared.Rules.MovementRules")
	local MapGrid = vr.require("ReplicatedStorage.Shared.Rules.MapGrid")
	local Serializer = fx.CampaignSerializer

	local HUMANS = { stark = true, lannister = true, tully = true, greyjoy = true, frey = true, tyrell = true }

	-- A simulation where no computer house acts on its own, so only the orders below happen.
	local function newSim(options: { [string]: any }?)
		options = options or {}
		local overrides = options.overrides or {}
		overrides["AI.MaxEvaluationsPerMonth"] = 0
		local human = if options.human ~= nil then options.human else HUMANS
		return fx.newSim({ seed = options.seed or 11, config = fx.config(overrides), human = human })
	end

	local function order(sim, houseId: string, command: string, payload)
		return sim:submit({ kind = "player", userId = 1, houseId = houseId }, command, payload)
	end

	local function ok(sim, houseId: string, command: string, payload, label: string?)
		expect.result(order(sim, houseId, command, payload), Codes.Ok, label or command)
	end

	-- An army placed on the map directly, so that a test controls its size and place.
	local function army(sim, houseId: string, provinceId: string, units: { [string]: number }, extra: { [string]: any }?)
		local state = sim.state
		local id = `army_{state.nextArmySerial}`
		state.nextArmySerial += 1
		local x, y = MovementRules.castle(provinceId)
		local placed = {
			id = id,
			houseId = houseId,
			originId = provinceId,
			commanderId = nil,
			locationId = provinceId,
			x = x,
			y = y,
			fleeing = false,
			units = table.clone(units),
			morale = 70,
			supply = 100,
			gather = false,
			starving = false,
		}
		for key, value in extra or {} do
			placed[key] = value
		end
		state.armies[id] = placed
		return placed
	end

	local function men(placed): number
		local total = 0
		for _, count in placed.units do
			total += count
		end
		return total
	end

	local function days(sim, count: number)
		for _ = 1, count do
			sim:advanceDay()
		end
	end

	local function daysUntil(sim, limit: number, done: () -> boolean): number
		for day = 1, limit do
			sim:advanceDay()
			if done() then
				return day
			end
		end
		error(`nothing happened in {limit} days`)
	end

	local function expectValid(sim, label: string?)
		expect.deepEqual(fx.StateInvariants.check(sim.state, sim.config), {}, label or "invariants hold")
	end

	local function declare(sim, houseId: string, provinceId: string)
		ok(sim, houseId, Commands.DeclareWar, { provinceId = provinceId }, `{houseId} declares war for {provinceId}`)
	end

	-- Declaring war --------------------------------------------------------------------------------

	t.test("a lord declares war for a province and the realm's vassals are in it", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local war = sim.state.wars["lannister|tully"]
		expect.truthy(war, "the war is recorded")
		expect.equal(war.attacker, "lannister")
		expect.equal(war.defender, "tully")
		expect.equal(war.goalProvinceId, "riverrun")
		expect.equal(sim.state.relations["lannister|tully"].score, sim.config.Diplomacy.MinRelation)
		expect.truthy(WarRules.atWar(sim.state.wars, "frey", "lannister"), "Frey follows its liege")
		expect.falsy(WarRules.atWar(sim.state.wars, "lannister", "stark"), "others stay out")
		expectValid(sim)
	end)

	t.test("war is refused to vassals, against friends, for a last holding, twice and under truce", function()
		local sim = newSim()
		local function refused(houseId: string, provinceId: string, code: string, label: string)
			expect.result(order(sim, houseId, Commands.DeclareWar, { provinceId = provinceId }), code, label)
		end
		refused("frey", "golden_tooth", Codes.NotAuthorized, "a vassal")
		refused("stark", "dreadfort", Codes.InvalidTarget, "its own realm")
		refused("stark", "riverrun", Codes.InvalidTarget, "a friend")
		refused("greyjoy", "dreadfort", Codes.InvalidTarget, "a house's last holding")
		refused("lannister", "atlantis", Codes.NotFound, "no such province")
		declare(sim, "lannister", "riverrun")
		refused("lannister", "seagard", Codes.InvalidTarget, "already at war")
		ok(sim, "lannister", Commands.OfferPeace, { targetHouseId = "tully", terms = "yield" })
		refused("lannister", "riverrun", Codes.OnCooldown, "a truce")
		expectValid(sim)
	end)

	t.test("an enemy takes no envoys and the war does not drift back to peace", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		expect.result(order(sim, "lannister", Commands.ImproveRelations, { targetHouseId = "tully" }), Codes.InvalidTarget)
		sim:advanceToNextMonth()
		sim:advanceToNextMonth()
		expect.equal(sim.state.relations["lannister|tully"].score, sim.config.Diplomacy.MinRelation)
	end)

	-- Peace ----------------------------------------------------------------------------------------

	t.test("white peace returns occupied land and starts a truce", function()
		local sim = newSim({ human = {} })
		declare(sim, "lannister", "riverrun")
		sim.state.provinces.riverrun.occupierHouseId = "lannister"
		ok(sim, "lannister", Commands.OfferPeace, { targetHouseId = "tully", terms = "white" }, "the losing side accepts")
		expect.equal(sim.state.wars["lannister|tully"], nil)
		expect.equal(sim.state.provinces.riverrun.occupierHouseId, nil)
		expect.equal(sim.state.provinces.riverrun.ownerHouseId, "tully")
		expect.truthy(sim.state.truces["lannister|tully"], "a truce")
		expectValid(sim)
	end)

	t.test("a computer enemy that is winning refuses white peace", function()
		local sim = newSim({ human = {} })
		declare(sim, "lannister", "riverrun")
		sim.state.provinces.golden_tooth.occupierHouseId = "tully"
		expect.result(order(sim, "lannister", Commands.OfferPeace, { targetHouseId = "tully", terms = "white" }), Codes.InvalidTarget)
		expect.truthy(sim.state.wars["lannister|tully"])
	end)

	t.test("a player enemy must offer white peace back before there is peace", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		ok(sim, "lannister", Commands.OfferPeace, { targetHouseId = "tully", terms = "white" })
		expect.truthy(sim.state.wars["lannister|tully"], "still at war")
		ok(sim, "tully", Commands.OfferPeace, { targetHouseId = "lannister", terms = "white" })
		expect.equal(sim.state.wars["lannister|tully"], nil)
	end)

	t.test("a winning attacker demands the province and it changes hands", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		expect.result(order(sim, "lannister", Commands.OfferPeace, { targetHouseId = "tully", terms = "demand" }), Codes.InvalidTarget, "not yet winning")
		sim.state.provinces.riverrun.occupierHouseId = "lannister"
		expect.truthy(WarRules.score(sim.state, sim.state.wars["lannister|tully"], "lannister") >= sim.config.War.DemandScore)
		ok(sim, "lannister", Commands.OfferPeace, { targetHouseId = "tully", terms = "demand" })
		local riverrun = sim.state.provinces.riverrun
		expect.equal(riverrun.ownerHouseId, "lannister")
		expect.equal(riverrun.occupierHouseId, nil)
		expect.equal(riverrun.levies, 0, "its men were beaten")
		expect.equal(sim.state.wars["lannister|tully"], nil)
		expectValid(sim)
	end)

	t.test("a yielding attacker pays reparations and no gold is created", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local before = fx.totalTreasury(sim.state)
		local lannister, tully = sim.state.houses.lannister.treasury, sim.state.houses.tully.treasury
		ok(sim, "lannister", Commands.OfferPeace, { targetHouseId = "tully", terms = "yield" })
		local paid = lannister - sim.state.houses.lannister.treasury
		expect.truthy(paid > 0, "gold is paid")
		expect.equal(sim.state.houses.tully.treasury - tully, paid)
		expect.equal(fx.totalTreasury(sim.state), before)
		expect.equal(sim.state.provinces.riverrun.ownerHouseId, "tully")
	end)

	t.test("a yielding defender gives up the province", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		ok(sim, "tully", Commands.OfferPeace, { targetHouseId = "lannister", terms = "yield" })
		expect.equal(sim.state.provinces.riverrun.ownerHouseId, "lannister")
		expectValid(sim)
	end)

	-- Battles --------------------------------------------------------------------------------------

	t.test("the resolver favours numbers, the defender's ground and the right weapons", function()
		local config = fx.GameConfig
		local function side(units, extra)
			local entry = { units = units, morale = 70, supply = 100 }
			for key, value in extra or {} do
				entry[key] = value
			end
			return { entry }
		end
		local spears = side({ levy_spearmen = 5000 })
		local many = BattleRules.day(side({ levy_spearmen = 10000 }), spears, "plains", "riverlands", config)
		expect.truthy(many.defenderLosses > many.attackerLosses, "the larger army loses fewer men")
		local plain = BattleRules.day(spears, side({ levy_spearmen = 5000 }), "plains", "riverlands", config)
		local peaks = BattleRules.day(spears, side({ levy_spearmen = 5000 }), "mountains", "vale", config)
		expect.truthy(peaks.defenderLosses < plain.defenderLosses, "mountains shelter the defender")
		expect.equal(peaks.attackerLosses, plain.attackerLosses)
		local horse = side({ light_cavalry = 5000 })
		local versusSpears = BattleRules.day(horse, side({ levy_spearmen = 5000 }), "plains", "riverlands", config)
		local versusArchers = BattleRules.day(horse, side({ archers = 5000 }), "plains", "riverlands", config)
		expect.truthy(versusSpears.attackerLosses > versusArchers.attackerLosses, "spears hurt horse more than archers can")
		expect.truthy(versusSpears.defenderLosses < versusArchers.defenderLosses, "and suffer less from it")
		expect.truthy(versusArchers.attackerLosses < versusArchers.defenderLosses, "horse beats archers")
		local led = BattleRules.day(side({ levy_spearmen = 5000 }, { martial = 16 }), side({ levy_spearmen = 5000 }), "plains", "riverlands", config)
		expect.truthy(led.defenderLosses > led.attackerLosses, "a better commander")
		expect.deepEqual(BattleRules.day(spears, horse, "hills", "north", config), BattleRules.day(spears, horse, "hills", "north", config))
	end)

	t.test("enemy armies that meet fight for days until one breaks and retreats", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local strong = army(sim, "lannister", "riverrun", { levy_spearmen = 9000 })
		local weak = army(sim, "tully", "riverrun", { levy_spearmen = 4000 })
		sim:advanceDay()
		expect.truthy(sim.state.battles.riverrun, "a battle is under way")
		expect.result(order(sim, "tully", Commands.MoveArmy, { armyId = weak.id, provinceId = "the_twins" }), Codes.InvalidTarget, "no marching out of a battle")
		expect.result(order(sim, "tully", Commands.DisbandArmy, { armyId = weak.id }), Codes.InvalidTarget, "nor slipping away")
		local length = daysUntil(sim, 30, function()
			return sim.state.battles.riverrun == nil
		end)
		expect.truthy(length >= 2, `the battle lasts days ({length + 1})`)
		expect.truthy(men(strong) < 9000, "the winner bleeds too")
		local beaten = sim.state.armies[weak.id]
		expect.truthy(beaten and beaten.trip and beaten.fleeing, "the loser is retreating")
		expect.truthy(men(beaten) < 4000)
		expect.truthy(WarRules.score(sim.state, sim.state.wars["lannister|tully"], "lannister") > 0, "victory counts")
		expectValid(sim)
	end)

	t.test("a marching army stops to fight an enemy it comes upon on the road", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local marching = army(sim, "lannister", "golden_tooth", { levy_spearmen = 6000 })
		ok(sim, "lannister", Commands.MoveArmy, { armyId = marching.id, provinceId = "harrenhal" })
		-- A Tully host holds a spot halfway along the road.
		local x, y = MovementRules.at(marching.trip, marching.trip.days[#marching.trip.days] / 2)
		local waiting = army(sim, "tully", MapGrid.provinceAt(x, y), { levy_spearmen = 3000 })
		waiting.x, waiting.y = x, y
		daysUntil(sim, 60, function()
			return next(sim.state.battles) ~= nil
		end)
		local gap = math.sqrt((marching.x - x) ^ 2 + (marching.y - y) ^ 2)
		expect.truthy(gap <= sim.config.Military.EngageDistance + 0.01, `they fight where they meet ({gap} apart)`)
		expect.truthy(marching.trip, "its orders wait while it fights")
		local held = { marching.x, marching.y }
		sim:advanceDay()
		if next(sim.state.battles) then
			expect.deepEqual({ marching.x, marching.y }, held, "it halted")
		end
		expectValid(sim)
	end)

	t.test("two hosts marching at each other meet on the road instead of passing", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local west = army(sim, "lannister", "golden_tooth", { levy_spearmen = 6000 })
		local east = army(sim, "tully", "riverrun", { levy_spearmen = 5000 })
		ok(sim, "lannister", Commands.MoveArmy, { armyId = west.id, provinceId = "riverrun" })
		ok(sim, "tully", Commands.MoveArmy, { armyId = east.id, provinceId = "golden_tooth" })
		daysUntil(sim, 40, function()
			return next(sim.state.battles) ~= nil
		end)
		local tx, ty = MovementRules.castle("riverrun")
		expect.truthy((west.x - tx) ^ 2 + (west.y - ty) ^ 2 > 20 ^ 2, "short of the castle")
		expect.truthy((east.x - tx) ^ 2 + (east.y - ty) ^ 2 > 20 ^ 2, "the defender marched out")
		expectValid(sim)
	end)

	t.test("armies at peace stand together without fighting", function()
		local sim = newSim()
		local a = army(sim, "lannister", "riverrun", { levy_spearmen = 3000 })
		local b = army(sim, "tully", "riverrun", { levy_spearmen = 3000 })
		days(sim, 10)
		expect.equal(next(sim.state.battles), nil)
		expect.equal(men(a), 3000)
		expect.equal(men(b), 3000)
	end)

	t.test("a broken army with nowhere to retreat is destroyed", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local doomed = army(sim, "tully", "riverrun", { levy_spearmen = 600 })
		army(sim, "lannister", "riverrun", { levy_spearmen = 8000 })
		-- An enemy stands at every other castle that might have taken the men in.
		for _, id in fx.Content.provinceIds do
			if id ~= "riverrun" and sim.state.provinces[id].ownerHouseId ~= "lannister" then
				army(sim, "lannister", id, { levy_spearmen = 200 })
			end
		end
		daysUntil(sim, 30, function()
			return sim.state.armies[doomed.id] == nil
		end)
		expectValid(sim)
	end)

	t.test("beaten on an island, an army with ships gets away by sea", function()
		local sim = newSim()
		declare(sim, "lannister", "harlaw")
		army(sim, "lannister", "pyke", { levy_spearmen = 9000 })
		local ironborn = army(sim, "greyjoy", "pyke", { levy_spearmen = 3000 })
		daysUntil(sim, 30, function()
			return sim.state.battles.pyke == nil and ironborn.trip ~= nil
		end)
		expect.truthy(sim.state.armies[ironborn.id], "it lives to fight again")
		expect.truthy(table.find(ironborn.trip.kinds, "sail"), "over the water")
		expectValid(sim)
	end)

	t.test("a relieving army halts a siege, and driving it off resumes where it stood", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		army(sim, "lannister", "riverrun", { levy_spearmen = 15000 })
		days(sim, 5)
		local reached = sim.state.sieges.riverrun.progress
		expect.truthy(reached > 0)
		local relief = army(sim, "tully", "riverrun", { levy_spearmen = 4000 })
		sim:advanceDay()
		expect.equal(sim.state.sieges.riverrun.progress, reached, "no progress while they fight")
		daysUntil(sim, 30, function()
			return sim.state.battles.riverrun == nil
		end)
		expect.truthy(relief.trip or sim.state.armies[relief.id] == nil)
		sim:advanceDay()
		expect.truthy(sim.state.sieges.riverrun == nil or sim.state.sieges.riverrun.progress > reached)
		expectValid(sim)
	end)

	t.test("a routed commander can fall; a ruler never does", function()
		local sim = newSim({ overrides = { ["War.CommanderSlainRouted"] = 1, ["War.CommanderSlainDestroyed"] = 1 } })
		declare(sim, "lannister", "riverrun")
		army(sim, "lannister", "riverrun", { levy_spearmen = 9000 })
		local led = army(sim, "tully", "riverrun", { levy_spearmen = 3000 }, { commanderId = "brynden_tully" })
		daysUntil(sim, 30, function()
			return sim.state.battles.riverrun == nil and led.trip ~= nil
		end)
		expect.falsy(sim.state.characters.brynden_tully.alive, "the Blackfish fell")
		expect.truthy(sim.state.characters.brynden_tully.deathDate)
		expect.equal(led.commanderId, nil)
		expectValid(sim)

		local rulers = newSim({ overrides = { ["War.CommanderSlainRouted"] = 1 } })
		declare(rulers, "lannister", "riverrun")
		army(rulers, "lannister", "riverrun", { levy_spearmen = 9000 })
		local hoster = army(rulers, "tully", "riverrun", { levy_spearmen = 3000 }, { commanderId = "hoster_tully" })
		daysUntil(rulers, 30, function()
			return rulers.state.battles.riverrun == nil and hoster.trip ~= nil
		end)
		expect.truthy(rulers.state.characters.hoster_tully.alive)
		expectValid(rulers)
	end)

	-- Sieges and occupation ------------------------------------------------------------------------

	t.test("an army in enemy land besieges the garrison until the province is occupied", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local host = army(sim, "lannister", "riverrun", { levy_spearmen = 15000 })
		sim:advanceDay()
		local siege = sim.state.sieges.riverrun
		expect.truthy(siege and siege.realmId == "lannister" and siege.progress > 0, "a siege begins")
		local length = daysUntil(sim, 200, function()
			return sim.state.provinces.riverrun.occupierHouseId == "lannister"
		end)
		expect.truthy(length >= 5, `walls take time ({length + 1} days)`)
		expect.equal(sim.state.provinces.riverrun.garrisonTroops, 0)
		expect.equal(sim.state.sieges.riverrun, nil)
		expect.truthy(men(host) < 15000, "the assault costs men")
		expect.equal(sim.state.provinces.riverrun.ownerHouseId, "tully", "occupied, not yet taken")
		expectValid(sim)
	end)

	t.test("too few men make no progress, and marching away lifts a siege", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		local few = army(sim, "lannister", "riverrun", { levy_spearmen = 200 })
		days(sim, 10)
		expect.equal(sim.state.sieges.riverrun.progress, 0)
		few.units = { levy_spearmen = 10000 }
		days(sim, 3)
		expect.truthy(sim.state.sieges.riverrun.progress > 0)
		ok(sim, "lannister", Commands.MoveArmy, { armyId = few.id, provinceId = "golden_tooth" })
		sim:advanceDay()
		expect.equal(sim.state.sieges.riverrun, nil)
	end)

	t.test("the owner's army takes back occupied land", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		sim.state.provinces.riverrun.occupierHouseId = "lannister"
		sim.state.provinces.riverrun.garrisonTroops = 0
		army(sim, "tully", "riverrun", { levy_spearmen = 3000 })
		daysUntil(sim, 10, function()
			return sim.state.provinces.riverrun.occupierHouseId == nil
		end)
		expectValid(sim)
	end)

	-- Computer houses at war -----------------------------------------------------------------------

	local function fielded(sim, houseId: string): number
		local total = 0
		for _, placed in sim.state.armies do
			if placed.houseId == houseId then
				total += men(placed)
			end
		end
		return total
	end

	t.test("a computer defender musters its levies and comes to meet the invader", function()
		local sim = newSim({ human = { lannister = true } })
		declare(sim, "lannister", "riverrun")
		army(sim, "lannister", "riverrun", { levy_spearmen = 3000 })
		days(sim, 5)
		expect.truthy(fielded(sim, "tully") > 0, "Riverrun calls its banners")
		daysUntil(sim, 90, function()
			return sim.state.battles.riverrun ~= nil
		end)
		expectValid(sim)
	end)

	t.test("a computer attacker marches on the province it declared for", function()
		local sim = newSim({ human = { tully = true } })
		declare(sim, "lannister", "riverrun")
		daysUntil(sim, 180, function()
			return sim.state.provinces.riverrun.occupierHouseId == "lannister"
		end)
		expectValid(sim)
	end)

	t.test("a war between computer houses is fought to a peace, and their armies go home", function()
		local sim = newSim({ human = {} })
		declare(sim, "lannister", "riverrun")
		daysUntil(sim, 800, function()
			return sim.state.wars["lannister|tully"] == nil
		end)
		expect.truthy(sim.state.truces["lannister|tully"])
		days(sim, 120)
		expect.equal(fielded(sim, "lannister") + fielded(sim, "tully") + fielded(sim, "frey"), 0, "everyone went home")
		expectValid(sim)
	end)

	t.test("a computer house in debt calls nobody", function()
		local sim = newSim({ human = { lannister = true } })
		sim.state.houses.tully.treasury = -50
		declare(sim, "lannister", "riverrun")
		days(sim, 5)
		expect.equal(fielded(sim, "tully"), 0)
	end)

	t.test("computer houses leave alone armies that are no part of any war", function()
		local sim = newSim({ human = {} })
		army(sim, "tully", "riverrun", { levy_spearmen = 1000 })
		days(sim, 30)
		expect.equal(fielded(sim, "tully"), 1000)
	end)

	-- Computer houses start wars (milestone M5, first part) ----------------------------------------

	-- A computer-only world where every ready ruler with a reason declares at once.
	local function restless(overrides: { [string]: any }?, human: { [string]: boolean }?)
		local all = overrides or {}
		all["War.AI.ChancePerMonth"] = 100
		all["War.AI.GraceMonths"] = 0
		return newSim({ human = human or {}, overrides = all })
	end

	local function wars(sim): { any }
		local list = {}
		for _, war in sim.state.wars do
			table.insert(list, war)
		end
		return list
	end

	local function realmFielded(sim, realm: string): number
		local total = 0
		for _, placed in sim.state.armies do
			if WarRules.realmOf(placed.houseId) == realm then
				total += men(placed)
			end
		end
		return total
	end

	t.test("a computer lord attacks only an old enemy, over a border, with an army it can pay for", function()
		local sim = restless()
		sim:advanceToNextMonth()
		expect.truthy(#wars(sim) > 0)
		expect.truthy(#wars(sim) <= sim.config.War.AI.MaxWars, "not the whole realm at once")
		for _, war in wars(sim) do
			local bookmark = fx.Content.getBookmark(sim.state.bookmarkId)
			local baseline = 0
			for _, relation in bookmark.relations do
				if WarRules.key(relation.a, relation.b) == war.key then
					baseline = relation.value
				end
			end
			expect.truthy(baseline <= sim.config.War.AI.MaxRelation, `{war.key}: they dislike each other ({baseline})`)
			local touches = false
			for neighbour in fx.Content.provinces[war.goalProvinceId].adjacent do
				if WarRules.realmOf(sim.state.provinces[neighbour].ownerHouseId) == war.attacker then
					touches = true
				end
			end
			expect.truthy(touches, `{war.key}: {war.goalProvinceId} is next to the attacker's land`)
		end
		days(sim, 5) -- both sides call their banners
		for _, war in wars(sim) do
			local attackers, defenders = realmFielded(sim, war.attacker), realmFielded(sim, war.defender)
			expect.truthy(attackers > 0 and attackers > defenders, `{war.key}: the upper hand in the field ({attackers} to {defenders})`)
		end
		expectValid(sim)
	end)

	t.test("friendly houses and player houses start nothing of their own accord", function()
		local friendly = restless()
		for _, relation in friendly.state.relations do
			relation.score = 0
			relation.baseline = 0
		end
		for _ = 1, 6 do
			friendly:advanceToNextMonth()
		end
		expect.equal(#wars(friendly), 0, "envoys keep the peace")

		local human = {}
		for _, houseId in fx.Content.houseIds do
			human[houseId] = true
		end
		local players = restless(nil, human)
		for _ = 1, 6 do
			players:advanceToNextMonth()
		end
		expect.equal(#wars(players), 0, "players decide for themselves")
	end)

	t.test("computer houses do not go on carving up a realm that has lost much of its land", function()
		local sim = restless()
		local provinces = sim.state.provinces
		-- Neighbours have taken half of what the Tully realm (with the Freys) and Martell started with.
		provinces.riverrun.ownerHouseId = "lannister"
		provinces.seagard.ownerHouseId = "lannister"
		provinces.yronwood.ownerHouseId = "baratheon"
		provinces.kingsgrave.ownerHouseId = "tyrell"
		for _ = 1, 24 do
			sim:advanceToNextMonth()
			for _, event in sim.journal:flush().events do
				if event.kind == "WarDeclared" then
					local target = event.data.defenderHouseId
					expect.truthy(target ~= "tully" and target ~= "martell", `{event.data.attackerHouseId} attacked {target}`)
				end
			end
		end
	end)

	t.test("a computer house can declare war on a player", function()
		local sim = restless(nil, { martell = true })
		sim:advanceToNextMonth()
		local onMartell = false
		for _, war in wars(sim) do
			onMartell = onMartell or war.defender == "martell"
		end
		expect.truthy(onMartell, "a rival comes for Dorne")
	end)

	t.test("over twenty years computer houses fight and make peace, and none is wiped out", function()
		for _, seed in { 1, 7, 99 } do
			-- As in a real campaign: the computer rulers also spend their gold on their lands.
			local sim = fx.newSim({ seed = seed, human = {} })
			local attackers: { [string]: number } = {}
			local attacked: { [string]: boolean } = {}
			local ended, seen = 0, 0
			for _ = 1, 240 do
				sim:advanceToNextMonth()
				for _, event in sim.journal:flush().events do
					if event.kind == "WarDeclared" then
						attackers[event.data.attackerHouseId] = (attackers[event.data.attackerHouseId] or 0) + 1
						attacked[event.data.defenderHouseId] = true
						seen += 1
					elseif event.kind == "PeaceMade" then
						ended += 1
					end
				end
			end
			expect.truthy(seen >= 3, `campaign {seed}: wars were fought ({seen})`)
			expect.truthy(ended >= seen - sim.config.War.AI.MaxWars, `and ended ({ended} of {seen})`)
			expect.equal(attackers.stark, nil, "the just and patient Eddard Stark started none")
			expect.equal(attacked.greyjoy, nil, "nobody lands on the Iron Islands past a bigger fleet")
			for houseId in sim.state.houses do
				local owned = 0
				for _, province in sim.state.provinces do
					if province.ownerHouseId == houseId then
						owned += 1
					end
				end
				expect.truthy(owned >= 1, `{houseId} still holds land`)
				expect.truthy(sim.state.houses[houseId].treasury >= 0, `{houseId} is not in debt`)
			end
			expectValid(sim)
		end
	end)

	t.test("distant battles stay in the chronicle; your realm's battles are announced", function()
		local EventText = vr.require("ReplicatedStorage.Shared.Text.EventText")
		for _, kind in { "BattleBegan", "BattleEnded" } do
			local event = { kind = kind, data = { provinceId = "riverrun", attackerHouseId = "lannister", defenderHouseId = "tully", winnerHouseId = "lannister", attackerLost = 1, defenderLost = 2 } }
			local function tone(viewer: string?): string
				local _, result = EventText.format(event, viewer)
				return result
			end
			expect.equal(tone("stark"), "quiet", kind)
			expect.truthy(tone("lannister") ~= "quiet" and tone("tully") ~= "quiet" and tone("frey") ~= "quiet", `{kind} for those in it`)
		end
	end)

	-- A war declared on a player stops the game to tell them ---------------------------------------

	local function hostWith(houses: { string })
		local host, controls = fx.newHost({ config = fx.config({ ["AI.MaxEvaluationsPerMonth"] = 0, ["War.AI.MaxWars"] = 0 }) })
		for userId, houseId in houses do
			host:playerJoined(userId, `Player{userId}`)
			expect.result(host:handleRequest(userId, Commands.SelectHouse, { houseId = houseId }), Codes.Ok)
		end
		expect.result(host:handleRequest(1, Commands.SetSpeed, { speed = 3 }), Codes.Ok)
		expect.result(host:handleRequest(1, Commands.SetPaused, { paused = false }), Codes.Ok)
		controls.advance(5)
		return host, controls
	end

	local function wageOn(host, attacker: string, provinceId: string)
		expect.result(host.sim:submit({ kind = "ai", houseId = attacker }, Commands.DeclareWar, { provinceId = provinceId }), Codes.Ok)
	end

	t.test("war declared on a lone player pauses the game", function()
		local host = hostWith({ "stark" })
		wageOn(host, "lannister", "barrowlands")
		expect.truthy(host.sim.state.clock.paused)
		expect.equal(host.sim.state.clock.speed, 3, "the speed is kept for when they resume")
	end)

	t.test("with other players connected, war slows the game to its slowest instead", function()
		local host = hostWith({ "stark", "tyrell" })
		wageOn(host, "lannister", "barrowlands")
		expect.falsy(host.sim.state.clock.paused)
		expect.equal(host.sim.state.clock.speed, 1)
	end)

	t.test("a war that is not on a player changes nothing", function()
		local host = hostWith({ "stark" })
		wageOn(host, "lannister", "riverrun")
		expect.falsy(host.sim.state.clock.paused)
		expect.equal(host.sim.state.clock.speed, 3)
		wageOn(host, "stark", "golden_tooth")
		expect.falsy(host.sim.state.clock.paused, "their own declaration")
	end)

	t.test("the clock stops on the very day of the declaration, however long the frame was", function()
		-- Every ready computer house declares at the first month's end.
		local host = fx.newHost({ config = fx.config({ ["AI.MaxEvaluationsPerMonth"] = 0, ["War.AI.ChancePerMonth"] = 100, ["War.AI.GraceMonths"] = 0, ["Clock.MaxDaysPerStep"] = 2000 }) })
		host:playerJoined(1, "Alys")
		expect.result(host:handleRequest(1, Commands.SelectHouse, { houseId = "martell" }), Codes.Ok)
		expect.result(host:handleRequest(1, Commands.SetSpeed, { speed = 3 }), Codes.Ok)
		expect.result(host:handleRequest(1, Commands.SetPaused, { paused = false }), Codes.Ok)
		host:update(100)
		expect.truthy(host.sim.state.clock.paused)
		local date = host.sim.state.clock.date
		expect.equal(date.day, 1, "the first of a month, when rulers decide")
		local declared = false
		for _, war in host.sim.state.wars do
			declared = declared or war.defender == "martell"
		end
		expect.truthy(declared)
	end)

	-- Saves ----------------------------------------------------------------------------------------

	local function roundTrip(record)
		return fx.codec.decode(fx.codec.encode(record))
	end

	t.test("a campaign in the middle of a war survives a save", function()
		local sim = newSim()
		declare(sim, "lannister", "riverrun")
		army(sim, "lannister", "riverrun", { levy_spearmen = 6000 })
		army(sim, "tully", "riverrun", { levy_spearmen = 5000 })
		army(sim, "lannister", "seagard", { levy_spearmen = 9000 })
		days(sim, 3)
		expect.truthy(sim.state.battles.riverrun and sim.state.sieges.seagard, "a battle and a siege under way")
		sim.state.clock.paused = true
		local result = Serializer.deserialize(roundTrip(Serializer.serialize(sim.state, 1, "tully")), sim.config)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		expect.deepEqual(result.state, sim.state)
	end)

	t.test("a save from before the wars loads at peace, and a broken war is refused", function()
		local sim = newSim()
		local record = roundTrip(Serializer.serialize(sim.state, 1, nil))
		record.schemaVersion = 3
		record.campaign.wars, record.campaign.truces, record.campaign.battles, record.campaign.sieges = nil, nil, nil, nil
		local result = Serializer.deserialize(record, sim.config)
		expect.truthy(result.ok, `deserialize failed: {table.concat(result.errors, "; ")}`)
		expect.deepEqual(result.state.wars, {})
		expect.deepEqual(result.state.sieges, {})

		declare(sim, "lannister", "riverrun")
		local broken = roundTrip(Serializer.serialize(sim.state, 1, nil))
		broken.campaign.wars["lannister|tully"].defender = "targaryen"
		expect.falsy(Serializer.deserialize(broken, sim.config).ok)
		broken = roundTrip(Serializer.serialize(sim.state, 1, nil))
		broken.campaign.sieges = { riverrun = { realmId = "lannister", progress = "lots" } }
		expect.falsy(Serializer.deserialize(broken, sim.config).ok)
	end)

	t.test("the same seed and the same orders give the same war", function()
		local function run()
			local sim = newSim({ seed = 4 })
			declare(sim, "lannister", "riverrun")
			army(sim, "lannister", "riverrun", { levy_spearmen = 6000 }, { commanderId = "jaime_lannister" })
			army(sim, "tully", "riverrun", { levy_spearmen = 5000 }, { commanderId = "brynden_tully" })
			days(sim, 45)
			return sim.state
		end
		expect.deepEqual(run(), run())
	end)
end
