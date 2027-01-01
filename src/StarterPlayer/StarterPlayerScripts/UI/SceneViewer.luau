--!strict
--[[
	SceneViewer — the 3D test: a castle seen from above and around, under snow.

	The models are imported in Studio and kept in ReplicatedStorage.Scenes (Data/World/Scenes).
	Opening one copies it into this player's Workspace only, with snow under and over it, and takes
	the game's screens out of the way; drag to turn, scroll or pinch to zoom, Back to return.
]]

local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Content = require(ReplicatedStorage.Shared.Data.Content)
local Scenes = require(ReplicatedStorage.Shared.Data.World.Scenes)
local Theme = require(script.Parent.Theme)
local UI = require(script.Parent.UIComponents)

local SceneViewer = {}

local FIELD_OF_VIEW = 50
local SNOW = Color3.fromRGB(236, 240, 245)

export type Viewer = {
	-- A function that opens the province's scene, or nil while it has no model.
	opener: (provinceId: string) -> (() -> ())?,
	isOpen: () -> boolean,
}

local warned: { [string]: boolean } = {}

local function find(provinceId: string): Model?
	local scene = Scenes[provinceId]
	local folder = ReplicatedStorage:FindFirstChild("Scenes")
	if not scene or not folder then
		return nil
	end
	for _, child in folder:GetChildren() do
		if child:IsA("Model") and string.find(string.lower(child.Name), scene.model, 1, true) then
			return child :: Model
		end
	end
	if not warned[provinceId] then
		warned[provinceId] = true
		print(`[IronThrone][3D] no model named like '{scene.model}' yet, so there is no 3D button for it`)
	end
	return nil
end

-- The corners of the box around the parts whose group's name holds `group` (every part for "").
local function bounds(model: Model, group: string): (Vector3?, Vector3?)
	local low: Vector3?, high: Vector3? = nil, nil
	for _, thing in model:GetDescendants() do
		if thing:IsA("BasePart") and string.find(string.lower((thing.Parent :: Instance).Name), group, 1, true) then
			local piece = thing :: BasePart
			local frame, half = piece.CFrame, piece.Size / 2
			local right, up, look = frame.RightVector, frame.UpVector, frame.LookVector
			local reach = Vector3.new(
				math.abs(right.X) * half.X + math.abs(up.X) * half.Y + math.abs(look.X) * half.Z,
				math.abs(right.Y) * half.X + math.abs(up.Y) * half.Y + math.abs(look.Y) * half.Z,
				math.abs(right.Z) * half.X + math.abs(up.Z) * half.Y + math.abs(look.Z) * half.Z
			)
			local a, b = frame.Position - reach, frame.Position + reach
			low = if low then Vector3.new(math.min(low.X, a.X), math.min(low.Y, a.Y), math.min(low.Z, a.Z)) else a
			high = if high then Vector3.new(math.max(high.X, b.X), math.max(high.Y, b.Y), math.max(high.Z, b.Z)) else b
		end
	end
	return low, high
end

local function part(parent: Instance, name: string, size: Vector3, position: Vector3): Part
	return UI.create("Part", {
		Name = name,
		Anchored = true,
		CanCollide = false,
		CastShadow = false,
		Size = size,
		CFrame = CFrame.new(position),
		Parent = parent,
	}) :: Part
end

-- Snow on the ground at `level` under the whole model, and falling over the castle.
local function snow(world: Instance, low: Vector3, high: Vector3, level: number, centre: Vector3, radius: number)
	local span = high - low
	local tile = Vector3.new(math.min(span.X * 0.75, 2048), 4, math.min(span.Z * 0.75, 2048))
	local middle = (low + high) / 2
	for _, x in { -0.5, 0.5 } do
		for _, z in { -0.5, 0.5 } do
			local ground = part(world, "Ground", tile, Vector3.new(middle.X + x * tile.X, level - 2, middle.Z + z * tile.Z))
			ground.Material = Enum.Material.Snow
			ground.Color = SNOW
		end
	end
	local height = radius * 0.8
	local side = math.min(radius * 2.4, 2048)
	local sky = part(world, "Sky", Vector3.new(side, 1, side), Vector3.new(centre.X, level + height, centre.Z))
	sky.Transparency = 1
	UI.create("ParticleEmitter", {
		Color = ColorSequence.new(SNOW),
		Size = NumberSequence.new(math.max(radius / 300, 0.25)),
		Transparency = NumberSequence.new(0.2),
		Lifetime = NumberRange.new(10, 13),
		Speed = NumberRange.new(height / 13, height / 10),
		EmissionDirection = Enum.NormalId.Bottom,
		SpreadAngle = Vector2.new(8, 8),
		Rate = 400,
		LightInfluence = 0.4,
		Parent = sky,
	})
