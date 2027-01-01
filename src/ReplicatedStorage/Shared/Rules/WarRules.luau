--!strict
--[[
	WarRules — who is at war with whom, the war score and what may be declared or demanded. Pure,
	so the server and the interface judge by the same rules.

	War is between REALMS: a great house and its vassals act as one, and only the realm's head
	declares war or makes peace. Wars are kept per pair of realm heads, under the same canonical key
	as relations.
]]

local GameConfig = require(script.Parent.Parent.Config.GameConfig)
local Content = require(script.Parent.Parent.Data.Content)
local Protocol = require(script.Parent.Parent.Net.Protocol)
local DiplomacyRules = require(script.Parent.DiplomacyRules)

local Codes = Protocol.ResultCodes

-- Server state or the client's replica of it; both carry ownerHouseId and occupierHouseId.
type Province = any
type War = { attacker: string, defender: string, goalProvinceId: string, battleScore: number }

export type Ground = { provinces: { [string]: Province } }

export type Situation = {
	provinces: { [string]: Province },
	wars: { [string]: any },
	-- Pair key -> the day number the truce ends.
	truces: { [string]: number },
	-- Relation score between the declaring realm and the owner's realm.
	relation: number,
	today: number,
}

local WarRules = {}

-- The realm a house belongs to: its liege's, else its own.
function WarRules.realmOf(houseId: string): string
	local definition = Content.houses[houseId]
	return if definition and definition.liege then definition.liege else houseId
end

function WarRules.key(houseA: string, houseB: string): string
	return DiplomacyRules.relationKey(WarRules.realmOf(houseA), WarRules.realmOf(houseB))
end

function WarRules.atWar(wars: { [string]: any }, houseA: string, houseB: string): boolean
	return WarRules.realmOf(houseA) ~= WarRules.realmOf(houseB) and wars[WarRules.key(houseA, houseB)] ~= nil
end

-- Whether the army is in one of the battles.
function WarRules.inBattle(battles: { [string]: any }, armyId: string): boolean
	for _, battle in battles do
		if battle.armies[armyId] then
			return true
		end
	end
	return false
end

-- Whether an enemy army that is not running is within `range` of the army.
function WarRules.confronted(armies: { [string]: any }, wars: { [string]: any }, army: any, range: number): boolean
	for _, other in armies do
		if not other.fleeing and not army.fleeing and WarRules.atWar(wars, army.houseId, other.houseId)
			and (other.x - army.x) ^ 2 + (other.y - army.y) ^ 2 <= range * range then
			return true
		end
	end
	return false
end

-- The realm that holds a province's walls: its occupier's, else its owner's.
function WarRules.controller(province: Province): string
	return WarRules.realmOf(province.occupierHouseId or province.ownerHouseId)
end

-- The war score of `realmId` in `war`, -100..100: battles won, and land held of the other side.
function WarRules.score(ground: Ground, war: War, realmId: string, config: any?): number
	local settings = (config or GameConfig).War
	local score = math.clamp(war.battleScore, -settings.MaxBattleScore, settings.MaxBattleScore)
	for provinceId, province in ground.provinces do
		if province.occupierHouseId ~= nil then
			local owner, occupier = WarRules.realmOf(province.ownerHouseId), WarRules.realmOf(province.occupierHouseId)
			if owner == war.defender and occupier == war.attacker then
				score += if provinceId == war.goalProvinceId then settings.GoalScore else settings.ProvinceScore
			elseif owner == war.attacker and occupier == war.defender then
				score -= settings.LostProvinceScore
			end
		end
	end
	score = math.clamp(score, -100, 100)
	return if realmId == war.attacker then score else -score
end

-- How many provinces a house holds title to.
local function titles(provinces: { [string]: Province }, houseId: string): number
	local count = 0
	for _, province in provinces do
		if province.ownerHouseId == houseId then
			count += 1
		end
	end
	return count
end

-- A war goal can be handed over only while it leaves its owner some land: a house is never wiped out.
function WarRules.canChangeHands(provinces: { [string]: Province }, provinceId: string): boolean
	local province = provinces[provinceId]
	return province ~= nil and titles(provinces, province.ownerHouseId) > 1
end

-- Why `houseId` may not declare war for `provinceId` (code and reason), or nil when it may.
function WarRules.declareBlock(houseId: string, provinceId: string, situation: Situation, config: any): (string?, string?)
	if WarRules.realmOf(houseId) ~= houseId then
		return Codes.NotAuthorized, `Only your liege, {Content.houses[WarRules.realmOf(houseId)].name}, decides on war.`
	end
	local definition = Content.provinces[provinceId]
	local province = situation.provinces[provinceId]
	if not definition or not province then
		return Codes.NotFound, "That province does not exist."
	end
	local target = WarRules.realmOf(province.ownerHouseId)
	if target == houseId then
		return Codes.InvalidTarget, `{definition.name} is already part of your realm.`
	end
	local name = Content.houses[target].name
	local key = WarRules.key(houseId, target)
	if situation.wars[key] then
		return Codes.InvalidTarget, `You are already at war with {name}.`
	end
	local truce = situation.truces[key]
	if truce and truce > situation.today then
		return Codes.OnCooldown, `A truce with {name} holds for another {truce - situation.today} days.`
	end
	if situation.relation >= config.War.MaxRelationToDeclare then
		return Codes.InvalidTarget, `{name} are on good terms with you: no lord would follow you into that war.`
	end
	if not WarRules.canChangeHands(situation.provinces, provinceId) then
		return Codes.InvalidTarget, `{definition.name} is the last holding of its house and cannot be claimed.`
	end
	return nil, nil
end

return WarRules
