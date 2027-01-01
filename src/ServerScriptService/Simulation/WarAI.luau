--!strict
--[[
	WarAI — how computer houses fight a war they are in. Every few days each one:
	  * raises the levies it can afford to keep for a year, and joins its armies together;
	  * sends each free army to its own land where the enemy stands, besieges or occupies, or, for
	    the attacker, to the province the war is for, if the army is strong enough for what waits;
	  * (realm heads) dictates terms when winning, gives in when badly beaten, and seeks a white
	    peace when the war drags on.
	After a war it marches its armies home and disbands them, and it sends men home before it
	would fall into debt.

	Once a month a computer realm head may also start a war: on an old enemy it can clearly
	outnumber, for a province it can reach, if its ruler has the appetite. The same rules apply
	whether the target is led by a player or the computer.

	Every order goes through CommandProcessor.submit, so computer houses obey the same rules as
	players.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CalendarDate = require(ReplicatedStorage.Shared.Util.CalendarDate)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local DeterministicRng = require(ReplicatedStorage.Shared.Util.DeterministicRng)
local EconomyRules = require(ReplicatedStorage.Shared.Rules.EconomyRules)
local GameTypes = require(ReplicatedStorage.Shared.Types.GameTypes)
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local TableUtil = require(ReplicatedStorage.Shared.Util.TableUtil)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)
local AIDirector = require(script.Parent.AIDirector)
local CampaignState = require(script.Parent.CampaignState)
local CommandProcessor = require(script.Parent.CommandProcessor)
local Economy = require(script.Parent.Economy)
local Military = require(script.Parent.Military)
local SimContext = require(script.Parent.SimContext)
local War = require(script.Parent.War)

type SimContext = SimContext.SimContext
type ArmyState = GameTypes.ArmyState
type WarState = GameTypes.WarState

local Commands = Protocol.Commands

-- An army takes on an enemy at least this much of its own strength in men.
local ODDS = 0.8

local WarAI = {}

local function submit(sim: SimContext, houseId: string, command: string, payload: { [string]: any }): boolean
	return CommandProcessor.submit(sim, { kind = "ai", houseId = houseId }, command, payload).ok
end

local function warsOf(state: GameTypes.CampaignState, realmId: string): { WarState }
	local list = {}
	for _, key in TableUtil.sortedKeys(state.wars) do
		local war = state.wars[key]
		if war.attacker == realmId or war.defender == realmId then
			table.insert(list, war)
		end
	end
	return list
end

local function enemyOf(war: WarState, realmId: string): string
	return if war.attacker == realmId then war.defender else war.attacker
end

-- Sends men home, costliest army first, until the house can pay this month's bill.
local function economise(sim: SimContext, houseId: string)
	local state = sim.state
	local house = state.houses[houseId]
	local armies = CampaignState.armiesOf(state, houseId)
	table.sort(armies, function(a: ArmyState, b: ArmyState): boolean
		local ua, ub = MilitaryRules.upkeep(a.units, sim.config.Military), MilitaryRules.upkeep(b.units, sim.config.Military)
		return if ua ~= ub then ua > ub else a.id < b.id
	end)
	for _, army in armies do
		-- What was run up so far this month is owed whatever happens.
		local upkeep = house.armyUpkeepAccrued / 30 + Economy.armyUpkeep(sim, houseId)
		local budget: EconomyRules.HouseBudget = Economy.budgetFor(sim, houseId, upkeep)
		if house.treasury + budget.net >= 0 then
			return
		end
		submit(sim, houseId, Commands.DisbandArmy, { armyId = army.id })
	end
end

-- The provinces whose levies the house could raise and pay for a year, fullest first, and the men
-- they would give.
local function musterPlan(sim: SimContext, houseId: string): ({ string }, number)
	local state = sim.state
	local owned = CampaignState.ownedProvinces(state, houseId)
	table.sort(owned, function(a: GameTypes.ProvinceState, b: GameTypes.ProvinceState): boolean
		return if a.levies ~= b.levies then a.levies > b.levies else a.id < b.id
	end)
	local chosen: { string } = {}
	local men = 0
	local upkeep = Economy.armyUpkeep(sim, houseId)
	for _, province in owned do
		-- A half-empty pool is left to fill: a trickle of tiny armies helps nobody.
		if province.levies * 2 < MilitaryRules.provinceLevyMax(province, sim.config.Military) then
			continue
		end
		if not MilitaryRules.holds(province, houseId) or state.sieges[province.id] then
			continue
		end
		local with = upkeep
			+ MilitaryRules.upkeep(MilitaryRules.splitMen(province.levies, MilitaryRules.composition(houseId)), sim.config.Military)
		local budget: EconomyRules.HouseBudget = Economy.budgetFor(sim, houseId, with)
		if state.houses[houseId].treasury + 12 * budget.net >= 0 then
			table.insert(chosen, province.id)
			men += province.levies
			upkeep = with
		end
	end
	return chosen, men
end

local function muster(sim: SimContext, houseId: string)
	local chosen = musterPlan(sim, houseId)
	for _, provinceId in chosen do
		submit(sim, houseId, Commands.RaiseArmy, { provinceId = provinceId })
	end
end

local function mergeTogether(sim: SimContext, houseId: string)
	local first: { [string]: string } = {}
	for _, army in CampaignState.armiesOf(sim.state, houseId) do
		if Military.isIdle(army) and not Military.engaged(sim, army) then
			local into = first[army.locationId]
			if into then
				submit(sim, houseId, Commands.MergeArmies, { armyId = army.id, intoArmyId = into })
			else
				first[army.locationId] = army.id
			end
		end
	end
end

-- Men of enemy realms standing in each province.
local function enemiesStanding(sim: SimContext, realmId: string): { [string]: number }
	local men: { [string]: number } = {}
	for _, army in sim.state.armies do
		if army.legStartDay == nil and WarRules.atWar(sim.state.wars, realmId, army.houseId) then
			men[army.locationId] = (men[army.locationId] or 0) + MilitaryRules.troops(army.units)
		end
	end
	return men
end

-- The provinces worth marching to, and the men an army needs there.
local function targets(sim: SimContext, realmId: string): { [string]: number }
	local state = sim.state
	local enemies = enemiesStanding(sim, realmId)
	local out: { [string]: number } = {}
	for _, provinceId in Content.provinceIds do
		local province = state.provinces[provinceId]
		local ours = WarRules.realmOf(province.ownerHouseId) == realmId
		local siege = state.sieges[provinceId]
		if ours and (enemies[provinceId] or WarRules.controller(province) ~= realmId or (siege and WarRules.atWar(state.wars, realmId, siege.realmId))) then
			out[provinceId] = math.ceil(ODDS * (enemies[provinceId] or 0))
		end
	end
	for _, war in warsOf(state, realmId) do
		local province = state.provinces[war.goalProvinceId]
		if war.attacker == realmId and WarRules.controller(province) ~= realmId then
			-- Enough to invest the walls, and to face whatever guards them.
			out[war.goalProvinceId] = math.max(province.garrisonTroops + 1, math.ceil(ODDS * (enemies[war.goalProvinceId] or 0)))
		end
	end
	return out
end

local function march(sim: SimContext, houseId: string)
	local realmId = WarRules.realmOf(houseId)
	local wanted = targets(sim, realmId)
	local armies = CampaignState.armiesOf(sim.state, houseId)
	local main: ArmyState? = nil
	for _, army in armies do
		if main == nil or MilitaryRules.troops(army.units) > MilitaryRules.troops(main.units) then
			main = army
		end
	end
	for _, army in armies do
		if not Military.isIdle(army) or Military.engaged(sim, army) then
			continue
		end
		local men = MilitaryRules.troops(army.units)
		local here = wanted[army.locationId]
		if here and men >= here then
			continue -- already where it is needed
		end
		local best: string? = nil
		local bestDays = math.huge
		local canSail = Military.shipsTotal(sim, houseId) >= MilitaryRules.shipsNeeded(men, sim.config.Military)
		for _, provinceId in TableUtil.sortedKeys(wanted) do
			if men >= wanted[provinceId] and provinceId ~= army.locationId then
				local path, days = MovementRules.findPath(army.locationId, provinceId, army.units, canSail, sim.config.Military)
				if path and days < bestDays then
					best, bestDays = provinceId, days
				end
			end
		end
		-- Too weak to go alone: join the main army.
		if not best and main and main.id ~= army.id and main.locationId ~= army.locationId then
			best = main.locationId
		end
		if best then
			submit(sim, houseId, Commands.MoveArmy, { armyId = army.id, provinceId = best })
		end
	end
end

local function seekPeace(sim: SimContext, realmId: string)
	local state = sim.state
	local settings = sim.config.War
	for _, war in warsOf(state, realmId) do
		local enemy = enemyOf(war, realmId)
		local score = WarRules.score(state, war, realmId, sim.config)
		local age = CampaignState.todayNumber(state) - war.startDay
		local terms: string? = nil
		if score >= settings.DemandScore then
			terms = "demand"
		elseif score <= -settings.DemandScore and age >= 90 then
			terms = "yield"
		elseif age >= settings.WearyDays or war.offers[enemy] == "white" then
			if War.acceptsWhite(sim, war, realmId) and war.offers[realmId] == nil then
				terms = "white"
			end
		end
		if terms then
			submit(sim, realmId, Commands.OfferPeace, { targetHouseId = enemy, terms = terms })
		end
	end
end

-- Armies left over from a war that has ended: home, then disbanded.
local function standDown(sim: SimContext, houseId: string)
	local state = sim.state
	for _, army in CampaignState.armiesOf(state, houseId) do
		if not Military.isIdle(army) then
			continue
		end
		if MilitaryRules.holds(state.provinces[army.locationId], houseId) then
			submit(sim, houseId, Commands.DisbandArmy, { armyId = army.id })
			continue
		end
		local owned = CampaignState.ownedProvinces(state, houseId)
		local canSail = Military.shipsTotal(sim, houseId) >= MilitaryRules.shipsNeeded(MilitaryRules.troops(army.units), sim.config.Military)
		local best: string? = nil
		local bestDays = math.huge
		for _, province in owned do
			local path, days = MovementRules.findPath(army.locationId, province.id, army.units, canSail, sim.config.Military)
			if path and days < bestDays then
				best, bestDays = province.id, days
			end
		end
		if best then
			submit(sim, houseId, Commands.MoveArmy, { armyId = army.id, provinceId = best })
		else
			submit(sim, houseId, Commands.DisbandArmy, { armyId = army.id })
		end
	end
end

-- Whether the realm made peace recently (its truce still runs).
local function afterWar(state: GameTypes.CampaignState, realmId: string): boolean
	local today = CampaignState.todayNumber(state)
	for key, last in state.truces do
		local relation = state.relations[key]
		if relation and last > today and (relation.a == realmId or relation.b == realmId) then
			return true
		end
	end
	return false
end

-- The men a realm could put in the field: its armies, and the levies its houses could pay for.
-- Also the share of its levies that is ready (at home or under arms).
local function strength(sim: SimContext, realmId: string): (number, number)
	local state = sim.state
	local men, ready, maximum = 0, 0, 0
	for _, houseId in CampaignState.activeHouseIds(state) do
		if WarRules.realmOf(houseId) ~= realmId then
			continue
		end
		for _, army in CampaignState.armiesOf(state, houseId) do
			men += MilitaryRules.troops(army.units)
			ready += MilitaryRules.troops(army.units)
		end
		local _, musterable = musterPlan(sim, houseId)
		men += musterable
		for _, province in CampaignState.ownedProvinces(state, houseId) do
			maximum += MilitaryRules.provinceLevyMax(province, sim.config.Military)
			if MilitaryRules.holds(province, houseId) then
				ready += province.levies
			end
		end
	end
	return men, ready / math.max(1, maximum)
end

-- The province of `targetId` the realm would fight for with `men` men: over a land border if it
-- can, else across a sea its fleet can carry them all over; the weakest garrison first.
local function goalAgainst(sim: SimContext, realmId: string, targetId: string, men: number): string?
	local state = sim.state
	local canSail = Military.shipsTotal(sim, realmId) >= MilitaryRules.shipsNeeded(men, sim.config.Military)
	local best: string? = nil
	local bestReach, bestGarrison = math.huge, math.huge
	for _, provinceId in Content.provinceIds do
		local province = state.provinces[provinceId]
		if WarRules.realmOf(province.ownerHouseId) ~= targetId or not WarRules.canChangeHands(state.provinces, provinceId) then
			continue
		end
		if men <= 2 * province.garrisonTroops then
			continue
		end
		local reach = math.huge
		for neighbour, kind in Content.provinces[provinceId].adjacent do
			if WarRules.controller(state.provinces[neighbour]) == realmId then
				if kind ~= "sea" then
					reach = 0
				elseif canSail then
					reach = math.min(reach, 1)
				end
			end
		end
		if reach < bestReach or (reach == bestReach and reach < math.huge and province.garrisonTroops < bestGarrison) then
			best, bestReach, bestGarrison = provinceId, reach, province.garrisonTroops
		end
	end
	return best
end

-- The share of its starting provinces a realm still holds.
local function holdings(state: GameTypes.CampaignState, realmId: string): number
	local start, now = 0, 0
	local bookmark = Content.bookmarks[state.bookmarkId]
	for _, provinceId in Content.provinceIds do
		if WarRules.realmOf(bookmark.provinces[provinceId].ownerHouseId) == realmId then
			start += 1
		end
		if WarRules.realmOf(state.provinces[provinceId].ownerHouseId) == realmId then
			now += 1
		end
	end
	return now / math.max(1, start)
end

-- Whether a computer realm head starts a war this month, and on whom.
local function considerWar(sim: SimContext, realmId: string)
	local state = sim.state
	local settings = sim.config.War.AI
	local appetite = AIDirector.personality(sim, realmId).war
	if appetite < settings.MinAppetite or #warsOf(state, realmId) > 0 or state.houses[realmId].treasury < 0 then
		return
	end
	local men, ready = strength(sim, realmId)
	if ready < settings.ReadyShare or not DeterministicRng.chance(state.rng, settings.ChancePerMonth * appetite) then
		return
	end
	local today = CampaignState.todayNumber(state)
	local goal: string? = nil
	local worst = math.huge -- the bitterest enmity found
	for _, targetId in CampaignState.activeHouseIds(state) do
		local relation = targetId ~= realmId and CampaignState.relation(state, realmId, targetId)
		if not relation or WarRules.realmOf(targetId) ~= targetId then
			continue
		end
		-- Old enmities count, not only today's mood; envoys keep the peace only once they have made
		-- friends (WarRules.declareBlock).
		local enmity = math.min(relation.score, relation.baseline)
		if enmity > settings.MaxRelation or enmity >= worst or relation.score >= sim.config.War.MaxRelationToDeclare then
			continue
		end
		if (state.truces[relation.key] or 0) > today or holdings(state, targetId) < settings.MinRealmShare then
			continue
		end
		local theirs = strength(sim, targetId)
		if #warsOf(state, targetId) > 0 then
			theirs /= 2 -- its back is turned
		end
		if men >= settings.Advantage * theirs then
			local province = goalAgainst(sim, realmId, targetId, men)
			if province then
				goal, worst = province, enmity
			end
		end
	end
	if goal then
		submit(sim, realmId, Commands.DeclareWar, { provinceId = goal })
	end
end

-- Monthly: computer realm heads decide whether to start a war.
function WarAI.processMonth(sim: SimContext, monthIndex: number)
	local state = sim.state
	local start = CalendarDate.monthIndex(Content.bookmarks[state.bookmarkId].startDate)
	if monthIndex - start + 1 < sim.config.War.AI.GraceMonths then
		return
	end
	for _, houseId in CampaignState.activeHouseIds(state) do
		local count = 0
		for _ in state.wars do
			count += 1
		end
		if count >= sim.config.War.AI.MaxWars then
			return
		end
		if not sim.isHumanControlled(houseId) and WarRules.realmOf(houseId) == houseId then
			considerWar(sim, houseId)
		end
	end
end

function WarAI.processDay(sim: SimContext, dayNumber: number)
	local state = sim.state
	if dayNumber % sim.config.Military.SupplyTickDays ~= 0 or (next(state.wars) == nil and next(state.truces) == nil) then
		return
	end
	for _, houseId in CampaignState.activeHouseIds(state) do
		if sim.isHumanControlled(houseId) then
			continue
		end
		local realmId = WarRules.realmOf(houseId)
		if #warsOf(state, realmId) > 0 then
			economise(sim, houseId)
			muster(sim, houseId)
			mergeTogether(sim, houseId)
			march(sim, houseId)
			if realmId == houseId then
				seekPeace(sim, realmId)
			end
		elseif afterWar(state, realmId) then
			standDown(sim, houseId)
		end
	end
end

return WarAI
