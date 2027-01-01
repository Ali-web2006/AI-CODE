--!strict
-- OfferPeace: end a war by a white peace, by dictating terms when winning, or by giving in.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Content = require(ReplicatedStorage.Shared.Data.Content)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local War = require(script.Parent.Parent.War)
local CommandTypes = require(script.Parent.CommandTypes)

local command: CommandTypes.CommandDefinition = {
	name = Protocol.Commands.OfferPeace,
	schema = { targetHouseId = "id", terms = "id" },

	validate = function(sim, actor, payload)
		local check = War.checkPeace(sim, actor.houseId, payload.targetHouseId, payload.terms)
		return check.ok, check.code, check.message
	end,

	execute = function(sim, actor, payload)
		local outcome = War.applyPeace(sim, actor.houseId, payload.targetHouseId, payload.terms)
		local name = Content.houses[payload.targetHouseId].name
		local message = if outcome == "offered" then `{name} have your offer of peace.` else `Peace is made with {name}.`
		return message, { targetHouseId = payload.targetHouseId, outcome = outcome }
	end,
}

return command
