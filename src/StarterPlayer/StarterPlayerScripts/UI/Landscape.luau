--!strict
--[[
	Landscape — the country behind a lord on the opening screen, built from plain parts: snow and
	pines, peaks, crags, water, dunes. A lord stands at the origin facing -Z; the land spreads out
	behind (+Z). Spots are fixed, so a region always looks the same.
]]

local Landscape = {}

type Look = {
	sky: { Color3 }, -- top, horizon
	ground: Color3,
	land: Color3, -- hills, peaks, crags or dunes
	shape: "hills" | "peaks" | "crags" | "dunes",
	trees: Color3?,
	pines: boolean?,
	water: Color3?,
	cap: Color3?, -- snow on the peaks
}

local rgb = Color3.fromRGB
local SNOW = rgb(236, 240, 244)

local LOOKS: { [string]: Look } = {
	north = { sky = { rgb(104, 120, 140), rgb(205, 214, 222) }, ground = SNOW, land = rgb(212, 220, 228), shape = "hills", trees = rgb(48, 72, 60), pines = true },
	vale = { sky = { rgb(92, 138, 190), rgb(206, 226, 240) }, ground = rgb(116, 140, 94), land = rgb(124, 130, 142), shape = "peaks", cap = SNOW, trees = rgb(52, 82, 58), pines = true },
	riverlands = { sky = { rgb(100, 146, 196), rgb(214, 228, 232) }, ground = rgb(124, 154, 90), land = rgb(108, 142, 82), shape = "hills", trees = rgb(68, 104, 56), water = rgb(88, 130, 168) },
	iron_islands = { sky = { rgb(74, 82, 94), rgb(150, 158, 166) }, ground = rgb(94, 96, 92), land = rgb(78, 80, 84), shape = "crags", water = rgb(54, 76, 92) },
	westerlands = { sky = { rgb(132, 140, 176), rgb(240, 206, 160) }, ground = rgb(158, 138, 90), land = rgb(148, 108, 76), shape = "peaks", trees = rgb(96, 110, 60) },
	reach = { sky = { rgb(92, 150, 214), rgb(220, 236, 236) }, ground = rgb(176, 176, 88), land = rgb(146, 172, 76), shape = "hills", trees = rgb(82, 126, 46) },
	stormlands = { sky = { rgb(56, 62, 80), rgb(136, 144, 158) }, ground = rgb(80, 100, 64), land = rgb(64, 90, 62), shape = "hills", trees = rgb(40, 62, 42) },
	crownlands = { sky = { rgb(110, 144, 186), rgb(232, 220, 196) }, ground = rgb(166, 156, 106), land = rgb(136, 146, 96), shape = "hills", water = rgb(80, 120, 156) },
	dorne = { sky = { rgb(214, 132, 82), rgb(250, 222, 164) }, ground = rgb(224, 186, 118), land = rgb(210, 164, 98), shape = "dunes" },
}

local function look(regionId: string): Look
	return LOOKS[regionId] or LOOKS.crownlands
end

function Landscape.sky(regionId: string): ColorSequence
	local sky = look(regionId).sky
	return ColorSequence.new(sky[1], sky[2])
end

local function block(parent: Instance, className: string, size: Vector3, cframe: CFrame, color: Color3): BasePart
	local piece = Instance.new(className) :: BasePart
	piece.Anchored = true
	piece.CanCollide = false
	piece.CastShadow = false
	piece.Material = Enum.Material.SmoothPlastic
	piece.Size = size
	piece.CFrame = cframe
	piece.Color = color
	piece.Parent = parent
	return piece
end

-- A squashed ball: hills, dunes and round tree crowns.
local function mound(parent: Instance, size: Vector3, at: Vector3, color: Color3)
	local piece = block(parent, "Part", size, CFrame.new(at), color)
	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.Sphere
	mesh.Parent = piece
end

-- A triangle standing on `base`, as two wedges back to back.
local function triangle(parent: Instance, x: number, base: number, z: number, width: number, height: number, depth: number, color: Color3)
	local size = Vector3.new(depth, height, width / 2)
	block(parent, "WedgePart", size, CFrame.new(x - width / 4, base + height / 2, z) * CFrame.Angles(0, math.rad(90), 0), color)
	block(parent, "WedgePart", size, CFrame.new(x + width / 4, base + height / 2, z) * CFrame.Angles(0, math.rad(-90), 0), color)
end

-- A mountain, its top third capped with snow where the region has it.
local function peak(parent: Instance, x: number, z: number, width: number, height: number, color: Color3, cap: Color3?)
	triangle(parent, x, 0, z, width, height, 3, color)
	if cap then
		triangle(parent, x, height * 0.66, z, width * 0.34, height * 0.34, 3.2, cap)
	end
end

local function tree(parent: Instance, x: number, z: number, size: number, leaves: Color3, pine: boolean)
	block(parent, "Part", Vector3.new(0.5, 1.6, 0.5) * size, CFrame.new(x, 0.8 * size, z), rgb(84, 62, 44))
	if pine then
		for tier = 1, 3 do
			local wide = (3.2 - tier * 0.7) * size
			triangle(parent, x, (0.5 + tier * 0.9) * size, z, wide, 1.5 * size, wide * 0.7, leaves)
		end
	else
		mound(parent, Vector3.new(2.6, 2.4, 2.6) * size, Vector3.new(x, 2.4 * size, z), leaves)
	end
end

function Landscape.model(regionId: string): Model
	local style = look(regionId)
	local model = Instance.new("Model")
	model.Name = "Landscape"
	block(model, "Part", Vector3.new(120, 1, 70), CFrame.new(0, -0.5, 30), style.ground)
	local water = style.water
	if water then
		block(model, "Part", Vector3.new(120, 0.2, 12), CFrame.new(0, 0.02, 18), water)
	end

	-- { x, z, width, height } across the horizon.
	local spots = { { -26, 40, 26, 11 }, { -8, 46, 30, 15 }, { 12, 42, 24, 10 }, { 28, 48, 30, 14 }, { -40, 50, 28, 13 } }
	for index, spot in spots do
		local x, z, width, height = spot[1], spot[2], spot[3], spot[4]
		if style.shape == "peaks" then
			peak(model, x, z, width * 0.8, height, style.land, style.cap)
		elseif style.shape == "crags" then
			local tilt = math.rad(if index % 2 == 0 then 14 else -11)
			block(model, "Part", Vector3.new(width * 0.34, height * 1.3, 6), CFrame.new(x, height * 0.35, z) * CFrame.Angles(0, tilt, tilt), style.land)
			block(model, "Part", Vector3.new(width * 0.22, height * 0.8, 5), CFrame.new(x + width * 0.22, height * 0.22, z - 2) * CFrame.Angles(0, -tilt, -tilt), style.land)
		else
			local squash = if style.shape == "dunes" then 0.55 else 1
			mound(model, Vector3.new(width, height * squash, 12), Vector3.new(x, 0, z), style.land)
		end
	end

	local trees = style.trees
	if trees then
		for _, spot in { { -9, 9, 1 }, { -13, 14, 1.3 }, { -18, 24, 1.1 }, { 10, 11, 1.1 }, { 16, 19, 1.4 }, { 7, 28, 0.9 }, { -6, 27, 0.9 } } do
			tree(model, spot[1], spot[2], spot[3], trees, style.pines == true)
		end
	end
	return model
end

return Landscape
