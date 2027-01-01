--!strict
--[[
	War — authoritative war: declaring it and making peace (the DeclareWar and OfferPeace commands);
	meet, which Movement calls to start and join battles where enemy armies come close; and
	processDay, the daily system that runs after the armies have moved: a day of every battle, then
	sieges of the castles armies stand before.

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
local MapGrid = require(ReplicatedStorage.Shared.Rules.MapGrid)
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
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

-- Meetings ---------------------------------------------------------------------------------------

type Move = { x0: number, y0: number, x1: number, y1: number }
type Contact = { t: number, a: ArmyState, b: ArmyState, x: number, y: number }

-- Whether two points that close are really in reach of each other: no sea and no mountain wall
-- between them.
local function reachable(a: ArmyState, b: ArmyState, x: number, y: number): boolean
	local grid = MapGrid.get()
	local middle = MapGrid.provinceAt(x, y) or a.locationId
	for _, pair in { { a.locationId, middle }, { middle, b.locationId }, { a.locationId, b.locationId } } do
		if MapGrid.blocked(grid, pair[1], pair[2]) then
			return false
		end
	end
	return true
end

-- The first moment of the day (0..1) at which two moving points are within `range`, if any.
local function firstWithin(a: Move, b: Move, range: number): number?
	local px, py = b.x0 - a.x0, b.y0 - a.y0
	local vx, vy = (b.x1 - a.x1) - px, (b.y1 - a.y1) - py
	local c = px * px + py * py - range * range
	if c <= 0 then
		return 0
	end
	local A = vx * vx + vy * vy
	local B = 2 * (px * vx + py * vy)
	local discriminant = B * B - 4 * A * c
	if A == 0 or discriminant < 0 then
		return nil
	end
	local t = (-B - math.sqrt(discriminant)) / (2 * A)
	return if t >= 0 and t <= 1 then t else nil
end

local function battleOf(state: GameTypes.CampaignState, armyId: string): (BattleState?, string?)
	for _, provinceId in TableUtil.sortedKeys(state.battles) do
		if state.battles[provinceId].armies[armyId] then
			return state.battles[provinceId], provinceId
		end
	end
	return nil, nil
end

local function onSide(battle: BattleState, army: ArmyState): boolean
	local realm = WarRules.realmOf(army.houseId)
	return realm == battle.attacker or realm == battle.defender
end

-- Puts two enemies that met into one battle. Returns false when neither can be placed.
local function engage(sim: SimContext, contact: Contact, standing: { [string]: boolean }): boolean
	local state = sim.state
	local a, b = contact.a, contact.b
	local realmA, realmB = WarRules.realmOf(a.houseId), WarRules.realmOf(b.houseId)
	local battle = battleOf(state, a.id) or battleOf(state, b.id)
	if battle then
		if not (onSide(battle, a) and onSide(battle, b)) then
			return false
		end
	else
		local provinceId = MapGrid.provinceAt(contact.x, contact.y) or a.locationId
		battle = state.battles[provinceId]
		if battle then
			if not (onSide(battle, a) and onSide(battle, b)) then
				return false -- another war is being fought here; these wait their turn
			end
		else
			-- The side holding the ground defends; else the one that was standing still.
			local holder = WarRules.controller(state.provinces[provinceId])
			local defender = if holder == realmA or holder == realmB then holder
				elseif standing[b.id] and not standing[a.id] then realmB
				else realmA
			local begun: BattleState = {
				attacker = if defender == realmA then realmB else realmA,
				defender = defender,
				startDay = CampaignState.todayNumber(state),
				attackerLost = 0,
				defenderLost = 0,
				x = math.floor(contact.x + 0.5),
				y = math.floor(contact.y + 0.5),
				armies = {},
			}
			state.battles[provinceId] = begun
			battle = begun
			SimContext.emitEvent(sim, "BattleBegan", "high", nil, {
				provinceId = provinceId,
				attackerHouseId = begun.attacker,
				defenderHouseId = begun.defender,
			})
		end
	end
	(battle :: BattleState).armies[a.id] = true
	;(battle :: BattleState).armies[b.id] = true
	sim.journal:markArmy(a.id)
	sim.journal:markArmy(b.id)
	sim.journal:markWar()
	return true
end

--[[
	The enemy armies that come within EngageDistance of each other today, marching or standing.
	Returns, for each army that must halt, the share of the day it marched before meeting its enemy.
]]
function War.meet(sim: SimContext, moves: { [string]: Move }, dayNumber: number): { [string]: number }
	local state = sim.state
	local halts: { [string]: number } = {}
	if next(state.wars) == nil then
		return halts
	end
	local range = sim.config.Military.EngageDistance
	local afoot: { ArmyState } = {}
	local standing: { [string]: boolean } = {}
	for _, armyId in TableUtil.sortedKeys(state.armies) do
		local army = state.armies[armyId]
		local move = moves[armyId]
		if not army.fleeing and MovementRules.activity(army, dayNumber) ~= "sail" then
			table.insert(afoot, army)
			standing[armyId] = move.x0 == move.x1 and move.y0 == move.y1
		end
	end
	local contacts: { Contact } = {}
	for i = 1, #afoot do
		local a = afoot[i]
		for j = i + 1, #afoot do
			local b = afoot[j]
			if not WarRules.atWar(state.wars, a.houseId, b.houseId) then
				continue
			end
			local ma, mb = moves[a.id], moves[b.id]
			local t = firstWithin(ma, mb, range)
			if t then
				local x = (ma.x0 + (ma.x1 - ma.x0) * t + mb.x0 + (mb.x1 - mb.x0) * t) / 2
				local y = (ma.y0 + (ma.y1 - ma.y0) * t + mb.y0 + (mb.y1 - mb.y0) * t) / 2
				if reachable(a, b, x, y) then
					table.insert(contacts, { t = t, a = a, b = b, x = x, y = y })
				end
			end
		end
	end
	table.sort(contacts, function(p: Contact, q: Contact): boolean
		if p.t ~= q.t then
			return p.t < q.t
		end
		return if p.a.id ~= q.a.id then p.a.id < q.a.id else p.b.id < q.b.id
	end)
	for _, contact in contacts do
		local wasA, wasB = battleOf(state, contact.a.id) ~= nil, battleOf(state, contact.b.id) ~= nil
		if engage(sim, contact, standing) then
			if not wasA then
				halts[contact.a.id] = math.min(halts[contact.a.id] or 1, contact.t)
			end
			if not wasB then
				halts[contact.b.id] = math.min(halts[contact.b.id] or 1, contact.t)
			end
		end
	end
	return halts
end

-- Battles ----------------------------------------------------------------------------------------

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

local function withoutMen(army: ArmyState, lost: number)
	local left = table.clone(army.units)
	for unitId, count in MilitaryRules.splitMen(lost, army.units) do
		local rest = left[unitId] - count
		left[unitId] = if rest > 0 then rest else nil
	end
	army.units = left
end

-- Where a broken army runs: the nearest castle with no enemy near, one of its realm's before a
-- neutral one, overland; failing that, by sea to a port of its realm. Returns the trip and the ships
-- it takes.
local function flight(sim: SimContext, army: ArmyState): (MovementRules.Plan?, number)
	local state = sim.state
	local config = sim.config.Military
	local realm = WarRules.realmOf(army.houseId)
	local world: MovementRules.World = {
		gates = MovementRules.hostileGates(state.provinces, state.wars, realm),
		cameFrom = army.cameFrom,
	}
	local near = (2 * config.EngageDistance) ^ 2
	local refuges: { string } = {}
	local own: { string } = {}
	for _, provinceId in Content.provinceIds do
		local holder = WarRules.controller(state.provinces[provinceId])
		local x, y = MovementRules.castle(provinceId)
		if WarRules.atWar(state.wars, realm, holder) or (x - army.x) ^ 2 + (y - army.y) ^ 2 <= near then
			continue
		end
		local safe = true
		for _, other in state.armies do
			if not other.fleeing and WarRules.atWar(state.wars, army.houseId, other.houseId) and (other.x - x) ^ 2 + (other.y - y) ^ 2 <= near then
				safe = false
			end
		end
		if safe then
			table.insert(refuges, provinceId)
			if holder == realm then
				table.insert(own, provinceId)
			end
		end
	end
	local days = MovementRules.daysTo(army.x, army.y, refuges, army.units, world, config)
	local best: string? = nil
	local bestDays, bestOwn = math.huge, false
	for _, provinceId in refuges do
		local d = days[provinceId]
		local ours = table.find(own, provinceId) ~= nil
		if d and ((ours and not bestOwn) or (ours == bestOwn and d < bestDays)) then
			best, bestDays, bestOwn = provinceId, d, ours
		end
	end
	if best then
		local x, y = MovementRules.castle(best)
		local plan = MovementRules.march(army.x, army.y, x, y, army.units, world, config)
		if plan then
			return plan, 0
		end
	end
-- By sea: an island never traps anyone; elsewhere the fleet must be able to carry them.
	local needed = MilitaryRules.shipsNeeded(MilitaryRules.troops(army.units), config)
	local short = Military.shipsTotal(sim, army.houseId) - Military.shipsInUse(sim, army.houseId) < needed
	if short and not MovementRules.onIsland(army.x, army.y) then
		return nil, 0
	end
	world.shortOfShips = short
	world.friendly = function(provinceId: string)
		return not WarRules.atWar(state.wars, realm, WarRules.controller(state.provinces[provinceId]))
	end
	local ports: { { id: string, distance: number } } = {}
	for _, provinceId in own do
		if MovementRules.isPort(provinceId) then
			local x, y = MovementRules.castle(provinceId)
			table.insert(ports, { id = provinceId, distance = (x - army.x) ^ 2 + (y - army.y) ^ 2 })
		end
	end
	table.sort(ports, function(p: { id: string, distance: number }, q: { id: string, distance: number })
		return if p.distance ~= q.distance then p.distance < q.distance else p.id < q.id
	end)
	for _, port in ports do
		local x, y = MovementRules.castle(port.id)
		local plan = MovementRules.voyage(army.x, army.y, x, y, army.units, world, config)
		if plan then
			return plan, if short then 0 else needed
		end
	end
	return nil, 0
end

local function rout(sim: SimContext, army: ArmyState, provinceId: string, dayNumber: number)
	withoutMen(army, math.ceil(MilitaryRules.troops(army.units) * sim.config.War.PursuitLoss - 1e-9))
	local plan, ships = nil, 0
	if MilitaryRules.troops(army.units) >= sim.config.Military.MinArmySize / 2 then
		plan, ships = flight(sim, army)
	end
	if not plan then
		destroy(sim, army, provinceId)
		return
	end
	commanderFate(sim, army, sim.config.War.CommanderSlainRouted, provinceId)
	army.trip = { points = plan.points, days = plan.days, kinds = plan.kinds, depart = dayNumber, fare = 0, ships = ships }
	army.fleeing = true
	army.gather = false
	sim.journal:markArmy(army.id)
	sim.journal:markHouse(army.houseId)
end

-- The armies still fighting on each side; those gone or running are struck off.
local function sidesOf(sim: SimContext, battle: BattleState): ({ ArmyState }, { ArmyState })
	local attackers, defenders = {}, {}
	for _, armyId in TableUtil.sortedKeys(battle.armies) do
		local army = sim.state.armies[armyId]
		local realm = army and WarRules.realmOf(army.houseId)
		if army and not army.fleeing and realm == battle.attacker then
			table.insert(attackers, army)
		elseif army and not army.fleeing and realm == battle.defender then
			table.insert(defenders, army)
		else
			battle.armies[armyId] = nil
		end
	end
	return attackers, defenders
end

local function endBattle(sim: SimContext, provinceId: string, battle: BattleState, winner: string?)
	local state = sim.state
	state.battles[provinceId] = nil
	local war = state.wars[WarRules.key(battle.attacker, battle.defender)]
	if winner and war and battle.attackerLost + battle.defenderLost >= sim.config.War.BattleScoreMinLosses then
		war.battleScore += if winner == war.attacker then sim.config.War.BattleScore else -sim.config.War.BattleScore
		war.battleScore = math.clamp(war.battleScore, -sim.config.War.MaxBattleScore, sim.config.War.MaxBattleScore)
	end
	for armyId in battle.armies do
		sim.journal:markArmy(armyId)
	end
	SimContext.emitEvent(sim, "BattleEnded", "high", nil, {
		provinceId = provinceId,
		attackerHouseId = battle.attacker,
		defenderHouseId = battle.defender,
		winnerHouseId = winner,
		attackerLost = battle.attackerLost,
		defenderLost = battle.defenderLost,
	})
end

-- One day of a battle.
local function fight(sim: SimContext, provinceId: string, battle: BattleState, sides: { { ArmyState } }, dayNumber: number)
	local state = sim.state
	local config = sim.config.Military
	local definition = Content.provinces[provinceId]
	local fighters = {}
	for index, armies in sides do
		local list = {}
		for _, army in armies do
			local commander = if army.commanderId then state.characters[army.commanderId] else nil
			local activity = MovementRules.activity(army, dayNumber)
			local landing = activity == "load" or activity == "unload"
				or (army.landedDay ~= nil and dayNumber - army.landedDay < config.LandedDays)
			table.insert(list, {
				units = army.units,
				morale = army.morale,
				supply = army.supply,
				martial = if commander then commander.skills.martial else nil,
				weakened = landing,
			})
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
			if MilitaryRules.troops(army.units) < config.MinArmySize / 2 then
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
			battle.armies[army.id] = nil
			left[index] -= 1
		end
		for _, army in broken[index] do
			rout(sim, army, provinceId, dayNumber)
			battle.armies[army.id] = nil
			left[index] -= 1
		end
	end
	if left[1] == 0 or left[2] == 0 then
		endBattle(sim, provinceId, battle, if left[1] > 0 then battle.attacker elseif left[2] > 0 then battle.defender else nil)
	end
end

local function battles(sim: SimContext, dayNumber: number)
	local state = sim.state
	for _, provinceId in Content.provinceIds do
		local battle = state.battles[provinceId]
		if not battle then
			continue
		end
		local attackers, defenders = sidesOf(sim, battle)
		if #attackers == 0 or #defenders == 0 then
			-- One side melted away between the days.
			endBattle(sim, provinceId, battle, if #attackers > 0 then battle.attacker elseif #defenders > 0 then battle.defender else nil)
		else
			fight(sim, provinceId, battle, { attackers, defenders }, dayNumber)
		end
		sim.journal:markWar()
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

-- The armies standing before a province's castle, by realm.
local function atCastle(sim: SimContext, provinceId: string): { [string]: { ArmyState } }
	local state = sim.state
	local x, y = MovementRules.castle(provinceId)
	local range = sim.config.Military.CastleRange ^ 2
	local out: { [string]: { ArmyState } } = {}
	for _, armyId in TableUtil.sortedKeys(state.armies) do
		local army = state.armies[armyId]
		if not army.trip and not army.fleeing and (army.x - x) ^ 2 + (army.y - y) ^ 2 <= range and not WarRules.inBattle(state.battles, armyId) then
			local realm = WarRules.realmOf(army.houseId)
			out[realm] = out[realm] or {}
			table.insert(out[realm], army)
		end
	end
	return out
end

local function sieges(sim: SimContext)
	local state = sim.state
	for _, provinceId in Content.provinceIds do
		if state.battles[provinceId] then
			continue -- a siege waits while armies fight here
		end
		local province = state.provinces[provinceId]
		local holder = WarRules.controller(province)
		local besieger: string? = nil
		local armies = atCastle(sim, provinceId)
		if not armies[holder] then
			for _, realm in TableUtil.sortedKeys(armies) do
				if WarRules.atWar(state.wars, realm, holder) then
					besieger = realm
					break
				end
			end
		end

		local siege = state.sieges[provinceId]
		if not besieger then
			if siege then
				state.sieges[provinceId] = nil
				sim.journal:markWar()
			end
			continue
		end
		local present = armies[besieger]
		local men, engines = 0, 0
		for _, army in present do
			for unitId, count in army.units do
				men += count
				if Content.units[unitId].siege > 0 then
					engines += count
				end
			end
		end
		if not siege or siege.realmId ~= besieger then
			siege = { realmId = besieger, progress = 0 }
			state.sieges[provinceId] = siege
		end
		local gained = BattleRules.siegeDay(men, engines, province.garrisonTroops, Content.provinces[provinceId].holding.kind, sim.config)
		siege.progress = math.min(1000, siege.progress + gained)
		sim.journal:markWar()
		if siege.progress >= 1000 then
			state.sieges[provinceId] = nil
			fall(sim, provinceId, besieger, present)
		end
	end
end

function War.processDay(sim: SimContext, dayNumber: number)
	local state = sim.state
	if next(state.wars) == nil and next(state.battles) == nil and next(state.sieges) == nil then
		return
	end
	battles(sim, dayNumber)
	sieges(sim)
end

return War
