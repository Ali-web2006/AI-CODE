--!strict
-- MarchTo: march an army to any point on land.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Military = require(script.Parent.Parent.Military)
local CommandTypes = require(script.Parent.CommandTypes)

local command: CommandTypes.CommandDefinition = {
	name = Protocol.Commands.MarchTo,
	schema = { armyId = "id", x = "coordinate", y = "coordinate" },

	validate = function(sim, actor, payload)
		local check = Military.checkMarch(sim, actor.houseId, payload.armyId, payload.x, payload.y)
		return check.ok, check.code, check.message
	end,

	execute = function(sim, actor, payload)
		local ok, data = Military.applyMarch(sim, actor.houseId, payload.armyId, payload.x, payload.y)
		if not ok then
			error(`MarchTo: post-validation failure {(data :: any).code}`)
		end
		local result = data :: { [string]: any }
		local days = if result.days == 1 then "1 day" else `{result.days} days`
		return `The {MilitaryRules.armyName(result :: any)} marches to {result.destination} ({days}).`, result
	end,
}

return command
