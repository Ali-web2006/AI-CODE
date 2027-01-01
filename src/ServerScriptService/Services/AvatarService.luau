--!strict
--[[
	AvatarService — builds the characters that are shown as real avatars (CharacterAvatars) into
	ReplicatedStorage.CharacterAvatars, where clients copy them from. Loading needs Roblox's
	catalogue, so a failed build is tried again; until then clients show the house crest.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CharacterAvatars = require(ReplicatedStorage.Shared.Data.Characters.CharacterAvatars)
local CharacterLooks = require(ReplicatedStorage.Shared.Data.Characters.CharacterLooks)

local AvatarService = {}

local ATTEMPTS = 3

-- The accessory types CharacterAvatars uses.
local ACCESSORY: { [string]: Enum.AccessoryType } = {
	Hair = Enum.AccessoryType.Hair,
	Face = Enum.AccessoryType.Face,
	Eyebrow = Enum.AccessoryType.Eyebrow,
	Jacket = Enum.AccessoryType.Jacket,
	Pants = Enum.AccessoryType.Pants,
	DressSkirt = Enum.AccessoryType.DressSkirt,
	LeftShoe = Enum.AccessoryType.LeftShoe,
	RightShoe = Enum.AccessoryType.RightShoe,
}

local function describe(characterId: string, avatar: CharacterAvatars.Avatar): HumanoidDescription
	local description = Instance.new("HumanoidDescription")
	local worn = {}
	for _, item in avatar.items do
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

	local scales = avatar.scales
	description.HeightScale = scales.height
	description.WidthScale = scales.width
	description.DepthScale = scales.depth
	description.HeadScale = scales.head
	description.BodyTypeScale = scales.bodyType
	description.ProportionScale = scales.proportion
	return description
end

local function build(characterId: string, avatar: CharacterAvatars.Avatar, folder: Instance)
	for attempt = 1, ATTEMPTS do
		local ok, result = pcall(function()
			return Players:CreateHumanoidModelFromDescriptionAsync(describe(characterId, avatar), Enum.HumanoidRigType.R15)
		end)
		if ok then
			result.Name = characterId
			result.Parent = folder
			return
		end
		warn(`[IronThrone][Avatars] '{characterId}' could not be built (try {attempt} of {ATTEMPTS}): {result}`)
		if attempt < ATTEMPTS then
			task.wait(5 * attempt)
		end
	end
end

function AvatarService.start()
	local folder = ReplicatedStorage:WaitForChild("CharacterAvatars")
	for characterId, avatar in CharacterAvatars.Characters do
		task.spawn(build, characterId, avatar, folder)
	end
end

return AvatarService
