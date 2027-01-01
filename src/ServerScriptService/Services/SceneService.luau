--!strict
--[[
	SceneService — keeps the imported 3D scenes (Data/World/Scenes) in ReplicatedStorage.Scenes,
	whole for every player and out of the game world. Studio's importer puts a model in Workspace;
	this moves it from there at start.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Scenes = require(ReplicatedStorage.Shared.Data.World.Scenes)

local SceneService = {}

local function isScene(name: string): boolean
	for _, scene in Scenes do
		if string.find(string.lower(name), scene.model, 1, true) then
			return true
		end
	end
	return false
end

function SceneService.start()
	local folder = ReplicatedStorage:WaitForChild("Scenes")
	for _, child in Workspace:GetChildren() do
		if child:IsA("Model") and isScene(child.Name) then
			for _, part in child:GetDescendants() do
				if part:IsA("BasePart") then
					(part :: BasePart).Anchored = true
				end
			end
			child.Parent = folder
		end
	end
end

return SceneService