end

-- `gameGuis` are the screens to hide while a scene is shown.
function SceneViewer.mount(playerGui: Instance, gameGuis: { ScreenGui }): Viewer
	local close: (() -> ())? = nil

	local function open(provinceId: string)
		local source = find(provinceId)
		if close or not source then
			return
		end
		local world = UI.create("Folder", { Name = "IronThroneScene" })
		local model = source:Clone() :: Model
		model.Parent = world

		-- The frame is on the castle's walls; the forest and roads reach much further.
		local low, high = bounds(model, "")
		if not low or not high then
			world:Destroy()
			return
		end
		local wallLow, wallHigh = bounds(model, "wall")
		local from, to = wallLow or low, wallHigh or high
		local radius = math.max(to.X - from.X, to.Z - from.Z) / 2
		-- The paths lie on the ground; foundations reach a little below it.
		local pathLow = bounds(model, "path")
		local level = if pathLow then pathLow.Y else low.Y
		local centre = Vector3.new((from.X + to.X) / 2, level + (to.Y - level) * 0.25, (from.Z + to.Z) / 2)
		snow(world, low, high, level, centre, radius)
		world.Parent = Workspace

		local camera = Workspace.CurrentCamera :: Camera
		local before = { kind = camera.CameraType, frame = camera.CFrame, view = camera.FieldOfView, clock = Lighting.ClockTime }
		local base = radius * 1.6
		local yaw, pitch, distance = math.rad(35), math.rad(32), base
		local function aim()
			local back = Vector3.new(math.cos(pitch) * math.sin(yaw), math.sin(pitch), math.cos(pitch) * math.cos(yaw))
			camera.CFrame = CFrame.lookAt(centre + back * distance, centre)
		end
		camera.CameraType = Enum.CameraType.Scriptable
		camera.FieldOfView = FIELD_OF_VIEW
		Lighting.ClockTime = 10
		aim()

		local gui = UI.create("ScreenGui", { Name = "IronThroneSceneControls", ResetOnSpawn = false, DisplayOrder = 20, Parent = playerGui })
		local back = UI.button({ text = "Back", size = UDim2.fromOffset(110, 40), parent = gui, onActivated = function()
			if close then
				close()
			end
		end })
		back.Position = UDim2.fromOffset(16, 16)
		local note = UI.label({
			text = `{Content.provinces[provinceId].holding.name} · drag to turn, scroll or pinch to zoom`,
			color = Theme.Colors.TextOnDark,
			align = Enum.TextXAlignment.Center,
			parent = gui,
		})
		note.Position = UDim2.new(0, 0, 1, -40)
		note.TextStrokeTransparency = 0.3
		for _, screen in gameGuis do
			screen.Enabled = false
		end

		local dragging: InputObject? = nil
		local pinchFrom = distance
		local function zoom(to_: number)
			distance = math.clamp(to_, base * 0.15, base * 2)
			aim()
		end
		local connections = {
			UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
				if not processed and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
					dragging = input
				end
			end),
			UserInputService.InputChanged:Connect(function(input: InputObject, processed: boolean)
				if input.UserInputType == Enum.UserInputType.MouseWheel then
					if not processed then
						zoom(distance * (if input.Position.Z > 0 then 0.85 else 1 / 0.85))
					end
				elseif dragging and (input == dragging or input.UserInputType == Enum.UserInputType.MouseMovement) then
					yaw -= input.Delta.X * 0.006
					pitch = math.clamp(pitch + input.Delta.Y * 0.005, math.rad(8), math.rad(85))
					aim()
				end
			end),
			UserInputService.InputEnded:Connect(function(input: InputObject)
				if input == dragging or input.UserInputType == Enum.UserInputType.MouseButton1 then
					dragging = nil
				end
			end),
			UserInputService.TouchPinch:Connect(function(_, scale: number, _, state: Enum.UserInputState)
				dragging = nil
				if state == Enum.UserInputState.Begin then
					pinchFrom = distance
				elseif scale > 0 then
					zoom(pinchFrom / scale)
				end
			end),
		}

		close = function()
			close = nil
			for _, connection in connections do
				connection:Disconnect()
			end
			world:Destroy()
			gui:Destroy()
			camera.CameraType, camera.CFrame, camera.FieldOfView = before.kind, before.frame, before.view
			Lighting.ClockTime = before.clock
			for _, screen in gameGuis do
				screen.Enabled = true
			end
		end
	end

	return {
		opener = function(provinceId: string): (() -> ())?
			if not find(provinceId) then
				return nil
			end
			return function()
				open(provinceId)
			end
		end,
		isOpen = function()
			return close ~= nil
		end,
	}
end

return SceneViewer
