--!strict
-- DeclareWar: declare war on the realm that owns a province, to win that province.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Content = require(ReplicatedStorage.Shared.Data.Content)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local War = require(script.Parent.Parent.War)
local CommandTypes = require(script.Parent.CommandTypes)

local command: CommandTypes.CommandDefinition = {
	name = Protocol.Commands.DeclareWar,
	schema = { provinceId = "id" },

	validate = function(sim, actor, payload)
		local check = War.checkDeclare(sim, actor.houseId, payload.provinceId)
		return check.ok, check.code, check.message
	end,

	execute = function(sim, actor, payload)
		local target = War.applyDeclare(sim, actor.houseId, payload.provinceId)
		return `War is declared on {Content.houses[target].name} for {Content.provinces[payload.provinceId].name}.`,
			{ targetHouseId = target, provinceId = payload.provinceId }
	end,
}

return command
