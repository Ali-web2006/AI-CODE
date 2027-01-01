--!strict
--[[
	CharacterFigure — a character as a 3D figure: plain Roblox parts (the classic head mesh on a
	blocky body), shaped by age, sex and CharacterLooks, and dressed in the house colours. No avatar
	assets, textures or meshes beyond the engine's own head.

	The figure stands with its feet on the origin, facing -Z. `view` shows it in a ViewportFrame,
	and shows the house crest instead if the figure cannot be built.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CharacterLooks = require(ReplicatedStorage.Shared.Data.Characters.CharacterLooks)
local CharacterRules = require(ReplicatedStorage.Shared.Rules.CharacterRules)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local GameTypes = require(ReplicatedStorage.Shared.Types.GameTypes)
local SigilView = require(script.Parent.SigilView)
local Theme = require(script.Parent.Theme)
local UI = require(script.Parent.UIComponents)

local CharacterFigure = {}

-- Camera: looks at an adult head to foot; children stand smaller in the same frame.
local FIELD_OF_VIEW = 30
CharacterFigure.CameraPosition = Vector3.new(0, 3.3, -12)
CharacterFigure.CameraTarget = Vector3.new(0, 2.75, 0)

local SKIN: { [string]: Color3 } = {
	pale = Color3.fromRGB(241, 214, 196),
	fair = Color3.fromRGB(229, 188, 155),
	tan = Color3.fromRGB(196, 149, 112),
	olive = Color3.fromRGB(181, 137, 96),
}
local HAIR: { [string]: Color3 } = {
	black = Color3.fromRGB(27, 23, 22),
	dark_brown = Color3.fromRGB(58, 39, 28),
	brown = Color3.fromRGB(100, 68, 43),
	auburn = Color3.fromRGB(139, 62, 34),
	gold = Color3.fromRGB(222, 184, 92),
	sandy = Color3.fromRGB(203, 177, 124),
	grey = Color3.fromRGB(150, 148, 144),
	white = Color3.fromRGB(226, 224, 218),
}
local WIDTH: { [string]: number } = { slight = 0.86, average = 1, broad = 1.16, heavy = 1.3, small = 1 }

local EYES = Color3.fromRGB(35, 28, 24)
local LEATHER = Color3.fromRGB(62, 44, 30)
local HOSE = Color3.fromRGB(52, 48, 46)

-- Adds a part to `model`, scaled about the feet: `size` and `at` are for a grown figure.
local function part(model: Model, name: string, scale: number, size: Vector3, at: Vector3, color: Color3): Part
	local block = Instance.new("Part")
	block.Name = name
	block.Anchored = true
	block.CanCollide = false
	block.CastShadow = false
	block.Material = Enum.Material.SmoothPlastic
	block.Size = size * scale
	block.CFrame = CFrame.new(at * scale)
	block.Color = color
	block.Parent = model
	return block
end

local function ageScale(age: number): number
	return math.clamp(0.5 + age / 32, 0.55, 1)
end

-- Errors when the character has no look or no house; `view` turns that into the crest.
function CharacterFigure.model(character: { [string]: any }, now: GameTypes.Date): Model
	local look = CharacterLooks[character.id]
	assert(look, `no look for '{character.id}'`)
	local house = assert(Content.houses[character.houseId], `no house '{character.houseId}'`)
	local field, charge = Theme.fromRGB(house.heraldry.field), Theme.fromRGB(house.heraldry.charge)
	local age = CharacterRules.age(character :: any, now)
	local scale = ageScale(age) * (if look.build == "small" then 0.72 else 1)
	local female = character.sex == "female"
	local width = WIDTH[look.build] * (if female then 0.9 else 1)
	local depth = if look.build == "heavy" then 1.3 else 1
	local skin, hairColor = SKIN[look.skin], HAIR[look.hairColor]

	local model = Instance.new("Model")
	model.Name = character.id
	local function add(name: string, sx: number, sy: number, sz: number, x: number, y: number, z: number, color: Color3): Part
		return part(model, name, scale, Vector3.new(sx, sy, sz), Vector3.new(x, y, z), color)
	end

	-- Body. Arms hang at the sides; the character's left is +X, facing -Z.
	add("LeftLeg", 0.88 * width, 2, 0.9, 0.48 * width, 1, 0, HOSE)
	add("RightLeg", 0.88 * width, 2, 0.9, -0.48 * width, 1, 0, HOSE)
	add("Torso", 1.9 * width, 2, depth, 0, 3, 0, field)
	add("LeftArm", 0.72 * width, 2, 0.86, 1.34 * width, 3, 0, field)
	add("RightArm", 0.72 * width, 2, 0.86, -1.34 * width, 3, 0, field)
	add("LeftHand", 0.6 * width, 0.4, 0.7, 1.34 * width, 1.82, 0, skin)
	add("RightHand", 0.6 * width, 0.4, 0.7, -1.34 * width, 1.82, 0, skin)

	-- Clothes: a gown, or a tunic with boots; a belt and a collar in the second house colour.
	if female then
		add("Gown", 1.9 * width, 1.5, 1.2 * depth, 0, 1.35, 0, field)
		add("Hem", 2.3 * width, 0.7, 1.5 * depth, 0, 0.36, 0, field)
		add("Trim", 2.32 * width, 0.14, 1.52 * depth, 0, 0.1, 0, charge)
	else
		add("Tunic", 1.98 * width, 0.62, 1.08 * depth, 0, 1.78, 0, field)
		add("LeftBoot", 0.92 * width, 0.72, 0.98, 0.48 * width, 0.36, 0, LEATHER)
		add("RightBoot", 0.92 * width, 0.72, 0.98, -0.48 * width, 0.36, 0, LEATHER)
	end
	add("Belt", 2.02 * width, 0.22, 1.12 * depth, 0, 2.18, 0, LEATHER)
	add("Buckle", 0.34, 0.26, 0.1, 0, 2.18, -0.58 * depth, charge)
	add("Collar", 1.96 * width, 0.24, 1.06 * depth, 0, 3.9, 0, charge)
	if age >= 16 then
		add("Cloak", 2.05 * width, 3.5, 0.14, 0, 2.15, 0.5 * depth + 0.12, charge)
		add("Clasp", 0.24, 0.24, 0.12, 0.62 * width, 3.7, -0.52 * depth, charge)
	end

	-- Head: the classic Roblox head, with eyes and brows of our own.
	local headScale = math.max(ageScale(age), 0.75) / ageScale(age) -- children keep largish heads
	local function face(name: string, sx: number, sy: number, sz: number, x: number, y: number, z: number, color: Color3): Part
		return part(model, name, scale, Vector3.new(sx, sy, sz) * headScale, Vector3.new(x * headScale, 4 + (y - 4) * headScale, z * headScale), color)
	end
	local head = face("Head", 2, 1, 1, 0, 4.64, 0, skin)
	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.Head
	mesh.Scale = Vector3.new(1.25, 1.25, 1.25)
	mesh.Parent = head
	face("LeftEye", 0.13, 0.13, 0.06, 0.23, 4.72, -0.62, EYES)
	face("RightEye", 0.13, 0.13, 0.06, -0.23, 4.72, -0.62, EYES)
	face("LeftBrow", 0.28, 0.06, 0.06, 0.23, 4.9, -0.62, hairColor)
	face("RightBrow", 0.28, 0.06, 0.06, -0.23, 4.9, -0.62, hairColor)

	local hair = look.hair
	if hair == "bald" then -- tufts at the temples; "shaved" leaves nothing at all
		face("HairLeft", 0.14, 0.34, 0.8, 0.62, 4.62, 0.1, hairColor)
		face("HairRight", 0.14, 0.34, 0.8, -0.62, 4.62, 0.1, hairColor)
	elseif hair == "cropped" then
		face("HairTop", 1.24, 0.18, 1.2, 0, 5.24, 0.04, hairColor)
		face("HairBack", 1.18, 0.6, 0.16, 0, 4.86, 0.6, hairColor)
	elseif hair ~= "shaved" then
		face("HairTop", 1.34, 0.36, 1.32, 0, 5.24, 0.04, hairColor)
		face("HairBack", 1.3, 0.86, 0.22, 0, 4.76, 0.62, hairColor)
		if hair == "long" then
			face("HairFall", 1.34, 1.5, 0.24, 0, 3.9, 0.66, hairColor)
			face("HairLeft", 0.2, 1.3, 0.72, 0.66, 4.5, 0.24, hairColor)
			face("HairRight", 0.2, 1.3, 0.72, -0.66, 4.5, 0.24, hairColor)
		elseif hair == "braid" then
			face("Braid", 0.42, 1.8, 0.34, 0, 3.6, 0.76, hairColor)
		elseif hair == "bun" then
			local bun = face("Bun", 0.7, 0.7, 0.7, 0, 5.22, 0.6, hairColor)
			bun.Shape = Enum.PartType.Ball
		elseif hair == "curly" then
			for index, spot in { { 0.6, 5.2, -0.4 }, { -0.6, 5.2, -0.4 }, { 0.66, 4.86, 0.3 }, { -0.66, 4.86, 0.3 }, { 0.3, 4.5, 0.66 }, { -0.3, 4.5, 0.66 }, { 0, 5.4, 0.1 } } do
				local curl = face(`Curl{index}`, 0.5, 0.5, 0.5, spot[1], spot[2], spot[3], hairColor)
				curl.Shape = Enum.PartType.Ball
			end
		end
	end

	local beard = look.beard
	if beard == "stubble" then
		face("Beard", 0.94, 0.3, 0.08, 0, 4.26, -0.6, hairColor).Transparency = 0.45
	elseif beard == "whiskers" then -- down the cheeks, chin and lip bare
		face("Whisker", 0.2, 0.46, 0.14, 0.46, 4.42, -0.5, hairColor)
		face("Whisker", 0.2, 0.46, 0.14, -0.46, 4.42, -0.5, hairColor)
	elseif beard == "moustache" then
		face("Moustache", 0.62, 0.12, 0.12, 0, 4.44, -0.64, hairColor)
	elseif beard == "short" then
		face("Moustache", 0.56, 0.1, 0.1, 0, 4.44, -0.64, hairColor)
		face("Beard", 0.94, 0.38, 0.24, 0, 4.16, -0.52, hairColor)
	elseif beard == "full" then
		face("Moustache", 0.66, 0.14, 0.14, 0, 4.44, -0.66, hairColor)
		face("Beard", 1.1, 0.5, 0.34, 0, 4.14, -0.5, hairColor)
		face("BeardPoint", 0.72, 0.5, 0.26, 0, 3.74, -0.58 * depth, hairColor)
	end
	return model
end

-- Lights a ViewportFrame so the parts read as solid shapes, and gives it a camera.
function CharacterFigure.stage(viewport: ViewportFrame, position: Vector3, target: Vector3, fieldOfView: number)
	viewport.Ambient = Color3.fromRGB(150, 140, 130)
	viewport.LightColor = Color3.fromRGB(255, 244, 224)
	viewport.LightDirection = Vector3.new(-0.4, -0.7, 0.6) -- from above, in front
	local camera = Instance.new("Camera")
	camera.FieldOfView = fieldOfView
	camera.CFrame = CFrame.lookAt(position, target)
	camera.Parent = viewport
	viewport.CurrentCamera = camera
end

-- The figure in a ViewportFrame named `Figure_<id>`; `props` are its GUI properties.
function CharacterFigure.view(character: { [string]: any }, now: GameTypes.Date, props: { [string]: any }): GuiObject
	local ok, result = pcall(CharacterFigure.model, character, now)
	if not ok then
		warn(`[IronThrone][UI] figure of '{character.id}' could not be built: {result}`)
		local size = props.Size or UDim2.fromScale(1, 1)
		local crest = SigilView.new(character.houseId, { size = size, parent = props.Parent })
		for key, value in props do
			if key ~= "Parent" and key ~= "Size" then
				(crest :: any)[key] = value
			end
		end
		return crest
	end
	local viewport = UI.create("ViewportFrame", { Name = `Figure_{character.id}`, BackgroundTransparency = 1, BorderSizePixel = 0 }) :: ViewportFrame
	CharacterFigure.stage(viewport, CharacterFigure.CameraPosition, CharacterFigure.CameraTarget, FIELD_OF_VIEW)
	result.Parent = viewport
	for key, value in props do
		(viewport :: any)[key] = value
	end
	return viewport
end

return CharacterFigure
