--!strict
--[[
	Movement — the daily movement of every army over the map grid, and their meetings.

	Each day: every army with a trip moves to where the trip has it; enemy armies that come within
	EngageDistance of each other during the day halt there and fight (War.engage), whether they
	were marching or standing; crossing into a new province updates locationId and cameFrom; a
	hostile gate castle holds an army that would march through it; and finished trips end.

	An army held by a battle has its departure moved on a day, so that it stays where it is.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local GameTypes = require(ReplicatedStorage.Shared.Types.GameTypes)
local MapGrid = require(ReplicatedStorage.Shared.Rules.MapGrid)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
local TableUtil = require(ReplicatedStorage.Shared.Util.TableUtil)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)
local Military = require(script.Parent.Military)
local SimContext = require(script.Parent.SimContext)
local War = require(script.Parent.War)

type SimContext = SimContext.SimContext
type ArmyState = GameTypes.ArmyState

-- How finely a day's march is followed across borders.
local SAMPLE_DAYS = 0.25

type Move = { x0: number, y0: number, x1: number, y1: number }

local Movement = {}

-- Follows the trip from `from` to `to` days after departure. Returns the days reached and whether
-- an enemy gate castle held the army there.
local function walk(sim: SimContext, army: ArmyState, from: number, to: number): (number, boolean)
	local trip = army.trip :: GameTypes.Trip
	local gates = MovementRules.hostileGates(sim.state.provinces, sim.state.wars, WarRules.realmOf(army.houseId))
	local steps = math.max(1, math.ceil((to - from) / SAMPLE_DAYS))
	local reached = from
	for step = 1, steps do
		local elapsed = from + (to - from) * step / steps
		local x, y, kind = MovementRules.at(trip, elapsed)
		if kind ~= "sail" then
			local province = MapGrid.provinceAt(x, y)
			if province and province ~= army.locationId then
				-- Out of an enemy gate only by the way it came in.
				if gates[army.locationId] and army.cameFrom ~= nil and province ~= army.cameFrom then
					return reached, true
				end
				army.cameFrom = army.locationId
				army.locationId = province
				sim.journal:markArmy(army.id)
				sim.journal:markHouse(army.houseId)
			end
		end
		army.x, army.y = x, y
		reached = elapsed
	end
	return reached, false
end

local function finish(sim: SimContext, army: ArmyState)
	army.trip = nil
	army.fleeing = false
	Military.markArmy(sim, army)
	local gather = army.gather
	army.gather = false
	if gather and Military.mergeWaiting(sim, army) then
		return
	end
	SimContext.emitEvent(sim, "ArmyArrived", "low", { army.houseId }, {
		houseId = army.houseId,
		armyId = army.id,
		originId = army.originId,
		provinceId = army.locationId,
	})
end

local function advance(sim: SimContext, army: ArmyState, dayNumber: number, share: number)
	local trip = army.trip :: GameTypes.Trip
	local length = trip.days[#trip.days]
	local before = math.max(0, dayNumber - 1 - trip.depart)
	local now = math.clamp(dayNumber - trip.depart - (1 - share), before, length)
	local _, _, was = MovementRules.at(trip, before)
	local reached, held = walk(sim, army, before, now)
	if held then
		army.trip = nil
		army.gather = false
		Military.markArmy(sim, army)
		SimContext.emitEvent(sim, "ArmyHeld", "normal", { army.houseId }, {
			houseId = army.houseId,
			armyId = army.id,
			originId = army.originId,
			provinceId = army.locationId,
		})
		return
	end
	local _, _, is = MovementRules.at(trip, reached)
	local done = reached >= length - 1e-6
	if was == "unload" and (is ~= "unload" or done) then
		army.landedDay = dayNumber
		sim.journal:markArmy(army.id)
		SimContext.emitEvent(sim, "ArmyLanded", "low", { army.houseId }, {
			houseId = army.houseId,
			armyId = army.id,
			originId = army.originId,
			provinceId = army.locationId,
		})
	elseif was == "load" and is == "sail" then
		sim.journal:markArmy(army.id)
		sim.journal:markHouse(army.houseId)
	end
	if share < 1 then
		-- Halted part of the way through the day: the rest of the trip waits from here.
		trip.depart = dayNumber - reached
		sim.journal:markArmy(army.id)
	end
	if done then
		finish(sim, army)
	end
end

function Movement.processDay(sim: SimContext, dayNumber: number)
	local state = sim.state
	local moves: { [string]: Move } = {}
	local held: { [string]: boolean } = {}
	local ids = TableUtil.sortedKeys(state.armies)
	for _, armyId in ids do
		local army = state.armies[armyId]
		local x1, y1 = army.x, army.y
		local trip = army.trip
		if trip then
			if WarRules.inBattle(state.battles, armyId) then
				held[armyId] = true
				trip.depart += 1
				sim.journal:markArmy(armyId)
			else
				x1, y1 = MovementRules.at(trip, dayNumber - trip.depart)
			end
		end
		moves[armyId] = { x0 = army.x, y0 = army.y, x1 = x1, y1 = y1 }
	end
	local halts = War.meet(sim, moves, dayNumber)
	for _, armyId in ids do
		local army = state.armies[armyId]
		-- It may have merged into another that arrived earlier today.
		if army and army.trip and not held[armyId] then
			advance(sim, army, dayNumber, halts[armyId] or 1)
		end
	end
end

return Movement
