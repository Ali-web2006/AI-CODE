--!strict
--[[
	PaintedLand — painted pictures of the land, shown zoomed in on the Houses and Terrain maps.
	Far pictures (2 pixels per map unit) cover the whole map and always lie underneath; close ones
	(6.4 per unit) go on top once the far ones would look soft. Of the close ones only those on
	screen and one picture around are loaded. A picture shows once Roblox has loaded it, so today's
	land shows until then, and wherever a picture has no id.
]]

local ContentProvider = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MapData = require(ReplicatedStorage.Shared.Data.World.MapData)
local MapConfig = require(script.Parent.MapConfig)
local UI = require(script.Parent.UIComponents)

local PaintedLand = {}

-- Roblox image ids by season and picture name. A new season is one more table here and its name in
-- MapConfig.Paint.Season; a picture with no id shows today's land.
PaintedLand.Ids = {
	summer = {
		land_summer_far_r1_c1 = 85590749992151, land_summer_far_r1_c2 = 129833484162574,
		land_summer_far_r2_c1 = 89798070244477, land_summer_far_r2_c2 = 113501526381479,
		land_summer_far_r3_c1 = 93926540133336, land_summer_far_r3_c2 = 116756157743797,
		land_summer_far_r4_c1 = 72099946691570, land_summer_far_r4_c2 = 122816133252454,
		land_summer_r01_c1 = 110595709051557, land_summer_r01_c2 = 83054827783468, land_summer_r01_c3 = 110885984167331,
		land_summer_r01_c4 = 91719723783300, land_summer_r01_c5 = 75092296394838, land_summer_r01_c6 = 127299545001940,
		land_summer_r02_c1 = 114508319293778, land_summer_r02_c2 = 136218038391587, land_summer_r02_c3 = 112722286777142,
		land_summer_r02_c4 = 132191946520640, land_summer_r02_c5 = 71691635197609, land_summer_r02_c6 = 118738622153719,
		land_summer_r03_c1 = 110966915539913, land_summer_r03_c2 = 118797750521868, land_summer_r03_c3 = 94316630798701,
		land_summer_r03_c4 = 100133245310622, land_summer_r03_c5 = 77881895399316, land_summer_r03_c6 = 94517485412088,
		land_summer_r04_c1 = 129694206573545, land_summer_r04_c2 = 81195990643206, land_summer_r04_c3 = 129715757247061,
		land_summer_r04_c4 = 111512375576858, land_summer_r04_c5 = 138430708395911, land_summer_r04_c6 = 121595809080822,
		land_summer_r05_c1 = 140328709270379, land_summer_r05_c2 = 124353776211188, land_summer_r05_c3 = 138194393339938,
		land_summer_r05_c4 = 99277362208482, land_summer_r05_c5 = 109224423027389, land_summer_r05_c6 = 93305578686664,
		land_summer_r06_c1 = 75896818089476, land_summer_r06_c2 = 135576072858052, land_summer_r06_c3 = 88816458195497,
		land_summer_r06_c4 = 105487838262069, land_summer_r06_c5 = 126538027244085, land_summer_r06_c6 = 137866445461911,
		land_summer_r07_c1 = 98068348765036, land_summer_r07_c2 = 98406830613286, land_summer_r07_c3 = 111621773520361,
		land_summer_r07_c4 = 121623703776806, land_summer_r07_c5 = 118010728731818, land_summer_r07_c6 = 116080777915995,
		land_summer_r08_c1 = 103813176620087, land_summer_r08_c2 = 136143492310281, land_summer_r08_c3 = 136921923308911,
		land_summer_r08_c4 = 93549897626062, land_summer_r08_c5 = 111325612614761, land_summer_r08_c6 = 101335265189532,
		land_summer_r09_c1 = 133358103247645, land_summer_r09_c2 = 93340126218572, land_summer_r09_c3 = 77500809660872,
		land_summer_r09_c4 = 121870935765139, land_summer_r09_c5 = 121646156423931, land_summer_r09_c6 = 102777130617097,
		land_summer_r10_c1 = 80092950050553, land_summer_r10_c2 = 119303672337343, land_summer_r10_c3 = 73568265101202,
		land_summer_r10_c4 = 130382381337907, land_summer_r10_c5 = 120943931832282, land_summer_r10_c6 = 104409448888605,
		land_summer_r11_c1 = 72248484440954, land_summer_r11_c2 = 83435834265441, land_summer_r11_c3 = 102630340983353,
		land_summer_r11_c4 = 131114423058892, land_summer_r11_c5 = 100992186512133, land_summer_r11_c6 = 118882559390818,
		land_summer_r12_c1 = 75969729867076, land_summer_r12_c2 = 138217969533853, land_summer_r12_c3 = 86429028024795,
		land_summer_r12_c4 = 90340277180185, land_summer_r12_c5 = 96452227408057, land_summer_r12_c6 = 74063049948949,
	},
} :: { [string]: { [string]: number } }

