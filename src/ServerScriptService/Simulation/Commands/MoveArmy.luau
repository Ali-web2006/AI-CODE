--!strict
-- MoveArmy: march an army to a province's castle by the quickest way overland.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Content = require(ReplicatedStorage.Shared.Data.Content)
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Military = require(script.Parent.Parent.Military)
local CommandTypes = require(script.Parent.CommandTypes)

local command: CommandTypes.CommandDefinition = {
	name = Protocol.Commands.MoveArmy,
	schema = { armyId = "id", provinceId = "id" },

	validate = function(sim, actor, payload)
		if not Content.provinces[payload.provinceId] then
			return false, Protocol.ResultCodes.NotFound, "That province does not exist."
		end
		local x, y = MovementRules.castle(payload.provinceId)
		local check = Military.checkMarch(sim, actor.houseId, payload.armyId, x, y)
		return check.ok, check.code, check.message
	end,

	execute = function(sim, actor, payload)
		local x, y = MovementRules.castle(payload.provinceId)
		local ok, data = Military.applyMarch(sim, actor.houseId, payload.armyId, x, y)
		if not ok then
			error(`MoveArmy: post-validation failure {(data :: any).code}`)
		end
		local result = data :: { [string]: any }
		local days = if result.days == 1 then "1 day" else `{result.days} days`
		return `The {MilitaryRules.armyName(result :: any)} marches to {Content.provinces[payload.provinceId].name} ({days}).`, result
	end,
}

return command
