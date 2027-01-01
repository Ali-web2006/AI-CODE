--!strict
--[[
	TerrainMarks — where the map's small terrain marks go and what they look like: peaks on
	mountains and hills, trees in forests, reeds in marsh, dune strokes on sand. It returns flat
	triangles (map units) that MapController draws once into the land tiles, so they cost nothing
	per frame. Placement is a fixed, slightly uneven grid, the same every run.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Content = require(ReplicatedStorage.Shared.Data.Content)
local MapData = require(ReplicatedStorage.Shared.Data.World.MapData)
local MapGrid = require(ReplicatedStorage.Shared.Rules.MapGrid)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)

local SPACING = 44 -- map units between marks
local CLEAR_OF_CASTLE = 30

type Shape = (x: number, y: number) -> { number }

local function peak(size: number): Shape
	return function(x, y)
		return { x - size / 2, y + size * 0.35, x, y - size * 0.45, x + size / 2, y + size * 0.35 }
	end
end

local function tree(x: number, y: number): { number }
	return {
		x - 5, y + 2, x, y - 8, x + 5, y + 2,
		x - 1, y + 2, x + 1, y + 2, x, y + 7,
	}
end

local function reeds(x: number, y: number): { number }
	return {
		x - 5, y + 4, x - 4, y - 3, x - 3, y + 4,
		x - 1, y + 4, x, y - 6, x + 1, y + 4,
		x + 3, y + 4, x + 4, y - 3, x + 5, y + 4,
	}
end

local function dune(x: number, y: number): { number }
	return {
		x - 9, y + 2, x, y - 3, x, y - 1,
		x, y - 3, x + 9, y + 2, x, y - 1,
	}
end

local function shapeOf(provinceId: string): Shape?
	local province = Content.provinces[provinceId]
	local terrainId = province.terrainId
	if terrainId == "mountains" then
		return peak(17)
	elseif terrainId == "hills" then
		return peak(10)
	elseif terrainId == "forest" then
		return tree
	elseif terrainId == "marsh" then
		return reeds
	elseif terrainId == "desert" or province.regionId == "dorne" then
		return dune
	end
	return nil
end

local TerrainMarks = {}

-- Every mark's triangles, as one flat list { x1, y1, x2, y2, x3, y3, ... }.
function TerrainMarks.triangles(): { number }
	local triangles: { number } = {}
	for row = 0, MapData.height // SPACING do
		for column = 0, MapData.width // SPACING do
			local uneven = (column * 7919 + row * 104729 + column * row * 31) % 10007
			local x = column * SPACING + (row % 2) * (SPACING / 2) + uneven % 25 - 12
			local y = row * SPACING + SPACING / 2 + (uneven // 25) % 25 - 12
			local provinceId = MapGrid.provinceAt(x, y)
			local shape = provinceId and shapeOf(provinceId)
			-- A mark stays inside its province and clear of the castle.
			if provinceId and shape and MapGrid.provinceAt(x - 9, y) == provinceId and MapGrid.provinceAt(x + 9, y) == provinceId then
				local cx, cy = MovementRules.castle(provinceId)
				if (x - cx) ^ 2 + (y - cy) ^ 2 > CLEAR_OF_CASTLE ^ 2 then
					for _, value in shape(x, y) do
						table.insert(triangles, value)
					end
				end
			end
		end
	end
	return triangles
end

return TerrainMarks
