--!strict
--[[
	AvatarService — builds the characters that are shown as real avatars (CharacterAvatars) into
	ReplicatedStorage.CharacterAvatars, where clients copy them from.

	The rulers are built at the start; anyone else when a client first asks. Loading needs Roblox's
	catalogue, so each outfit is tried twice; if an item will not load, the character is built in
	plain Roblox clothes instead (CharacterAvatars.wardrobes). If even that fails, clients show the
	house crest and a later request tries again.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local CharacterAvatars = require(ReplicatedStorage.Shared.Data.Characters.CharacterAvatars)
local CharacterLooks = require(ReplicatedStorage.Shared.Data.Characters.CharacterLooks)
local Content = require(ReplicatedStorage.Shared.Data.Content)

local AvatarService = {}
AvatarService.retryDelay = 3 -- seconds before an outfit is tried again
AvatarService.cooldown = 60 -- seconds after a total failure before a request tries again

local claimed: { [string]: boolean } = {} -- building or built
local retryAt: { [string]: number } = {}

-- The accessory types CharacterAvatars uses.
local ACCESSORY: { [string]: Enum.AccessoryType } = {
	Hair = Enum.AccessoryType.Hair,
	Face = Enum.AccessoryType.Face,
	Eyebrow = Enum.AccessoryType.Eyebrow,
	Neck = Enum.AccessoryType.Neck,
	Shoulder = Enum.AccessoryType.Shoulder,
	Back = Enum.AccessoryType.Back,
	Jacket = Enum.AccessoryType.Jacket,
	Shirt = Enum.AccessoryType.Shirt,
	Sweater = Enum.AccessoryType.Sweater,
	Pants = Enum.AccessoryType.Pants,
	DressSkirt = Enum.AccessoryType.DressSkirt,
	LeftShoe = Enum.AccessoryType.LeftShoe,
	RightShoe = Enum.AccessoryType.RightShoe,
}

local function describe(characterId: string, items: { CharacterAvatars.Item }): HumanoidDescription
	local description = Instance.new("HumanoidDescription")
	local worn = {}
	for _, item in items do
		if CharacterAvatars.BodyParts[item.kind] then
			(description :: any)[item.kind] = item.id
		else
			table.insert(worn, {
				AssetId = item.id,
				AccessoryType = assert(ACCESSORY[item.kind], `unknown accessory type '{item.kind}'`),
				IsLayered = item.order ~= nil,
				Order = item.order,
			})
		end
	end
	description:SetAccessories(worn, true)

	local rgb = CharacterAvatars.SkinTones[CharacterLooks[characterId].skin]
	local skin = Color3.fromRGB(rgb[1], rgb[2], rgb[3])
	description.HeadColor = skin
	description.TorsoColor = skin
	description.LeftArmColor = skin
	description.RightArmColor = skin
	description.LeftLegColor = skin
	description.RightLegColor = skin

	local scales = CharacterAvatars.Characters[characterId].scales
	description.HeightScale = scales.height
	description.WidthScale = scales.width
	description.DepthScale = scales.depth
	description.HeadScale = scales.head
	description.BodyTypeScale = scales.bodyType
	description.ProportionScale = scales.proportion
	return description
end

-- How many of `items` the built model does not carry: Roblox may leave off one it cannot load.
-- Eyebrows are not counted: they belong to the face and may not show as an accessory of their own.
local function leftOff(model: Instance, items: { CharacterAvatars.Item }): number
	local wanted, worn = 0, 0
	for _, item in items do
		if not CharacterAvatars.BodyParts[item.kind] and item.kind ~= "Eyebrow" then
			wanted += 1
		end
	end
	for _, child in model:GetChildren() do
		if child:IsA("Accessory") and (child :: Accessory).AccessoryType ~= Enum.AccessoryType.Eyebrow then
			worn += 1
		end
	end
	return math.max(wanted - worn, 0)
end

-- `lastChance`: a model short of a piece is better than none.
local function create(characterId: string, items: { CharacterAvatars.Item }, lastChance: boolean): (Model?, string?)
	local ok, result = pcall(function()
		return Players:CreateHumanoidModelFromDescriptionAsync(describe(characterId, items), Enum.HumanoidRigType.R15)
	end)
	if not ok then
		return nil, tostring(result)
	end
	local short = leftOff(result, items)
	if short == 0 then
		return result, nil
	elseif lastChance then
		warn(`[IronThrone][Avatars] '{characterId}' is shown without {short} item(s) that would not load`)
		return result, nil
	end
	result:Destroy()
	return nil, `{short} item(s) were left off`
end

local function build(characterId: string)
	local outfits = CharacterAvatars.wardrobes(characterId)
	for outfit, items in outfits do
		for attempt = 1, 2 do
			local model, problem = create(characterId, items, outfit == #outfits and attempt == 2)
			if model then
				model.Name = characterId
				-- A model does not reach players in one piece: this tells them what a whole one holds.
				local parts = 0
				for _, piece in model:GetDescendants() do
					if piece:IsA("BasePart") then
						parts += 1
					end
				end
				model:SetAttribute("Parts", parts)
				model.Parent = ReplicatedStorage:WaitForChild("CharacterAvatars")
				return
			end
			warn(`[IronThrone][Avatars] '{characterId}' could not be built (outfit {outfit}, try {attempt}): {problem}`)
			if attempt == 1 then
				task.wait(AvatarService.retryDelay)
			end
		end
	end
	claimed[characterId] = nil
	retryAt[characterId] = os.clock() + AvatarService.cooldown
end

-- Builds a character's avatar unless it is built or being built. Safe to call with anything a
-- client sends.
function AvatarService.request(characterId: any)
	if type(characterId) ~= "string" or CharacterAvatars.Characters[characterId] == nil then
		return
	end
	if claimed[characterId] or os.clock() < (retryAt[characterId] or 0) then
		return
	end
	claimed[characterId] = true
	task.spawn(build, characterId)
end

function AvatarService.start()
	local bookmark = assert(Content.getBookmark(GameConfig.DefaultBookmarkId), "no default bookmark")
	for _, house in bookmark.houses do
		AvatarService.request(house.rulerId)
	end
end

return AvatarService
