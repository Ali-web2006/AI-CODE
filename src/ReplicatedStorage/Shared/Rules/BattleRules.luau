--!strict
--[[
	BattleRules — one day of a battle and one day of a siege (docs/GAME_DESIGN.md §War). Pure and
	free of chance: the same armies on the same ground always fare the same.

	A side's power is the sum over its armies of men x attack, raised by the unit's terrain and
	region gifts, by its class counters against the enemy's mix, and by the commander; lowered when
	morale or supply is short. The enemy loses power / (its average defence) x CasualtyRate men; the
	defender's ground raises its defence. Each side's morale falls faster the larger the share of
	men it lost.
]]

local Content = require(script.Parent.Parent.Data.Content)

export type Fighter = {
	units: { [string]: number },
	morale: number,
	supply: number,
	-- The commander's martial skill; nil when nobody leads.
	martial: number?,
	-- Loading, unloading or lately landed from the sea.
	weakened: boolean?,
}

export type Day = {
	attackerLosses: number,
	defenderLosses: number,
	attackerMoraleLoss: number,
	defenderMoraleLoss: number,
}

local BattleRules = {}

local function count(side: { Fighter }): (number, { [string]: number })
	local total = 0
	local byClass: { [string]: number } = {}
	for _, army in side do
		for unitId, men in army.units do
			local class = Content.units[unitId].class
			byClass[class] = (byClass[class] or 0) + men
			total += men
		end
	end
	return total, byClass
end

local function gift(unitId: string, terrainId: string, regionId: string): number
	local unit = Content.units[unitId]
	local factor = 1
	if unit.terrain then
		factor *= unit.terrain[terrainId] or 1
	end
	if unit.regions then
		factor *= unit.regions[regionId] or 1
	end
	return factor
end

-- Damage a side deals in a day, before the enemy's defence.
local function power(side: { Fighter }, enemy: { Fighter }, terrainId: string, regionId: string, config: any): number
	local enemyTotal, enemyClasses = count(enemy)
	local counters = Content.military.counters
	local sum = 0
	for _, army in side do
		local leadership = if army.martial
			then 1 + config.Military.StrengthPerMartial * (army.martial - config.Military.CommanderMartialBaseline)
			else config.War.LeaderlessFactor
		local spirit = 0.5 + army.morale / 200
		local fed = if army.supply < config.War.LowSupply then config.War.LowSupplyFactor else 1
		local ashore = if army.weakened then config.Military.LandedFactor else 1
		-- Sorted order, so that floating point sums come out the same everywhere.
		local ids: { string } = {}
		for unitId in army.units do
			table.insert(ids, unitId)
		end
		table.sort(ids)
		for _, unitId in ids do
			local unit = Content.units[unitId]
			local counter = 0
			for _, class in Content.military.classes do
				local share = (enemyClasses[class] or 0) / math.max(1, enemyTotal)
				local against = counters[unit.class]
				counter += share * (if against and against[class] then against[class] else 1)
			end
			sum += army.units[unitId] * unit.attack * gift(unitId, terrainId, regionId) * counter * leadership * spirit * fed * ashore
		end
	end
	return sum
end

-- Average defence of a man of the side on this ground.
local function toughness(side: { Fighter }, terrainId: string, regionId: string, ground: number): number
	local sum, total = 0, 0
	for _, army in side do
		local ids: { string } = {}
		for unitId in army.units do
			table.insert(ids, unitId)
		end
		table.sort(ids)
		for _, unitId in ids do
			local men = army.units[unitId]
			sum += men * Content.units[unitId].defense * gift(unitId, terrainId, regionId)
			total += men
		end
	end
	return math.max(1, sum / math.max(1, total)) * ground
end

function BattleRules.day(attacker: { Fighter }, defender: { Fighter }, terrainId: string, regionId: string, config: any): Day
	local war = config.War
	local ground = Content.terrains[terrainId].defense
	local attackerMen = count(attacker)
	local defenderMen = count(defender)
	local function losses(dealt: number, guard: number, men: number): number
		return math.min(men, math.ceil(dealt / guard * war.CasualtyRate - 1e-9))
	end
	local attackerLosses = losses(
		power(defender, attacker, terrainId, regionId, config),
		toughness(attacker, terrainId, regionId, 1),
		attackerMen
	)
	local defenderLosses = losses(
		power(attacker, defender, terrainId, regionId, config),
		toughness(defender, terrainId, regionId, ground),
		defenderMen
	)
	local function morale(lost: number, men: number): number
		return math.ceil(war.MoraleLossBase + war.MoraleLossScale * lost / math.max(1, men) - 1e-9)
	end
	return {
		attackerLosses = attackerLosses,
		defenderLosses = defenderLosses,
		attackerMoraleLoss = morale(attackerLosses, attackerMen),
		defenderMoraleLoss = morale(defenderLosses, defenderMen),
	}
end

--[[
	Siege progress made in a day, out of 1000. `men` besiege `garrison` defenders of a holding of
	`kind`, with `engines` men working siege engines. No progress unless the besiegers outnumber
	the garrison; an empty holding falls in the liberation time.
]]
function BattleRules.siegeDay(men: number, engines: number, garrison: number, kind: string, config: any): number
	local war = config.War
	if garrison <= 0 then
		return math.ceil(1000 / war.LiberationDays)
	end
	if men <= garrison then
		return 0
	end
	local odds = math.clamp(men / (war.SiegeOdds * garrison), 0.25, 3)
	local works = 1 + math.min(1, war.EngineWeight * engines / garrison)
	return math.max(1, math.floor(1000 / war.SiegeDays[kind] * odds * works + 0.5))
end

return BattleRules
