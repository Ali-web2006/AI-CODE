--!strict
--[[
	Military — authoritative military operations on campaign state.

	Formulas live in Shared/Rules/MilitaryRules and MovementRules; this module applies them:
	  * check*/apply* pairs for the army commands (raise, call all levies, march, sail, stop,
	    split, merge, disband), shared by players and the AI. A check is pure and never throws; an
	    apply re-checks, computes first, mutates last, marks the journal, emits its event and
	    returns (true, data) or (false, check).
	  * processDay, after Movement: every army accrues a day of upkeep; every SupplyTickDays days
	    supply, morale and starvation attrition are applied.
	  * processMonth, after Economy and before Diplomacy and the AI: levy and garrison pools refill.

	Movement: an army stands at (x, y). An order gives it a trip, planned over the map grid; the
	Movement system moves it a day at a time and clients interpolate from the trip. A voyage needs
	free ships for its men until it has sailed, and a fare; an army on an island is never held there
	for want of either.

	Army changes that can alter the house view (troop totals, upkeep, ships in use) also mark the
	owning house; a supply tick that changes only supply, morale or the starving flag marks the
	army alone, so house panels do not redraw every few days.

	Gold is never touched here except the fare of a voyage (debt has its own effect: see
	processMonth). Each day every army adds its monthly upkeep to house.armyUpkeepAccrued; Economy
	charges the accrued sum pro rata in the monthly ledger, so an army pays for exactly the days it
	was in the field. Disbanding refunds nothing.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CharacterRules = require(ReplicatedStorage.Shared.Rules.CharacterRules)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local EconomyRules = require(ReplicatedStorage.Shared.Rules.EconomyRules)
local EventText = require(ReplicatedStorage.Shared.Text.EventText)
local GameTypes = require(ReplicatedStorage.Shared.Types.GameTypes)
local MapGrid = require(ReplicatedStorage.Shared.Rules.MapGrid)
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local TableUtil = require(ReplicatedStorage.Shared.Util.TableUtil)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)
local CampaignState = require(script.Parent.CampaignState)
local SimContext = require(script.Parent.SimContext)

type SimContext = SimContext.SimContext
type ArmyState = GameTypes.ArmyState
type ProvinceState = GameTypes.ProvinceState

local Codes = Protocol.ResultCodes

-- Rounding up whole men or supply points must not turn 864.0000000000001 into 865.
local CEIL_EPSILON = 1e-9

-- One army raised by a call to arms, and its march to the rally province.
export type RaisePlanEntry = {
	provinceId: string,
	-- The march to the rally province; nil for the rally itself.
	march: MovementRules.Plan?,
}

export type MilitaryCheck = {
	ok: boolean,
	code: string,
	message: string,
	-- RaiseArmy and RaiseAllLevies: men raised. SplitArmy: men split off.
	troops: number?,
	-- March and sail: the trip, its days, and a voyage's fare and ships.
	trip: MovementRules.Plan?,
	days: number?,
	fare: number?,
	ships: number?,
	-- RaiseAllLevies: the provinces that raise an army, rally province first.
	plan: { RaisePlanEntry }?,
}

local Military = {}

local function reject(code: string, message: string): MilitaryCheck
	return { ok = false, code = code, message = message }
end

local function ceilWhole(value: number): number
	return math.ceil(value - CEIL_EPSILON)
end

local function men(count: number): string
	return EventText.troops(count)
end

-- The house controls the ground: its own unoccupied land, or land its realm occupies. Armies
-- resupply there.
local function controls(province: ProvinceState, houseId: string): boolean
	if province.occupierHouseId ~= nil then
		return WarRules.realmOf(province.occupierHouseId) == WarRules.realmOf(houseId)
	end
	return province.ownerHouseId == houseId
end

-- Army status ----------------------------------------------------------------------------------

-- No orders: standing.
function Military.isIdle(army: ArmyState): boolean
	return army.trip == nil
end

-- In a battle, or face to face with an enemy that is about to fight it.
function Military.engaged(sim: SimContext, army: ArmyState): boolean
	return WarRules.inBattle(sim.state.battles, army.id)
		or WarRules.confronted(sim.state.armies, sim.state.wars, army, sim.config.Military.EngageDistance)
end

-- Ships --------------------------------------------------------------------------------------

-- The house's fleet: ships of every province it holds.
function Military.shipsTotal(sim: SimContext, houseId: string): number
	local total = 0
	for _, province in CampaignState.ownedProvinces(sim.state, houseId) do
		if MilitaryRules.holds(province, houseId) then
			total += MilitaryRules.ships(province.id, province.development)
		end
	end
	return total
end

-- Whether a voyage's ships are still busy: it has not finished sailing.
local function atTheOars(army: ArmyState, today: number): boolean
	local trip = army.trip
	return trip ~= nil and today - trip.depart < MovementRules.sailedBy(trip)
end

-- Ships carrying (or waiting to carry) the house's armies.
function Military.shipsInUse(sim: SimContext, houseId: string, excludeArmyId: string?): number
	local total = 0
	local today = CampaignState.todayNumber(sim.state)
	for _, army in CampaignState.armiesOf(sim.state, houseId) do
		if army.id ~= excludeArmyId and atTheOars(army, today) then
			total += (army.trip :: GameTypes.Trip).ships
		end
	end
	return total
end

-- Commanders -----------------------------------------------------------------------------------

-- Characters already commanding an army (optionally ignoring one army).
local function commandersInUse(state: GameTypes.CampaignState, excludeArmyId: string?): { [string]: boolean }
	local taken = {}
	for armyId, army in state.armies do
		if armyId ~= excludeArmyId and army.commanderId ~= nil then
			taken[army.commanderId] = true
		end
	end
	return taken
end

-- a ranks above b as a commander: higher martial, then the ruler, then the smaller id.
local function outranks(a: GameTypes.CharacterState, b: GameTypes.CharacterState, rulerId: string?): boolean
	if a.skills.martial ~= b.skills.martial then
		return a.skills.martial > b.skills.martial
	end
	if (a.id == rulerId) ~= (b.id == rulerId) then
		return a.id == rulerId
	end
	return a.id < b.id
end

local function pickCommander(sim: SimContext, houseId: string, taken: { [string]: boolean }): string?
	local state = sim.state
	local house = state.houses[houseId]
	local rulerId = if house then house.rulerId else nil
	local best: GameTypes.CharacterState? = nil
	for _, characterId in TableUtil.sortedKeys(state.characters) do
		local character = state.characters[characterId]
		if character.alive
			and character.houseId == houseId
			and not taken[characterId]
			-- CharacterLike declares `bastard` optional; CharacterState always has it.
			and CharacterRules.age(character :: any, state.clock.date) >= sim.config.Military.MinCommanderAge
		then
			if best == nil or outranks(character, best, rulerId) then
				best = character
			end
		end
	end
	return if best then best.id else nil
end

--[[
	The best available commander of a house: an adult (MinCommanderAge) living member who does not
	already command an army (the army `excludeArmyId` does not count); highest martial first, ties
	to the ruler, then by character id. nil when nobody is available: the army is leaderless.
]]
function Military.bestCommander(sim: SimContext, houseId: string, excludeArmyId: string?): string?
	return pickCommander(sim, houseId, commandersInUse(sim.state, excludeArmyId))
end

-- Helpers --------------------------------------------------------------------------------------

local function houseCheck(sim: SimContext, houseId: string): MilitaryCheck?
	local house = sim.state.houses[houseId]
	if not house or house.extinct then
		return reject(Codes.NotAuthorized, "Your house no longer exists.")
	end
	return nil
end

-- An army face to face with an enemy may only stand and fight.
local function engagedCheck(sim: SimContext, army: ArmyState): MilitaryCheck?
	if Military.engaged(sim, army) then
		return reject(Codes.InvalidTarget, `The {MilitaryRules.armyName(army)} is locked in battle.`)
	end
	return nil
end

-- The army, when it exists and belongs to the house; otherwise the rejection.
local function ownArmy(sim: SimContext, houseId: string, armyId: string): (ArmyState?, MilitaryCheck?)
	local army = sim.state.armies[armyId]
	if not army then
		return nil, reject(Codes.NotFound, "That army does not exist.")
	end
	if army.houseId ~= houseId then
		return nil, reject(Codes.NotOwner, `The {MilitaryRules.armyName(army)} does not answer to your house.`)
	end
	return army, nil
end

local function newArmy(sim: SimContext, armyId: string, houseId: string, provinceId: string, troops: number, commanderId: string?): ArmyState
	local config = sim.config.Military
	local units = MilitaryRules.splitMen(troops, MilitaryRules.composition(houseId))
	local x, y = MovementRules.castle(provinceId)
	return {
		id = armyId,
		houseId = houseId,
		originId = provinceId,
		commanderId = commanderId,
		locationId = provinceId,
		x = x,
		y = y,
		cameFrom = nil,
		trip = nil,
		fleeing = false,
		landedDay = nil,
		units = units,
		morale = MilitaryRules.moraleStart(units, config),
		supply = config.SupplyMax,
		gather = false,
		starving = false,
	}
end

local function markArmy(sim: SimContext, army: ArmyState)
	sim.journal:markArmy(army.id)
	sim.journal:markHouse(army.houseId)
end

Military.markArmy = markArmy

local function removeArmy(sim: SimContext, army: ArmyState)
	sim.state.armies[army.id] = nil
	sim.journal:markArmyRemoved(army.id)
	sim.journal:markHouse(army.houseId)
end

-- The unit map left after `lost` men, taken from the units by head count.
local function withoutMen(units: { [string]: number }, lost: number): { [string]: number }
	local left = table.clone(units)
	for unitId, count in MilitaryRules.splitMen(lost, units) do
		local rest = left[unitId] - count
		left[unitId] = if rest > 0 then rest else nil
	end
	return left
end

-- Removes an army too small to hold together (below half of MinArmySize). Returns true if it did.
local function breakUp(sim: SimContext, army: ArmyState, groundId: string): boolean
	local remaining = MilitaryRules.troops(army.units)
	if remaining >= sim.config.Military.MinArmySize / 2 then
		return false
	end
	removeArmy(sim, army)
	SimContext.emitEvent(sim, "ArmyDesertion", "high", { army.houseId }, {
		houseId = army.houseId,
		armyId = army.id,
		originId = army.originId,
		provinceId = groundId,
		troops = remaining,
	})
	return true
end

-- A house that cannot pay may not call men to arms.
local function debtCheck(sim: SimContext, houseId: string): MilitaryCheck?
	if sim.state.houses[houseId].treasury < 0 then
		return reject(Codes.InsufficientFunds, EventText.debtBlocksRaising)
	end
	return nil
end

--[[
	Joins `army` into `target` (both idle, same house, standing together): units are summed, morale and
	supply become head-count-weighted averages, and the target keeps its commander unless the
	joining one has higher martial. `army` is removed. Returns the merged head count.
]]
local function mergeInto(sim: SimContext, army: ArmyState, target: ArmyState): number
	local state = sim.state
	local joining = MilitaryRules.troops(army.units)
	local staying = MilitaryRules.troops(target.units)
	local total = joining + staying
	local units = table.clone(target.units)
	for unitId, count in army.units do
		units[unitId] = (units[unitId] or 0) + count
	end
	local morale = math.floor((army.morale * joining + target.morale * staying) / total + 0.5)
	local supply = math.floor((army.supply * joining + target.supply * staying) / total + 0.5)
	local commanderId = target.commanderId
	local joiningCommander = if army.commanderId then state.characters[army.commanderId] else nil
	local targetCommander = if target.commanderId then state.characters[target.commanderId] else nil
	if joiningCommander and (targetCommander == nil or joiningCommander.skills.martial > targetCommander.skills.martial) then
		commanderId = joiningCommander.id
	end

	target.units = units
	target.morale = morale
	target.supply = supply
	target.starving = supply == 0
	target.commanderId = commanderId
	removeArmy(sim, army)
	markArmy(sim, target)
	SimContext.emitEvent(sim, "ArmiesMerged", "low", { target.houseId }, {
		houseId = target.houseId,
		armyId = target.id,
		mergedId = army.id,
		originId = target.originId,
		troops = total,
	})
	return total
end

-- Raise an army ----------------------------------------------------------------------------------

function Military.checkRaiseArmy(sim: SimContext, houseId: string, provinceId: string): MilitaryCheck
	local problem = houseCheck(sim, houseId)
	if problem then
		return problem
	end
	local state = sim.state
	local province = state.provinces[provinceId]
	local definition = Content.provinces[provinceId]
	if not province or not definition then
		return reject(Codes.NotFound, "That province does not exist.")
	end
	if province.ownerHouseId ~= houseId then
		return reject(Codes.NotOwner, `{definition.name} does not belong to your house.`)
	end
	if not MilitaryRules.holds(province, houseId) then
		return reject(Codes.NotOwner, `{definition.name} is occupied; its levies cannot be raised.`)
	end
	if state.sieges[provinceId] then
		return reject(Codes.InvalidTarget, `{definition.name} is under siege; its levies cannot get out.`)
	end
	local debt = debtCheck(sim, houseId)
	if debt then
		return debt
	end
	local config = sim.config.Military
	if province.levies < config.MinArmySize then
		return reject(
			Codes.NotEnoughTroops,
			`{definition.name} has {men(province.levies)} levies; at least {men(config.MinArmySize)} are needed to raise an army.`
		)
	end
	if #CampaignState.armiesOf(state, houseId) >= config.MaxArmiesPerHouse then
		return reject(Codes.LimitReached, `Your house already fields {config.MaxArmiesPerHouse} armies, the most it can keep.`)
	end
	return { ok = true, code = Codes.Ok, message = "", troops = province.levies }
end

-- Raises every available levy of a province into a new army led by the best free commander.
function Military.applyRaiseArmy(sim: SimContext, houseId: string, provinceId: string): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkRaiseArmy(sim, houseId, provinceId)
	if not check.ok then
		return false, check
	end
	local state = sim.state
	local troops = check.troops :: number
	local army = newArmy(sim, `army_{state.nextArmySerial}`, houseId, provinceId, troops, Military.bestCommander(sim, houseId))

	state.provinces[provinceId].levies = 0
	state.nextArmySerial += 1
	state.armies[army.id] = army

	sim.journal:markProvince(provinceId)
	markArmy(sim, army)
	SimContext.emitEvent(sim, "ArmyRaised", "normal", { houseId }, {
		houseId = houseId,
		armyId = army.id,
		provinceId = provinceId,
		troops = troops,
	})
	return true, {
		armyId = army.id,
		provinceId = provinceId,
		troops = troops,
		commanderId = army.commanderId,
	}
end

-- Call all levies --------------------------------------------------------------------------------

function Military.checkRaiseAllLevies(sim: SimContext, houseId: string, rallyProvinceId: string): MilitaryCheck
	local problem = houseCheck(sim, houseId)
	if problem then
		return problem
	end
	local state = sim.state
	local rally = state.provinces[rallyProvinceId]
	local definition = Content.provinces[rallyProvinceId]
	if not rally or not definition then
		return reject(Codes.NotFound, "That province does not exist.")
	end
	if rally.ownerHouseId ~= houseId then
		return reject(Codes.NotOwner, `{definition.name} does not belong to your house.`)
	end
	if not MilitaryRules.holds(rally, houseId) then
		return reject(Codes.NotOwner, `{definition.name} is occupied; your levies cannot gather there.`)
	end

	local debt = debtCheck(sim, houseId)
	if debt then
		return debt
	end

	local config = sim.config.Military
	local rallyX, rallyY = MovementRules.castle(rallyProvinceId)
	local world: MovementRules.World = { gates = MovementRules.hostileGates(state.provinces, state.wars, WarRules.realmOf(houseId)) }
	-- The rally province raises first, so its army receives the best commander.
	local order = { rallyProvinceId }
	for _, province in CampaignState.ownedProvinces(state, houseId) do
		if province.id ~= rallyProvinceId then
			table.insert(order, province.id)
		end
	end

	local plan: { RaisePlanEntry } = {}
	local troops = 0
	local anyLevies = false
	for _, provinceId in order do
		local province = state.provinces[provinceId]
		if MilitaryRules.holds(province, houseId) and not state.sieges[provinceId] and province.levies >= config.MinArmySize then
			anyLevies = true
			local march: MovementRules.Plan? = nil
			if provinceId ~= rallyProvinceId then
				-- Overland only: nobody is put aboard ships without an order to sail.
				local x, y = MovementRules.castle(provinceId)
				local units = MilitaryRules.splitMen(province.levies, MilitaryRules.composition(houseId))
				march = MovementRules.march(x, y, rallyX, rallyY, units, world, config)
			end
			if march or provinceId == rallyProvinceId then
				table.insert(plan, { provinceId = provinceId, march = march })
				troops += province.levies
			end
		end
	end
	if not anyLevies then
		return reject(Codes.NotEnoughTroops, `No province of your house has the {men(config.MinArmySize)} levies needed to raise an army.`)
	end
	if #plan == 0 then
		return reject(Codes.NotEnoughTroops, `None of your levies can reach {definition.name}.`)
	end
	local fielded = #CampaignState.armiesOf(state, houseId)
	if fielded + #plan > config.MaxArmiesPerHouse then
		return reject(
			Codes.LimitReached,
			`Calling every levy would raise {#plan} armies; your house can keep {config.MaxArmiesPerHouse} and already fields {fielded}.`
		)
	end
	return { ok = true, code = Codes.Ok, message = "", troops = troops, plan = plan }
end

--[[
	Raises an army in every held province with enough levies that can reach the rally province.
	The armies raised elsewhere march to the rally with `gather` set and merge on arrival.
]]
function Military.applyRaiseAllLevies(sim: SimContext, houseId: string, rallyProvinceId: string): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkRaiseAllLevies(sim, houseId, rallyProvinceId)
	if not check.ok then
		return false, check
	end
	local state = sim.state
	local plan = check.plan :: { RaisePlanEntry }
	local taken = commandersInUse(state, nil)
	local armies: { ArmyState } = {}
	local armyIds: { string } = {}
	for index, entry in plan do
		local commanderId = pickCommander(sim, houseId, taken)
		if commanderId then
			taken[commanderId] = true
		end
		local levies = state.provinces[entry.provinceId].levies
		local army = newArmy(sim, `army_{state.nextArmySerial + index - 1}`, houseId, entry.provinceId, levies, commanderId)
		local march = entry.march
		if march then
			army.trip = { points = march.points, days = march.days, kinds = march.kinds, depart = CampaignState.todayNumber(state), fare = 0, ships = 0 }
		end
		army.gather = march ~= nil
		table.insert(armies, army)
		table.insert(armyIds, army.id)
	end

	state.nextArmySerial += #armies
	for _, army in armies do
		state.provinces[army.originId].levies = 0
		state.armies[army.id] = army
		sim.journal:markProvince(army.originId)
		markArmy(sim, army)
	end
	local troops = check.troops :: number
	SimContext.emitEvent(sim, "LeviesCalled", "normal", { houseId }, {
		houseId = houseId,
		provinceId = rallyProvinceId,
		armies = #armies,
		troops = troops,
	})
	return true, {
		provinceId = rallyProvinceId,
		armies = #armies,
		troops = troops,
		armyIds = armyIds,
	}
end

-- March, sail and stop ---------------------------------------------------------------------------

-- What a plan of march or voyage is judged against for this army.
local function worldOf(sim: SimContext, army: ArmyState): MovementRules.World
	local state = sim.state
	return {
		gates = MovementRules.hostileGates(state.provinces, state.wars, WarRules.realmOf(army.houseId)),
		cameFrom = army.cameFrom,
	}
end

-- The checks every new order shares: a free army, on land, sent to land somewhere else.
local function orderCheck(sim: SimContext, houseId: string, armyId: string, x: number, y: number): (ArmyState?, MilitaryCheck?)
	local problem = houseCheck(sim, houseId)
	if problem then
		return nil, problem
	end
	local army, armyProblem = ownArmy(sim, houseId, armyId)
	if not army then
		return nil, armyProblem
	end
	local locked = engagedCheck(sim, army)
	if locked then
		return nil, locked
	end
	local name = MilitaryRules.armyName(army)
	if army.fleeing then
		return nil, reject(Codes.InvalidTarget, `The {name} is broken and running; it takes no orders until it rallies.`)
	end
	local activity = MovementRules.activity(army, CampaignState.todayNumber(sim.state))
	if activity == "sail" or activity == "unload" then
		return nil, reject(Codes.InvalidTarget, `The {name} is at sea; order it once it is ashore.`)
	end
	if not MovementRules.onLand(x, y) then
		return nil, reject(Codes.InvalidTarget, "Armies are sent to places on land.")
	end
	local toX, toY = army.x, army.y
	if army.trip then
		toX, toY = MovementRules.destination(army.trip)
	end
	if (toX - x) ^ 2 + (toY - y) ^ 2 < 3 ^ 2 then
		local verb = if army.trip then "on its way there" else "there"
		return nil, reject(Codes.InvalidTarget, `The {name} is already {verb}.`)
	end
	return army, nil
end

-- "Riverrun" for its castle, else "the field near Riverrun".
local function placeName(x: number, y: number): string
	local provinceId = MapGrid.provinceAt(x, y) :: string
	local cx, cy = MovementRules.castle(provinceId)
	local name = Content.provinces[provinceId].name
	return if (cx - x) ^ 2 + (cy - y) ^ 2 < 14 ^ 2 then name else `the field in {name}`
end

function Military.checkMarch(sim: SimContext, houseId: string, armyId: string, x: number, y: number): MilitaryCheck
	local army, problem = orderCheck(sim, houseId, armyId, x, y)
	if not army then
		return problem :: MilitaryCheck
	end
	local config = sim.config.Military
	local world = worldOf(sim, army)
	local plan = MovementRules.march(army.x, army.y, x, y, army.units, world, config)
	if not plan then
		local name = MilitaryRules.armyName(army)
		local gate = MovementRules.blockingGate(army.x, army.y, x, y, army.units, world, config)
		if gate then
			return reject(Codes.NoPath, `{Content.provinces[gate].name} stands in the way: take it first.`)
		end
		return reject(Codes.NoPath, `The {name} has no way overland to {placeName(x, y)}: it can only go by sea.`)
	end
	return { ok = true, code = Codes.Ok, message = "", trip = plan, days = plan.days[#plan.days] }
end

function Military.checkSail(sim: SimContext, houseId: string, armyId: string, x: number, y: number): MilitaryCheck
	local army, problem = orderCheck(sim, houseId, armyId, x, y)
	if not army then
		return problem :: MilitaryCheck
	end
	local config = sim.config.Military
	local state = sim.state
	local name = MilitaryRules.armyName(army)
	local troops = MilitaryRules.troops(army.units)
	local needed = MilitaryRules.shipsNeeded(troops, config)
	local free = Military.shipsTotal(sim, houseId) - Military.shipsInUse(sim, houseId, armyId)
	local island = MovementRules.onIsland(army.x, army.y)
	local short = free < needed
	if short and not island then
		return reject(Codes.NotEnoughShips, `The {name} needs {needed} ships and your house has {math.max(0, free)} free.`)
	end
	local fare = EconomyRules.roundGold(troops / 1000 * config.FarePerThousand)
	if state.houses[houseId].treasury < fare and not island then
		return reject(Codes.InsufficientFunds, `Carrying the {name} costs {fare} gold.`)
	end
	local world = worldOf(sim, army)
	world.shortOfShips = short
	local realm = WarRules.realmOf(houseId)
	world.friendly = function(provinceId: string)
		return not WarRules.atWar(state.wars, realm, WarRules.controller(state.provinces[provinceId]))
	end
	local plan = MovementRules.voyage(army.x, army.y, x, y, army.units, world, config)
	if not plan then
		return reject(Codes.NoPath, `The {name} finds no voyage to {placeName(x, y)}.`)
	end
	return {
		ok = true,
		code = Codes.Ok,
		message = "",
		trip = plan,
		days = plan.days[#plan.days],
		fare = fare,
		ships = if short then 0 else needed,
	}
end

-- A voyage called off before it sailed gives its fare back.
local function refund(sim: SimContext, army: ArmyState)
	local trip = army.trip
	if not trip or trip.fare <= 0 then
		return
	end
	local elapsed = CampaignState.todayNumber(sim.state) - trip.depart
	for segment, kind in trip.kinds do
		if kind == "sail" then
			if elapsed <= trip.days[segment] then
				local house = sim.state.houses[army.houseId]
				house.treasury = EconomyRules.roundGold(house.treasury + trip.fare)
				trip.fare = 0
			end
			return
		end
	end
end

local function depart(sim: SimContext, army: ArmyState, check: MilitaryCheck)
	local plan = check.trip :: MovementRules.Plan
	refund(sim, army)
	local house = sim.state.houses[army.houseId]
	house.treasury = EconomyRules.roundGold(house.treasury - (check.fare or 0))
	army.trip = {
		points = plan.points,
		days = plan.days,
		kinds = plan.kinds,
		depart = CampaignState.todayNumber(sim.state),
		fare = check.fare or 0,
		ships = check.ships or 0,
	}
	army.gather = false
	markArmy(sim, army)
end

local function ordered(sim: SimContext, army: ArmyState, check: MilitaryCheck, x: number, y: number): { [string]: any }
	depart(sim, army, check)
	return {
		armyId = army.id,
		originId = army.originId,
		provinceId = MapGrid.provinceAt(x, y),
		destination = placeName(x, y),
		days = math.ceil((check.days :: number) - 1e-9),
		fare = check.fare,
		ships = check.ships,
	}
end

function Military.applyMarch(sim: SimContext, houseId: string, armyId: string, x: number, y: number): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkMarch(sim, houseId, armyId, x, y)
	if not check.ok then
		return false, check
	end
	return true, ordered(sim, sim.state.armies[armyId], check, x, y)
end

function Military.applySail(sim: SimContext, houseId: string, armyId: string, x: number, y: number): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkSail(sim, houseId, armyId, x, y)
	if not check.ok then
		return false, check
	end
	return true, ordered(sim, sim.state.armies[armyId], check, x, y)
end

function Military.checkStopArmy(sim: SimContext, houseId: string, armyId: string): MilitaryCheck
	local problem = houseCheck(sim, houseId)
	if problem then
		return problem
	end
	local army, armyProblem = ownArmy(sim, houseId, armyId)
	if not army then
		return armyProblem :: MilitaryCheck
	end
	if Military.isIdle(army) then
		return reject(Codes.InvalidTarget, `The {MilitaryRules.armyName(army)} has no orders to cancel.`)
	end
	if army.fleeing then
		return reject(Codes.InvalidTarget, `The {MilitaryRules.armyName(army)} is broken and running; it takes no orders until it rallies.`)
	end
	return { ok = true, code = Codes.Ok, message = "" }
end

-- Cancels an army's orders where it stands; a fleet already at sea lands first.
function Military.applyStopArmy(sim: SimContext, houseId: string, armyId: string): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkStopArmy(sim, houseId, armyId)
	if not check.ok then
		return false, check
	end
	local army = sim.state.armies[armyId]
	local trip = army.trip :: GameTypes.Trip
	local activity = MovementRules.activity(army, CampaignState.todayNumber(sim.state))
	local provinceId = army.locationId
	if activity == "sail" or activity == "unload" then
		local last = table.find(trip.kinds, "unload") :: number
		for segment = #trip.kinds, last + 1, -1 do
			trip.kinds[segment] = nil
			trip.days[segment + 1] = nil
			trip.points[2 * segment + 2] = nil
			trip.points[2 * segment + 1] = nil
		end
		provinceId = MapGrid.provinceAt(trip.points[#trip.points - 1], trip.points[#trip.points]) or provinceId
	else
		refund(sim, army)
		army.trip = nil
	end
	army.gather = false
	markArmy(sim, army)
	return true, {
		armyId = armyId,
		originId = army.originId,
		provinceId = provinceId,
		landing = army.trip ~= nil,
	}
end

-- Split and merge --------------------------------------------------------------------------------

function Military.checkSplitArmy(sim: SimContext, houseId: string, armyId: string): MilitaryCheck
	local problem = houseCheck(sim, houseId)
	if problem then
		return problem
	end
	local army, armyProblem = ownArmy(sim, houseId, armyId)
	if not army then
		return armyProblem :: MilitaryCheck
	end
	local locked = engagedCheck(sim, army)
	if locked then
		return locked
	end
	local name = MilitaryRules.armyName(army)
	if not Military.isIdle(army) then
		return reject(Codes.InvalidTarget, `The {name} cannot divide while it has orders to march.`)
	end
	local config = sim.config.Military
	local troops = MilitaryRules.troops(army.units)
	local _, split = MilitaryRules.halve(army.units)
	local splitTroops = MilitaryRules.troops(split)
	if troops < 2 * config.MinArmySize or splitTroops < config.MinArmySize then
		return reject(
			Codes.NotEnoughTroops,
			`The {name} has {men(troops)} men; each half must have at least {men(config.MinArmySize)}.`
		)
	end
	if #CampaignState.armiesOf(sim.state, houseId) >= config.MaxArmiesPerHouse then
		return reject(Codes.LimitReached, `Your house already fields {config.MaxArmiesPerHouse} armies, the most it can keep.`)
	end
	return { ok = true, code = Codes.Ok, message = "", troops = splitTroops }
end

-- Halves every unit of an idle army; the new half gets the next best free commander.
function Military.applySplitArmy(sim: SimContext, houseId: string, armyId: string): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkSplitArmy(sim, houseId, armyId)
	if not check.ok then
		return false, check
	end
	local state = sim.state
	local army = state.armies[armyId]
	local keep, split = MilitaryRules.halve(army.units)
	local half: ArmyState = {
		id = `army_{state.nextArmySerial}`,
		houseId = houseId,
		originId = army.originId,
		commanderId = Military.bestCommander(sim, houseId),
		locationId = army.locationId,
		x = army.x,
		y = army.y,
		cameFrom = army.cameFrom,
		trip = nil,
		fleeing = false,
		landedDay = army.landedDay,
		units = split,
		morale = army.morale,
		supply = army.supply,
		gather = false,
		starving = army.starving,
	}

	army.units = keep
	state.nextArmySerial += 1
	state.armies[half.id] = half
	markArmy(sim, army)
	markArmy(sim, half)
	local troops = check.troops :: number
	SimContext.emitEvent(sim, "ArmySplit", "low", { houseId }, {
		houseId = houseId,
		armyId = armyId,
		newArmyId = half.id,
		originId = army.originId,
		troops = troops,
	})
	return true, {
		armyId = armyId,
		newArmyId = half.id,
		originId = army.originId,
		troops = troops,
		kept = MilitaryRules.troops(keep),
	}
end

function Military.checkMergeArmies(sim: SimContext, houseId: string, armyId: string, intoArmyId: string): MilitaryCheck
	local problem = houseCheck(sim, houseId)
	if problem then
		return problem
	end
	local army, armyProblem = ownArmy(sim, houseId, armyId)
	if not army then
		return armyProblem :: MilitaryCheck
	end
	local target, targetProblem = ownArmy(sim, houseId, intoArmyId)
	if not target then
		return targetProblem :: MilitaryCheck
	end
	if army.id == target.id then
		return reject(Codes.InvalidTarget, "An army cannot merge with itself.")
	end
	local locked = engagedCheck(sim, army)
	if locked then
		return locked
	end
	if not Military.isIdle(army) or not Military.isIdle(target) then
		return reject(Codes.InvalidTarget, "Only armies without marching orders can merge.")
	end
	local range = sim.config.Military.MergeRange
	if (army.x - target.x) ^ 2 + (army.y - target.y) ^ 2 > range * range then
		return reject(Codes.InvalidTarget, "Armies can only merge when they stand together.")
	end
	return { ok = true, code = Codes.Ok, message = "" }
end

-- Joins `armyId` into `intoArmyId`; `armyId` ceases to exist.
function Military.applyMergeArmies(
	sim: SimContext,
	houseId: string,
	armyId: string,
	intoArmyId: string
): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkMergeArmies(sim, houseId, armyId, intoArmyId)
	if not check.ok then
		return false, check
	end
	local target = sim.state.armies[intoArmyId]
	local troops = mergeInto(sim, sim.state.armies[armyId], target)
	return true, {
		armyId = intoArmyId,
		mergedId = armyId,
		originId = target.originId,
		troops = troops,
	}
end

-- Disband ----------------------------------------------------------------------------------------

function Military.checkDisbandArmy(sim: SimContext, houseId: string, armyId: string): MilitaryCheck
	local problem = houseCheck(sim, houseId)
	if problem then
		return problem
	end
	local army, armyProblem = ownArmy(sim, houseId, armyId)
	if not army then
		return armyProblem :: MilitaryCheck
	end
	local locked = engagedCheck(sim, army)
	if locked then
		return locked
	end
	return { ok = true, code = Codes.Ok, message = "" }
end

--[[
	Sends an army home. Men return to the levies at once only to the province the army stands in,
	if the house holds it, up to that pool's maximum: they do not cross the
	realm in an instant. The rest are not lost for good, since they no longer count as under arms and
	the monthly refill brings them back. No gold is refunded.
]]
function Military.applyDisbandArmy(sim: SimContext, houseId: string, armyId: string): (boolean, MilitaryCheck | { [string]: any })
	local check = Military.checkDisbandArmy(sim, houseId, armyId)
	if not check.ok then
		return false, check
	end
	local state = sim.state
	local army = state.armies[armyId]
	local troops = MilitaryRules.troops(army.units)
	local groundId = army.locationId
	local ground = state.provinces[groundId]
	local leviesMax = if ground then MilitaryRules.provinceLevyMax(ground, sim.config.Military) else 0
	local atSea = MovementRules.atSea(army, CampaignState.todayNumber(state))
	local returned = MilitaryRules.returnedOnDisband(atSea, ground, leviesMax, troops, houseId)
	if returned > 0 then
		ground.levies += returned
		sim.journal:markProvince(groundId)
	end
	removeArmy(sim, army)
	SimContext.emitEvent(sim, "ArmyDisbanded", "low", { houseId }, {
		houseId = houseId,
		armyId = armyId,
		originId = army.originId,
		troops = troops,
		returned = returned,
	})
	return true, {
		armyId = armyId,
		originId = army.originId,
		troops = troops,
		returned = returned,
	}
end

-- Daily processing -------------------------------------------------------------------------------

-- Merges a gathering army into an idle army of its house standing where it arrived. Returns true
-- if it did.
function Military.mergeWaiting(sim: SimContext, army: ArmyState): boolean
	local range = sim.config.Military.MergeRange
	for _, other in CampaignState.armiesOf(sim.state, army.houseId) do
		if other.id ~= army.id and Military.isIdle(other) and (other.x - army.x) ^ 2 + (other.y - army.y) ^ 2 <= range * range then
			mergeInto(sim, army, other)
			return true
		end
	end
	return false
end

--[[
	Supply, morale and attrition for one army, on the ground it has reached. At sea nothing changes. On ground its house controls it resupplies and
	recovers morale; elsewhere it forages and loses supply, and at zero supply it starves: it loses
	ceil(men * AttritionStarving) men (spread over its units by head count) and MoraleLossStarving
	morale. An army reduced below half of MinArmySize deserts entirely.
]]
local function supplyTick(sim: SimContext, army: ArmyState)
	if MovementRules.atSea(army, CampaignState.todayNumber(sim.state)) then
		return
	end
	local config = sim.config.Military
	local groundId = army.locationId
	local ground = sim.state.provinces[groundId]
	local supply, morale = army.supply, army.morale
	local units = army.units
	if ground and controls(ground, army.houseId) then
		supply = math.min(config.SupplyMax, supply + config.SupplyGainHome)
		morale = math.min(config.MoraleMax, morale + config.MoraleRecoveryHome)
	else
		local terrain = Content.terrains[Content.provinces[groundId].terrainId]
		supply = math.max(0, supply - ceilWhole(config.SupplyLossForeign * terrain.supplyDrain))
		if supply == 0 then
			local lost = ceilWhole(MilitaryRules.troops(units) * config.AttritionStarving)
			if lost > 0 then
				units = withoutMen(units, lost)
			end
			morale = math.max(0, morale - config.MoraleLossStarving)
		end
	end
	local starving = supply == 0

	if MilitaryRules.troops(units) < config.MinArmySize / 2 then
		army.units = units
		breakUp(sim, army, groundId)
		return
	end
	local startedStarving = starving and not army.starving
	if supply ~= army.supply or morale ~= army.morale or starving ~= army.starving or units ~= army.units then
		-- Only lost men change the house's troop totals and upkeep; supply and morale are army data.
		local lostMen = units ~= army.units
		army.supply = supply
		army.morale = morale
		army.starving = starving
		army.units = units
		if lostMen then
			markArmy(sim, army)
		else
			sim.journal:markArmy(army.id)
		end
	end
	if startedStarving then
		SimContext.emitEvent(sim, "ArmyStarving", "high", { army.houseId }, {
			houseId = army.houseId,
			armyId = army.id,
			originId = army.originId,
			provinceId = groundId,
		})
	end
end

--[[
	Daily system, after Movement: a day of upkeep for every army, then (every SupplyTickDays days)
	supply. A day of upkeep adds the army's monthly upkeep to its house's accrued sum, which the
	monthly settlement divides by the days of the month; it is kept in hundredths of gold, so a save
	stores it exactly.
]]
function Military.processDay(sim: SimContext, dayNumber: number)
	local state = sim.state
	for _, armyId in TableUtil.sortedKeys(state.armies) do
		local army = state.armies[armyId]
		local house = state.houses[army.houseId]
		if house then
			house.armyUpkeepAccrued = EconomyRules.roundGold(house.armyUpkeepAccrued + MilitaryRules.upkeep(army.units, sim.config.Military))
		end
	end
	if dayNumber % sim.config.Military.SupplyTickDays == 0 then
		for _, armyId in TableUtil.sortedKeys(state.armies) do
			local army = state.armies[armyId]
			if army ~= nil then
				supplyTick(sim, army)
			end
		end
	end
end

-- Monthly processing -----------------------------------------------------------------------------

-- Levies and garrisons refill. A house's levies at home and men in armies never grow past the sum
-- of its levy maximums: when there is less room than the pools ask for, the room is shared.
local function refillPools(sim: SimContext)
	local state = sim.state
	local config = sim.config.Military
	local asks: { [string]: { [string]: number } } = {} -- house -> province -> levies it would take
	local room: { [string]: number } = {} -- house -> levy maximums less the men at home
	for _, provinceId in Content.provinceIds do
		local province = state.provinces[provinceId]
		if province then
			local leviesMax = MilitaryRules.provinceLevyMax(province, config)
			local garrisonMax = MilitaryRules.provinceGarrisonMax(province, config)
			local levies = math.min(province.levies, leviesMax)
			local garrison = math.min(province.garrisonTroops, garrisonMax)
			local houseId = province.ownerHouseId
			if MilitaryRules.holds(province, houseId) and not state.sieges[provinceId] then
				garrison = math.min(garrisonMax, garrison + ceilWhole(garrisonMax * config.GarrisonReplenishPerMonth))
				room[houseId] = (room[houseId] or 0) + leviesMax - levies
				local ask = math.min(leviesMax - levies, ceilWhole(leviesMax * config.LevyReplenishPerMonth))
				if ask > 0 then
					asks[houseId] = asks[houseId] or {}
					asks[houseId][provinceId] = ask
				end
			end
			if levies ~= province.levies or garrison ~= province.garrisonTroops then
				province.levies = levies
				province.garrisonTroops = garrison
				sim.journal:markProvince(provinceId)
				sim.journal:markHouse(houseId)
			end
		end
	end

	for _, houseId in TableUtil.sortedKeys(asks) do
		local free = room[houseId]
		for _, army in CampaignState.armiesOf(state, houseId) do
			free -= MilitaryRules.troops(army.units)
		end
		local wanted = 0
		for _, ask in asks[houseId] do
			wanted += ask
		end
		local grants = if wanted <= free then asks[houseId] else MilitaryRules.splitMen(math.max(0, free), asks[houseId])
		for _, provinceId in TableUtil.sortedKeys(grants) do
			state.provinces[provinceId].levies += grants[provinceId]
			sim.journal:markProvince(provinceId)
			sim.journal:markHouse(houseId)
		end
	end
end

-- Armies of a house whose treasury is in debt lose men and morale.
local function desertUnpaid(sim: SimContext, houseId: string)
	local config = sim.config.Military
	local deserted = 0
	for _, army in CampaignState.armiesOf(sim.state, houseId) do
		local lost = ceilWhole(MilitaryRules.troops(army.units) * config.UnpaidDesertion)
		army.units = withoutMen(army.units, lost)
		army.morale = math.max(0, army.morale - config.UnpaidMoraleLoss)
		deserted += lost
		if not breakUp(sim, army, army.locationId) then
			markArmy(sim, army)
		end
	end
	if deserted > 0 then
		SimContext.emitEvent(sim, "ArmyUnpaid", "high", { houseId }, { houseId = houseId, troops = deserted })
	end
end

--[[
	Monthly system, after the accounts are settled: pools refill; a house that is in debt and lost
	money this month cannot pay its men, and some desert; and leaderless armies are given any
	commander who is free.
]]
function Military.processMonth(sim: SimContext, _monthIndex: number)
	local state = sim.state
	refillPools(sim)
	for _, houseId in CampaignState.activeHouseIds(state) do
		local house = state.houses[houseId]
		local month = house.ledger[#house.ledger]
		-- A house in debt whose income still covers its wages is paying them.
		if house.treasury < 0 and month and month.net < 0 then
			desertUnpaid(sim, houseId)
		end
	end
	for _, armyId in TableUtil.sortedKeys(state.armies) do
		local army = state.armies[armyId]
		if army.commanderId == nil then
			army.commanderId = Military.bestCommander(sim, army.houseId)
			if army.commanderId ~= nil then
				markArmy(sim, army)
			end
		end
	end
end

return Military
