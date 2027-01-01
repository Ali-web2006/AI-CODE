--!strict
--[[
	War — authoritative war: declaring it and making peace (the DeclareWar and OfferPeace commands),
	and processDay, the daily system that runs after the army has moved: battles between the
	standing armies of enemy realms, then sieges of the land they stand in.

	Formulas are in Shared/Rules/WarRules and BattleRules; chance (a commander's fate) comes from the
	campaign's DeterministicRng. Provinces, realms and armies are walked in sorted order.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local BattleRules = require(ReplicatedStorage.Shared.Rules.BattleRules)
local CharacterRules = require(ReplicatedStorage.Shared.Rules.CharacterRules)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local DeterministicRng = require(ReplicatedStorage.Shared.Util.DeterministicRng)
local EconomyRules = require(ReplicatedStorage.Shared.Rules.EconomyRules)
local GameTypes = require(ReplicatedStorage.Shared.Types.GameTypes)
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local TableUtil = require(ReplicatedStorage.Shared.Util.TableUtil)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)
local CampaignState = require(script.Parent.CampaignState)
local Military = require(script.Parent.Military)
local SimContext = require(script.Parent.SimContext)

type SimContext = SimContext.SimContext
type ArmyState = GameTypes.ArmyState
type WarState = GameTypes.WarState
type BattleState = GameTypes.BattleState

local Codes = Protocol.ResultCodes

export type Check = { ok: boolean, code: string, message: string }

local War = {}

local function reject(code: string, message: string): Check
	return { ok = false, code = code, message = message }
end

local OK: Check = { ok = true, code = Codes.Ok, message = "" }

-- Declaring war ------------------------------------------------------------------------------

function War.checkDeclare(sim: SimContext, houseId: string, provinceId: string): Check
	local state = sim.state
	local house = state.houses[houseId]
	if not house or house.extinct then
		return reject(Codes.NotAuthorized, "Your house no longer exists.")
	end
	local province = state.provinces[provinceId]
	local relation = province and CampaignState.relation(state, houseId, WarRules.realmOf(province.ownerHouseId))
	local code, message = WarRules.declareBlock(houseId, provinceId, {
		provinces = state.provinces,
		wars = state.wars,
		truces = state.truces,
		relation = if relation then relation.score else 0,
		today = CampaignState.todayNumber(state),
	}, sim.config)
	if code then
		return reject(code, message :: string)
	end
	return OK
end

-- Call after a successful check. Returns the realm declared on.
function War.applyDeclare(sim: SimContext, houseId: string, provinceId: string): string
	local state = sim.state
	local target = WarRules.realmOf(state.provinces[provinceId].ownerHouseId)
	local key = WarRules.key(houseId, target)
	state.wars[key] = {
		key = key,
		attacker = houseId,
		defender = target,
		goalProvinceId = provinceId,
		startDay = CampaignState.todayNumber(state),
		battleScore = 0,
		offers = {},
	}
	state.truces[key] = nil
	local relation = CampaignState.relation(state, houseId, target)
	if relation then
		relation.score = sim.config.Diplomacy.MinRelation
		sim.journal:markRelation(relation.key)
	end
	sim.journal:markWar()
	SimContext.emitEvent(sim, "WarDeclared", "high", nil, {
		attackerHouseId = houseId,
		defenderHouseId = target,
		provinceId = provinceId,
	})
	if sim.warDeclared then
		sim.warDeclared(houseId, target)
	end
	return target
end

-- Peace ----------------------------------------------------------------------------------------

local function isWhiteAccepted(sim: SimContext, war: WarState, by: string): boolean
	if war.offers[by] == "white" or not sim.isHumanControlled(by) then
		return true
	end
	return false
end

-- Would a computer house, `realmId`, take a white peace now?
function War.acceptsWhite(sim: SimContext, war: WarState, realmId: string): boolean
	local score = WarRules.score(sim.state, war, realmId, sim.config)
	local weary = CampaignState.todayNumber(sim.state) - war.startDay >= sim.config.War.WearyDays
	return score <= 0 or (weary and score < sim.config.War.DemandScore)
end

function War.checkPeace(sim: SimContext, houseId: string, targetHouseId: string, terms: string): Check
	local state = sim.state
	if WarRules.realmOf(houseId) ~= houseId then
		return reject(Codes.NotAuthorized, "Only your liege makes peace.")
	end
	local target = Content.houses[targetHouseId]
	if not target or not state.houses[targetHouseId] then
		return reject(Codes.NotFound, "That house does not exist.")
	end
	local war = state.wars[WarRules.key(houseId, targetHouseId)]
	if not war or WarRules.realmOf(targetHouseId) ~= targetHouseId then
		return reject(Codes.InvalidTarget, `You are not at war with {target.name}.`)
	end
	if terms == "demand" then
		local score = WarRules.score(state, war, houseId, sim.config)
		if score < sim.config.War.DemandScore then
			return reject(Codes.InvalidTarget, `You cannot dictate terms yet: war score {score} of {sim.config.War.DemandScore}.`)
		end
	elseif terms == "white" then
		if not sim.isHumanControlled(targetHouseId) and not War.acceptsWhite(sim, war, targetHouseId) then
			return reject(Codes.InvalidTarget, `{target.name} refuse: they believe they are winning.`)
		end
	elseif terms ~= "yield" then
		return reject(Codes.InvalidPayload, "There is no such peace.")
	end
	return OK
end

--[[
	Ends a war. `winner` (a realm head, or nil for a white peace) gets what it fought for: the
	attacker the goal province, the defender reparations from the attacker. Every occupation between
	the two realms ends, their sieges and battles stop, and a truce begins.
]]
local function endWar(sim: SimContext, war: WarState, winner: string?)
	local state = sim.state
	local provinceId: string? = nil
	local gold = 0
	if winner == war.attacker then
		local province = state.provinces[war.goalProvinceId]
		if province and WarRules.realmOf(province.ownerHouseId) == war.defender and WarRules.canChangeHands(state.provinces, war.goalProvinceId) then
			local loser = province.ownerHouseId
			province.ownerHouseId = war.attacker
			province.occupierHouseId = nil
			province.levies = 0
			provinceId = war.goalProvinceId
			sim.journal:markProvince(war.goalProvinceId)
			sim.journal:markHouse(loser)
			sim.journal:markHouse(war.attacker)
		end
	end
	if winner and not provinceId then
		local loserId = if winner == war.attacker then war.defender else war.attacker
		local loser, gainer = state.houses[loserId], state.houses[winner]
		gold = EconomyRules.roundGold(math.max(0, loser.treasury) * sim.config.War.ReparationShare)
		loser.treasury = EconomyRules.roundGold(loser.treasury - gold)
		gainer.treasury = EconomyRules.roundGold(gainer.treasury + gold)
		sim.journal:markHouse(loserId)
		sim.journal:markHouse(winner)
	end

	local function theirs(a: string, b: string): boolean
		return (a == war.attacker and b == war.defender) or (a == war.defender and b == war.attacker)
	end
	for _, id in Content.provinceIds do
		local province = state.provinces[id]
		local siege = state.sieges[id]
		if siege and theirs(siege.realmId, WarRules.controller(province)) then
			state.sieges[id] = nil
		end
		if province.occupierHouseId and theirs(WarRules.realmOf(province.ownerHouseId), WarRules.realmOf(province.occupierHouseId)) then
			province.occupierHouseId = nil
			sim.journal:markProvince(id)
			sim.journal:markHouse(province.ownerHouseId)
		end
		local battle = state.battles[id]
		if battle and theirs(battle.attacker, battle.defender) then
			state.battles[id] = nil
		end
	end
	state.wars[war.key] = nil
	state.truces[war.key] = CampaignState.todayNumber(state) + sim.config.War.TruceDays
	local relation = CampaignState.relation(state, war.attacker, war.defender)
	if relation then
		relation.score = sim.config.War.PeaceRelation
		sim.journal:markRelation(relation.key)
	end
	sim.journal:markWar()
	SimContext.emitEvent(sim, "PeaceMade", "high", nil, {
		attackerHouseId = war.attacker,
		defenderHouseId = war.defender,
		winnerHouseId = winner,
		provinceId = provinceId,
		gold = gold,
	})
end

-- Call after a successful check. Returns "peace", or "offered" when a player enemy must answer.
function War.applyPeace(sim: SimContext, houseId: string, targetHouseId: string, terms: string): string
	local war = sim.state.wars[WarRules.key(houseId, targetHouseId)]
	if terms == "demand" then
		endWar(sim, war, houseId)
	elseif terms == "yield" then
		endWar(sim, war, targetHouseId)
	elseif isWhiteAccepted(sim, war, targetHouseId) then
		endWar(sim, war, nil)
	else
		war.offers[houseId] = "white"
		sim.journal:markWar()
		SimContext.emitEvent(sim, "PeaceOffered", "high", { houseId, targetHouseId }, {
			houseId = houseId,
			targetHouseId = targetHouseId,
		})
		return "offered"
	end
	return "peace"
end

-- Battles ----------------------------------------------------------------------------------------

-- The standing armies of each province, by realm.
local function standing(state: GameTypes.CampaignState): { [string]: { [string]: { ArmyState } } }
	local out: { [string]: { [string]: { ArmyState } } } = {}
	for _, armyId in TableUtil.sortedKeys(state.armies) do
		local army = state.armies[armyId]
		if army.legStartDay == nil then
			local here = out[army.locationId]
			if not here then
				here = {}
				out[army.locationId] = here
			end
			local realm = WarRules.realmOf(army.houseId)
			here[realm] = here[realm] or {}
			table.insert(here[realm], army)
		end
	end
	return out
end

local function newBattle(state: GameTypes.CampaignState, provinceId: string, here: { [string]: { ArmyState } }): BattleState?
	local realms = TableUtil.sortedKeys(here)
	local holder = WarRules.controller(state.provinces[provinceId])
	for i = 1, #realms do
		for j = i + 1, #realms do
			local a, b = realms[i], realms[j]
			if WarRules.atWar(state.wars, a, b) then
				-- The side holding the ground defends; on neutral ground, the one that came first.
				local function first(realm: string): number
					return tonumber(string.match(here[realm][1].id, "%d+$")) or 0
				end
				local defender = if holder == a then a elseif holder == b then b elseif first(a) <= first(b) then a else b
				return {
					attacker = if defender == a then b else a,
					defender = defender,
					startDay = CampaignState.todayNumber(state),
					attackerLost = 0,
					defenderLost = 0,
				}
			end
		end
	end
	return nil
end

local function commanderFate(sim: SimContext, army: ArmyState, chance: number, provinceId: string)
	local state = sim.state
	local commanderId = army.commanderId
	local commander = if commanderId then state.characters[commanderId] else nil
	if not commander or not DeterministicRng.chance(state.rng, chance) then
		return
	end
	for _, house in state.houses do
		if house.rulerId == commander.id then
			return -- shortcut: rulers never die in battle, until heirs can succeed them (milestone M6)
		end
	end
	commander.alive = false
	commander.deathDate = table.clone(state.clock.date)
	army.commanderId = nil
	sim.journal:markCharacter(commander.id)
	SimContext.emitEvent(sim, "CommanderSlain", "high", nil, {
		houseId = army.houseId,
		characterId = commander.id,
		name = CharacterRules.displayName(commander :: any),
		provinceId = provinceId,
	})
end

local function destroy(sim: SimContext, army: ArmyState, provinceId: string)
	commanderFate(sim, army, sim.config.War.CommanderSlainDestroyed, provinceId)
	sim.state.armies[army.id] = nil
	sim.journal:markArmyRemoved(army.id)
	sim.journal:markHouse(army.houseId)
	SimContext.emitEvent(sim, "ArmyDestroyed", "high", { army.houseId }, {
		houseId = army.houseId,
		armyId = army.id,
		originId = army.originId,
		provinceId = provinceId,
	})
end

-- Where a broken army flees: a neighbour with no enemy in it, overland if it can, its own realm's
-- land first. By sea only when the house has the ships free to carry it.
local function retreatFrom(sim: SimContext, army: ArmyState, here: { [string]: { [string]: { ArmyState } } }): string?
	local state = sim.state
	local realm = WarRules.realmOf(army.houseId)
	local adjacent = Content.provinces[army.locationId].adjacent
	local ships = Military.shipsTotal(sim, army.houseId) - Military.shipsInUse(sim, army.houseId)
	local canSail = ships >= MilitaryRules.shipsNeeded(MilitaryRules.troops(army.units), sim.config.Military)
	local function safe(neighbour: string): boolean
		for other in here[neighbour] or {} do
			if WarRules.atWar(state.wars, realm, other) then
				return false
			end
		end
		return true
	end
	for _, bySea in { false, true } do
		if bySea and not canSail then
			break
		end
		local fallback: string? = nil
		for _, neighbour in TableUtil.sortedKeys(adjacent) do
			if (adjacent[neighbour] == "sea") == bySea and safe(neighbour) then
				if WarRules.controller(state.provinces[neighbour]) == realm then
					return neighbour
				end
				fallback = fallback or neighbour
			end
		end
		if fallback then
			return fallback
		end
	end
	return nil
end

local function withoutMen(army: ArmyState, lost: number)
	local left = table.clone(army.units)
	for unitId, count in MilitaryRules.splitMen(lost, army.units) do
		local rest = left[unitId] - count
		left[unitId] = if rest > 0 then rest else nil
	end
	army.units = left
end

local function rout(sim: SimContext, army: ArmyState, provinceId: string, here: { [string]: { [string]: { ArmyState } } }, dayNumber: number)
	withoutMen(army, math.ceil(MilitaryRules.troops(army.units) * sim.config.War.PursuitLoss - 1e-9))
	local destination = retreatFrom(sim, army, here)
	local days = destination and MilitaryRules.legDays(army.locationId, destination, army.units, sim.config.Military)
	if not destination or not days or MilitaryRules.troops(army.units) < sim.config.Military.MinArmySize / 2 then
		destroy(sim, army, provinceId)
		return
	end
	commanderFate(sim, army, sim.config.War.CommanderSlainRouted, provinceId)
	army.route = { destination }
	army.legStartDay = dayNumber
	army.legEndDay = dayNumber + days
	army.gather = false
	sim.journal:markArmy(army.id)
	sim.journal:markHouse(army.houseId)
end

-- One day of a battle; returns false when one side is gone.
local function fight(sim: SimContext, provinceId: string, battle: BattleState, here: { [string]: { [string]: { ArmyState } } }, dayNumber: number): boolean
	local state = sim.state
	local definition = Content.provinces[provinceId]
	local sides = { here[provinceId][battle.attacker], here[provinceId][battle.defender] }
	local fighters = {}
	for index, armies in sides do
		local list = {}
		for _, army in armies do
			local commander = if army.commanderId then state.characters[army.commanderId] else nil
			table.insert(list, { units = army.units, morale = army.morale, supply = army.supply, martial = if commander then commander.skills.martial else nil })
		end
		fighters[index] = list
	end
	local day = BattleRules.day(fighters[1], fighters[2], definition.terrainId, definition.regionId, sim.config)
	local losses = { day.attackerLosses, day.defenderLosses }
	local morale = { day.attackerMoraleLoss, day.defenderMoraleLoss }
	battle.attackerLost += losses[1]
	battle.defenderLost += losses[2]

	local broken: { { ArmyState } } = { {}, {} }
	local dead: { { ArmyState } } = { {}, {} }
	for index, armies in sides do
		local heads: { [string]: number } = {}
		for _, army in armies do
			heads[army.id] = MilitaryRules.troops(army.units)
		end
		local shares = MilitaryRules.splitMen(losses[index], heads)
		for _, army in armies do
			withoutMen(army, shares[army.id] or 0)
			army.morale = math.max(0, army.morale - morale[index])
			sim.journal:markArmy(army.id)
			sim.journal:markHouse(army.houseId)
			if MilitaryRules.troops(army.units) < sim.config.Military.MinArmySize / 2 then
				table.insert(dead[index], army)
			elseif army.morale <= sim.config.War.BreakMorale then
				table.insert(broken[index], army)
			end
		end
	end
	-- Should both sides break the same day, the defender holds the field.
	if #broken[1] + #dead[1] == #sides[1] and #broken[2] > 0 and #broken[2] + #dead[2] == #sides[2] then
		for _, army in broken[2] do
			army.morale = sim.config.War.BreakMorale + 1
		end
		broken[2] = {}
	end

	local left = { #sides[1], #sides[2] }
	for index = 1, 2 do
		for _, army in dead[index] do
			destroy(sim, army, provinceId)
			left[index] -= 1
		end
		for _, army in broken[index] do
			rout(sim, army, provinceId, here, dayNumber)
			left[index] -= 1
		end
	end
	if left[1] > 0 and left[2] > 0 then
		return true
	end

	local winner: string? = if left[1] > 0 then battle.attacker elseif left[2] > 0 then battle.defender else nil
	local war = state.wars[WarRules.key(battle.attacker, battle.defender)]
	if winner and war and battle.attackerLost + battle.defenderLost >= sim.config.War.BattleScoreMinLosses then
		war.battleScore += if winner == war.attacker then sim.config.War.BattleScore else -sim.config.War.BattleScore
		war.battleScore = math.clamp(war.battleScore, -sim.config.War.MaxBattleScore, sim.config.War.MaxBattleScore)
	end
	SimContext.emitEvent(sim, "BattleEnded", "high", nil, {
		provinceId = provinceId,
		attackerHouseId = battle.attacker,
		defenderHouseId = battle.defender,
		winnerHouseId = winner,
		attackerLost = battle.attackerLost,
		defenderLost = battle.defenderLost,
	})
	return false
end

local function battles(sim: SimContext, here: { [string]: { [string]: { ArmyState } } }, dayNumber: number)
	local state = sim.state
	for _, provinceId in Content.provinceIds do
		local armies = here[provinceId]
		local battle = state.battles[provinceId]
		if battle and not (armies and armies[battle.attacker] and armies[battle.defender]) then
			state.battles[provinceId] = nil -- one side melted away between the days
			battle = nil
			sim.journal:markWar()
		end
		if not battle and armies then
			local begun = newBattle(state, provinceId, armies)
			if begun then
				state.battles[provinceId] = begun
				battle = begun
				SimContext.emitEvent(sim, "BattleBegan", "high", nil, {
					provinceId = provinceId,
					attackerHouseId = begun.attacker,
					defenderHouseId = begun.defender,
				})
			end
		end
		if battle then
			if not fight(sim, provinceId, battle, here, dayNumber) then
				state.battles[provinceId] = nil
			end
			sim.journal:markWar()
		end
	end
end

-- Sieges -----------------------------------------------------------------------------------------

-- Takes the walls: `realmId`'s armies now hold the province (or free it for its owner).
local function fall(sim: SimContext, provinceId: string, realmId: string, armies: { ArmyState })
	local state = sim.state
	local province = state.provinces[provinceId]
	local owner = WarRules.realmOf(province.ownerHouseId)
	local garrison = province.garrisonTroops
	local assault = math.ceil(garrison * sim.config.War.AssaultLossShare - 1e-9)
	if assault > 0 then
		local heads: { [string]: number } = {}
		local total = 0
		for _, army in armies do
			heads[army.id] = MilitaryRules.troops(army.units)
			total += heads[army.id]
		end
		local shares = MilitaryRules.splitMen(math.min(assault, total), heads)
		for _, army in armies do
			withoutMen(army, shares[army.id] or 0)
			sim.journal:markArmy(army.id)
			sim.journal:markHouse(army.houseId)
			if next(army.units) == nil then
				destroy(sim, army, provinceId)
			end
		end
	end
	province.garrisonTroops = 0
	-- A realm that is not the owner's enemy only drives out the occupier.
	local occupies = realmId ~= owner and WarRules.atWar(state.wars, realmId, owner)
	province.occupierHouseId = if occupies then realmId else nil
	sim.journal:markProvince(provinceId)
	sim.journal:markHouse(province.ownerHouseId)
	SimContext.emitEvent(sim, if occupies then "ProvinceOccupied" else "ProvinceLiberated", "high", nil, {
		provinceId = provinceId,
		houseId = if occupies then realmId else owner,
	})
end

local function sieges(sim: SimContext, here: { [string]: { [string]: { ArmyState } } })
	local state = sim.state
	for _, provinceId in Content.provinceIds do
		if state.battles[provinceId] then
			continue -- a siege waits while the armies outside the walls fight
		end
		local province = state.provinces[provinceId]
		local holder = WarRules.controller(province)
		local besieger: string? = nil
		local armies = here[provinceId]
		if armies then
			local defended = false
			for realm, list in armies do
				-- Armies removed by today's battle no longer stand here.
				for _, army in list do
					if state.armies[army.id] and army.legStartDay == nil and realm == holder then
						defended = true
					end
				end
			end
			if not defended then
				for _, realm in TableUtil.sortedKeys(armies) do
					if WarRules.atWar(state.wars, realm, holder) then
						besieger = realm
						break
					end
				end
			end
		end

		local present: { ArmyState } = {}
		local men, engines = 0, 0
		if besieger then
			for _, army in (armies :: any)[besieger] do
				if state.armies[army.id] and army.legStartDay == nil then
					table.insert(present, army)
					for unitId, count in army.units do
						men += count
						if Content.units[unitId].siege > 0 then
							engines += count
						end
					end
				end
			end
		end

		local siege = state.sieges[provinceId]
		if #present == 0 then
			if siege then
				state.sieges[provinceId] = nil
				sim.journal:markWar()
			end
			continue
		end
		if not siege or siege.realmId ~= besieger then
			siege = { realmId = besieger :: string, progress = 0 }
			state.sieges[provinceId] = siege
		end
		local gained = BattleRules.siegeDay(men, engines, province.garrisonTroops, Content.provinces[provinceId].holding.kind, sim.config)
		siege.progress = math.min(1000, siege.progress + gained)
		sim.journal:markWar()
		if siege.progress >= 1000 then
			state.sieges[provinceId] = nil
			fall(sim, provinceId, besieger :: string, present)
		end
	end
end

function War.processDay(sim: SimContext, dayNumber: number)
	local state = sim.state
	if next(state.wars) == nil and next(state.battles) == nil and next(state.sieges) == nil then
		return
	end
	local here = standing(state)
	battles(sim, here, dayNumber)
	sieges(sim, here)
end

return War
