-- Scenario O — Men and gold are finite: men in armies still count against the realm's levies,
-- unpaid armies melt away and no more can be raised, disbanded men do not cross the realm in an
-- instant, a marching army is where it has got to, and idle commanders take up leaderless armies.

return function(t)
	local MovementRules = t.vr.require("ReplicatedStorage.Shared.Rules.MovementRules")
	local fx, expect, vr = t.fx, t.expect, t.vr
	local Codes = fx.Protocol.ResultCodes
	local Commands = fx.Protocol.Commands
	local CampaignState = fx.CampaignState
	local MilitaryRules = vr.require("ReplicatedStorage.Shared.Rules.MilitaryRules")
	local EventText = vr.require("ReplicatedStorage.Shared.Text.EventText")
	local STARK = { kind = "player", userId = 1, houseId = "stark" }
	local GREYJOY = { kind = "player", userId = 2, houseId = "greyjoy" }

	-- A simulation in which only the players act, with ample gold for Stark unless a test says
	-- otherwise.
	local function quietSim(overrides: { [string]: any }?)
		local all: { [string]: any } = { ["AI.MaxEvaluationsPerMonth"] = 0 }
		for key, value in overrides or {} do
			all[key] = value
		end
		local sim = fx.newSim({ config = fx.config(all), human = { stark = true, greyjoy = true } })
		sim.state.houses.stark.treasury = 100000
		return sim
	end

	local function submitOk(sim, actor, command: string, payload)
		local result = sim:submit(actor, command, payload)
		expect.result(result, Codes.Ok, `{command} ({result.message})`)
		return result
	end

	local function levyMax(sim, provinceId: string): number
		return MilitaryRules.provinceLevyMax(sim.state.provinces[provinceId], sim.config.Military)
	end

	local function underArms(sim, houseId: string): number
		local total = 0
		for _, army in CampaignState.armiesOf(sim.state, houseId) do
			total += MilitaryRules.troops(army.units)
		end
		return total
	end

	local function atHome(sim, houseId: string): (number, number)
		local levies, maximum = 0, 0
		for _, province in CampaignState.ownedProvinces(sim.state, houseId) do
			levies += province.levies
			maximum += levyMax(sim, province.id)
		end
		return levies, maximum
	end

	local function pools(sim)
		local found = {}
		for id, province in sim.state.provinces do
			found[id] = province.levies
		end
		return found
	end

	local function advanceUntil(sim, condition: () -> boolean)
		for _ = 1, 200 do
			if condition() then
				return
			end
			sim:advanceDay()
		end
		error("the condition was never met")
	end

	local function eventsOf(events, kind: string)
		local found = {}
		for _, event in events do
			if event.kind == kind then
				table.insert(found, event)
			end
		end
		return found
	end

	local function expectValid(sim)
		expect.deepEqual(fx.StateInvariants.check(sim.state, sim.config), {}, "invariants hold")
	end

	t.test("raising every month never puts more men under arms than the realm can muster", function()
		local sim = quietSim()
		local _, maximum = atHome(sim, "stark")
		local most = 0
		for month = 1, 60 do
			sim.state.houses.stark.treasury = 100000
			sim:submit(STARK, Commands.RaiseAllLevies, { provinceId = "winterfell" })
			sim:advanceToNextMonth()
			local first
			for _, army in CampaignState.armiesOf(sim.state, "stark") do
				if army.locationId == "winterfell" and army.trip == nil then
					if first then
						sim:submit(STARK, Commands.MergeArmies, { armyId = army.id, intoArmyId = first })
					else
						first = army.id
					end
				end
			end
			local levies = atHome(sim, "stark")
			expect.truthy(levies + underArms(sim, "stark") <= maximum, `month {month}: {levies} at home and {underArms(sim, "stark")} under arms of {maximum}`)
			most = math.max(most, underArms(sim, "stark"))
		end
		expect.truthy(most >= maximum * 0.9, `the realm can still be mustered ({most} of {maximum})`)
		expectValid(sim)
	end)

	t.test("when the realm has less room than its pools ask for, the refill is shared", function()
		local sim = quietSim()
		submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = "moat_cailin" })
		-- By hand: two empty pools (asking 864 and 448) and an army that leaves room for half that.
		sim.state.provinces.winterfell.levies = 0
		sim.state.provinces.barrowlands.levies = 0
		sim.state.provinces.moat_cailin.levies = levyMax(sim, "moat_cailin")
		sim.state.armies.army_1.units = { levy_spearmen = levyMax(sim, "winterfell") + levyMax(sim, "barrowlands") - 656 }
		sim.journal:flush()
		sim:advanceToNextMonth()
		expect.equal(sim.state.provinces.winterfell.levies, 432)
		expect.equal(sim.state.provinces.barrowlands.levies, 224)
		local changes = sim.journal.changes
		expect.truthy(changes.provinces.winterfell and changes.provinces.barrowlands and changes.houses.stark, "replicated")
	end)

	t.test("an unpaid army loses men and morale every month; a paid one does not", function()
		local paid, unpaid = quietSim(), quietSim()
		for _, sim in { paid, unpaid } do
			-- Two levies cost more a month than Stark earns.
			submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = "winterfell" })
			submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = "white_harbor" })
		end
		local second = MilitaryRules.troops(unpaid.state.armies.army_2.units)
		unpaid.state.houses.stark.treasury = -100
		unpaid.journal:flush()
		paid:advanceToNextMonth()
		unpaid:advanceToNextMonth()
		local kept, left = paid.state.armies.army_1, unpaid.state.armies.army_1
		expect.equal(MilitaryRules.troops(kept.units), 10800)
		expect.equal(MilitaryRules.troops(left.units), 9720, "a tenth deserted")
		expect.equal(left.morale, kept.morale - unpaid.config.Military.UnpaidMoraleLoss)
		local events = unpaid.journal:flush().events
		local unpaidEvents = eventsOf(events, "ArmyUnpaid")
		expect.equal(#unpaidEvents, 1, "one notice a month")
		expect.deepEqual(unpaidEvents[1].audience, { "stark" })
		local text, tone = EventText.format(unpaidEvents[1], "stark")
		local gone = 1080 + math.ceil(second * 0.10 - 1e-9)
		expect.equal(text, `Your treasury is in debt: {EventText.troops(gone)} unpaid men have deserted your armies.`)
		expect.equal(tone, "bad")
		unpaid:advanceToNextMonth()
		expect.equal(MilitaryRules.troops(left.units), 9720 - 972, "and again the next month")
		expectValid(unpaid)

		-- An army left too small to hold together breaks up.
		local broken = quietSim({ ["Military.UnpaidDesertion"] = 0.999 })
		submitOk(broken, STARK, Commands.RaiseArmy, { provinceId = "winterfell" })
		submitOk(broken, STARK, Commands.RaiseArmy, { provinceId = "white_harbor" })
		broken.state.houses.stark.treasury = -100
		broken:advanceToNextMonth()
		expect.deepEqual(broken.state.armies, {})
		expectValid(broken)
	end)

	t.test("a house in debt that pays its wages out of income keeps its men", function()
		local sim = quietSim()
		submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = "moat_cailin" })
		sim.state.houses.stark.treasury = -100
		sim.journal:flush()
		sim:advanceToNextMonth()
		expect.equal(MilitaryRules.troops(sim.state.armies.army_1.units), 1150)
		expect.truthy(sim.state.houses.stark.treasury > -100, "and the debt shrinks")
		expect.equal(#eventsOf(sim.journal:flush().events, "ArmyUnpaid"), 0)
	end)

	t.test("no new levies are raised while the treasury is in debt", function()
		local sim = quietSim()
		sim.state.houses.stark.treasury = -0.5
		for _, command in { Commands.RaiseArmy, Commands.RaiseAllLevies } do
			local before = fx.TableUtil.deepCopy(sim.state)
			local result = sim:submit(STARK, command, { provinceId = "winterfell" })
			expect.result(result, Codes.InsufficientFunds, command)
			expect.truthy(string.find(result.message, "debt", 1, true), result.message)
			expect.deepEqual(sim.state, before, "nothing changed")
		end
		sim.state.houses.stark.treasury = 0
		submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = "winterfell" })
	end)

	t.test("disbanded men return at once only to the province they stand in", function()
		local sim = quietSim()
		submitOk(sim, STARK, Commands.RaiseAllLevies, { provinceId = "winterfell" })
		advanceUntil(sim, function()
			local armies = CampaignState.armiesOf(sim.state, "stark")
			return #armies == 1 and armies[1].trip == nil
		end)
		local host = CampaignState.armiesOf(sim.state, "stark")[1]
		local troops = MilitaryRules.troops(host.units)
		local before = pools(sim)
		local room = levyMax(sim, "winterfell") - before.winterfell
		local result = submitOk(sim, STARK, Commands.DisbandArmy, { armyId = host.id })
		expect.equal(result.data.returned, math.min(room, troops))
		expect.truthy(troops > result.data.returned, "a gathered host is more than one province holds")
		for id, levies in pools(sim) do
			expect.equal(levies, if id == "winterfell" then before[id] + result.data.returned else before[id], id)
		end
		expect.truthy(string.find(result.message, "levies refill over the coming months", 1, true), result.message)

		-- The others come back with the ordinary monthly refill.
		local home = atHome(sim, "stark")
		sim:advanceToNextMonth()
		expect.truthy(atHome(sim, "stark") > home, "and the pools fill again")
		expectValid(sim)
	end)

	t.test("disbanding abroad or at sea returns nobody at once", function()
		local sim = quietSim()
		submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = "moat_cailin" })
		submitOk(sim, STARK, Commands.MoveArmy, { armyId = "army_1", provinceId = "the_twins" })
		advanceUntil(sim, function()
			return sim.state.armies.army_1.locationId == "the_twins"
		end)
		local before = pools(sim)
		local result = submitOk(sim, STARK, Commands.DisbandArmy, { armyId = "army_1" })
		expect.equal(result.data.returned, 0)
		expect.deepEqual(pools(sim), before)

		submitOk(sim, GREYJOY, Commands.RaiseArmy, { provinceId = "pyke" })
		local x, y = MovementRules.castle("lannisport")
		submitOk(sim, GREYJOY, Commands.SailArmy, { armyId = "army_2", x = x, y = y })
		advanceUntil(sim, function()
			return MovementRules.atSea(sim.state.armies.army_2, CampaignState.todayNumber(sim.state))
		end)
		local atSea = submitOk(sim, GREYJOY, Commands.DisbandArmy, { armyId = "army_2" })
		expect.equal(atSea.data.returned, 0, "aboard ship")
		expectValid(sim)
	end)

	t.test("a marching army is in the province it is crossing: supply and disbanding go by that", function()
		local sim = quietSim()
		submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = "moat_cailin" })
		submitOk(sim, STARK, Commands.MoveArmy, { armyId = "army_1", provinceId = "the_twins" })
		local army = sim.state.armies.army_1
		local home, abroad = 0, 0
		while army.trip do
			sim:advanceDay()
			if CampaignState.todayNumber(sim.state) % sim.config.Military.SupplyTickDays == 0 then
				if army.locationId == "moat_cailin" then
					home += 1
					expect.equal(army.supply, 100, "still supplied from home")
				else
					abroad += 1
					expect.truthy(army.supply < 100, "living off Frey land")
				end
			end
		end
		expect.truthy(home > 0 and abroad > 0, "the march spans supply days on both sides of the border")

		-- Disbanding follows the same rule: before the border the men are in the province left...
		local early = quietSim()
		submitOk(early, STARK, Commands.RaiseArmy, { provinceId = "winterfell" })
		submitOk(early, STARK, Commands.RaiseArmy, { provinceId = "white_harbor" })
		submitOk(early, STARK, Commands.MoveArmy, { armyId = "army_1", provinceId = "white_harbor" })
		early:advanceDay()
		submitOk(early, STARK, Commands.DisbandArmy, { armyId = "army_1" })
		expect.equal(early.state.provinces.winterfell.levies, 10800)
		expect.equal(early.state.provinces.white_harbor.levies, 0)

		-- ...and across it, in the province ahead.
		local far = quietSim()
		submitOk(far, STARK, Commands.RaiseArmy, { provinceId = "winterfell" })
		submitOk(far, STARK, Commands.RaiseArmy, { provinceId = "white_harbor" })
		submitOk(far, STARK, Commands.MoveArmy, { armyId = "army_1", provinceId = "white_harbor" })
		local marching = far.state.armies.army_1
		advanceUntil(far, function()
			return marching.locationId == "white_harbor"
		end)
		local levies = pools(far)
		local result = submitOk(far, STARK, Commands.DisbandArmy, { armyId = "army_1" })
		expect.truthy(result.data.returned > 0)
		expect.equal(far.state.provinces.white_harbor.levies, levies.white_harbor + result.data.returned)
		expect.equal(far.state.provinces.winterfell.levies, levies.winterfell)
	end)

	t.test("a leaderless army is given a commander when one is free", function()
		local sim = quietSim()
		for _, provinceId in { "winterfell", "white_harbor", "barrowlands" } do
			submitOk(sim, STARK, Commands.RaiseArmy, { provinceId = provinceId })
		end
		expect.equal(sim.state.armies.army_3.commanderId, nil, "Stark has two adults to lead")
		local freed = sim.state.armies.army_1.commanderId
		submitOk(sim, STARK, Commands.DisbandArmy, { armyId = "army_1" })
		sim.state.armies.army_3.morale = sim.config.Military.MoraleMax
		sim.journal:flush()
		sim:advanceToNextMonth()
		expect.equal(sim.state.armies.army_3.commanderId, freed)
		expect.truthy(sim.journal.changes.armies.army_3, "replicated")
		expectValid(sim)
	end)
end
