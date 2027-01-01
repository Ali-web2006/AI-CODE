--!strict
-- SailArmy: send an army by sea: march to a coast, load, sail, unload and march on.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MilitaryRules = require(ReplicatedStorage.Shared.Rules.MilitaryRules)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Military = require(script.Parent.Parent.Military)
local CommandTypes = require(script.Parent.CommandTypes)

local command: CommandTypes.CommandDefinition = {
	name = Protocol.Commands.SailArmy,
	schema = { armyId = "id", x = "coordinate", y = "coordinate" },

	validate = function(sim, actor, payload)
		local check = Military.checkSail(sim, actor.houseId, payload.armyId, payload.x, payload.y)
		return check.ok, check.code, check.message
	end,

	execute = function(sim, actor, payload)
		local ok, data = Military.applySail(sim, actor.houseId, payload.armyId, payload.x, payload.y)
		if not ok then
			error(`SailArmy: post-validation failure {(data :: any).code}`)
		end
		local result = data :: { [string]: any }
		local days = if result.days == 1 then "1 day" else `{result.days} days`
		return `The {MilitaryRules.armyName(result :: any)} sets out by sea for {result.destination} ({days}).`, result
	end,
}

return command
