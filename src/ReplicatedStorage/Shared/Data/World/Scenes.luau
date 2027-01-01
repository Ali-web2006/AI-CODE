--!strict
--[[
	Scenes — the provinces that have a 3D scene, and what their model's name contains. The models
	are imported in Studio (Services/SceneService keeps them; UI/SceneViewer shows them).
]]

local Scenes: { [string]: { model: string } } = {
	winterfell = { model = "winterfell" },
}

return Scenes