-- The two sets: their pictures' names and where they lie (the first one's top left corner, the step
-- to the next and the side, in map units), as delivered with the pictures (pictures.csv).
local SETS = {
	{ close = false, name = "land_%s_far_r%d_c%d", rows = 4, columns = 2, x = -20, y = -20, step = 510, size = 512 },
	{ close = true, name = "land_%s_r%02d_c%d", rows = 12, columns = 6, x = 56.25, y = -3.125, step = 158.75, size = 160 },
}
-- A close picture is loaded within LOAD of its own side of the screen and let go beyond KEEP, or
-- when the close ones are not shown: each is a 1024-pixel image, about 4 MB of a phone's memory.
local LOAD, KEEP = 1, 1.5
local RETRY = 15 -- seconds before a picture that failed to load is asked for again

type Picture = { name: string, close: boolean, x: number, y: number, size: number, label: ImageLabel?, failedAt: number? }

local pictures: { Picture } = {}
local farLayer: Frame
local closeLayer: Frame

local function request(picture: Picture)
	if picture.label or (picture.failedAt and os.clock() - picture.failedAt < RETRY) then
		return
	end
	local ids = PaintedLand.Ids[MapConfig.Paint.Season]
	local id = ids and ids[picture.name]
	if not id then
		return
	end
	local label = UI.create("ImageLabel", {
		Name = picture.name,
		Position = UDim2.fromScale(picture.x / MapData.width, picture.y / MapData.height),
		Size = UDim2.fromScale(picture.size / MapData.width, picture.size / MapData.height),
		BackgroundTransparency = 1,
		Image = string.format("rbxassetid://%d", id),
		Visible = false,
		Parent = if picture.close then closeLayer else farLayer,
	})
	picture.label = label
	task.spawn(function()
		local loaded = false
		pcall(function()
			ContentProvider:PreloadAsync({ label }, function(_, status)
				loaded = status == Enum.AssetFetchStatus.Success
			end)
		end)
		if picture.label ~= label then
			return -- let go while it was loading
		end
		if loaded or label.IsLoaded then
			label.Visible = true
		else
			picture.label, picture.failedAt = nil, os.clock()
			label:Destroy()
		end
	end)
end

-- Makes the two picture layers inside `parent` (a map-sized frame) and starts on the far pictures.
function PaintedLand.mount(parent: Frame)
	farLayer = UI.create("Frame", { Name = "FarPictures", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 1, Parent = parent })
	closeLayer = UI.create("Frame", { Name = "ClosePictures", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 2, Parent = parent })
	table.clear(pictures)
	for _, set in SETS do
		for row = 1, set.rows do
			for column = 1, set.columns do
				local picture: Picture = {
					name = string.format(set.name, MapConfig.Paint.Season, row, column),
					close = set.close,
					x = set.x + (column - 1) * set.step,
					y = set.y + (row - 1) * set.step,
					size = set.size,
				}
				table.insert(pictures, picture)
				if not set.close then
					request(picture)
				end
			end
		end
	end
end

-- The map rectangle on screen and its screen pixels per map unit: loads what is needed there.
function PaintedLand.update(minX: number, minY: number, maxX: number, maxY: number, pixelsPerUnit: number)
	local close = pixelsPerUnit >= MapConfig.Paint.CloseFrom
	closeLayer.Visible = close
	for _, picture in pictures do
		local function within(margin: number): boolean
			local side = picture.size * margin
			return picture.x < maxX + side and picture.x + picture.size > minX - side
				and picture.y < maxY + side and picture.y + picture.size > minY - side
		end
		local label = picture.label
		if not picture.close or (close and within(LOAD)) then
			request(picture)
		elseif label and not (close and within(KEEP)) then
			picture.label = nil
			label:Destroy()
		end
	end
end

-- The painting is not on show: lets go of the close pictures.
function PaintedLand.release()
	PaintedLand.update(0, 0, 0, 0, 0)
end

return PaintedLand
