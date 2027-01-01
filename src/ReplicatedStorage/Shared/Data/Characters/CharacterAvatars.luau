--!strict
--[[
	CharacterAvatars — the characters shown as real Roblox R15 avatars instead of block figures.

	The server builds each one from a HumanoidDescription (Services/AvatarService) into
	ReplicatedStorage.CharacterAvatars; UI/CharacterFigure shows it. Every catalogue item is listed
	with its asset id, name and maker (also in ASSETS.md). The looks are our own: nothing here
	copies the show's actors or costumes.

	Plain data, so that headless tests can load it: no Roblox datatypes.
]]

export type Item = {
	id: number, -- catalogue asset id
	kind: string, -- an Enum.AccessoryType name, or a body part (see BodyParts)
	name: string,
	creator: string,
	beard: boolean?,
	order: number?, -- layered clothing only: lower is worn closer to the skin
}
export type Avatar = {
	items: { Item },
	scales: { height: number, width: number, depth: number, head: number, bodyType: number, proportion: number },
}

local CharacterAvatars = {}

-- Item kinds that replace part of the body rather than being worn.
CharacterAvatars.BodyParts = { Head = true, Torso = true, LeftArm = true, RightArm = true, LeftLeg = true, RightLeg = true } :: { [string]: boolean }

-- Roblox's own standing animation, the one player avatars use.
CharacterAvatars.IdleAnimation = "rbxassetid://507766388"

-- RGB, by CharacterLooks.skin; the block figures use the same.
CharacterAvatars.SkinTones = {
	pale = { 241, 214, 196 },
	fair = { 229, 188, 155 },
	tan = { 196, 149, 112 },
	olive = { 181, 137, 96 },
} :: { [string]: { number } }

CharacterAvatars.Characters = {
	eddard_stark = { -- Long brown hair, a short dark beard, a worn brown jacket and cape, dark trousers, boots.
		scales = { height = 1, width = 1, depth = 1, head = 1, bodyType = 0, proportion = 0 },
		items = {
			{ id = 10725826963, kind = "Head", name = "Man Face - Head", creator = "Roblox" },
			{ id = 10725837187, kind = "Eyebrow", name = "Man Face - Brows", creator = "Roblox", order = 1 },
			{ id = 86500008, kind = "Torso", name = "Man Torso", creator = "Roblox" },
			{ id = 86500054, kind = "LeftArm", name = "Man Left Arm", creator = "Roblox" },
			{ id = 86500036, kind = "RightArm", name = "Man Right Arm", creator = "Roblox" },
			{ id = 86500064, kind = "LeftLeg", name = "Man Left Leg", creator = "Roblox" },
			{ id = 86500078, kind = "RightLeg", name = "Man Right Leg", creator = "Roblox" },
			{ id = 7193448258, kind = "Hair", name = "Wavy Middle Part - Brown", creator = "Roblox" },
			{ id = 158066137, kind = "Face", name = "Andrew's Beard", creator = "Roblox", beard = true },
			{ id = 138595467981954, kind = "Jacket", name = "Brown Medieval Outlaw jacket", creator = "Blue infinity studios", order = 3 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 1 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 2 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 2 },
		},
	},
	cersei_lannister = { -- Long golden waves and a crimson gown worked in gold.
		scales = { height = 0.96, width = 0.92, depth = 0.94, head = 1, bodyType = 0, proportion = 0 },
		items = {
			{ id = 10725626210, kind = "Head", name = "Woman Face - Head", creator = "Roblox" },
			{ id = 10725634831, kind = "Eyebrow", name = "Woman Face - Brows", creator = "Roblox", order = 1 },
			{ id = 86499666, kind = "Torso", name = "Woman Torso", creator = "Roblox" },
			{ id = 86499716, kind = "LeftArm", name = "Woman Left Arm", creator = "Roblox" },
			{ id = 86499698, kind = "RightArm", name = "Woman Right Arm", creator = "Roblox" },
			{ id = 86499753, kind = "LeftLeg", name = "Woman Left Leg", creator = "Roblox" },
			{ id = 86499793, kind = "RightLeg", name = "Woman Right Leg", creator = "Roblox" },
			{ id = 92010231136853, kind = "Hair", name = "Long Wavy Layered Blowout in Gold Yellow", creator = "raekaro" },
			{ id = 85123839746505, kind = "DressSkirt", name = "Red & gold dutchess of silence gown", creator = "Blue infinity studios", order = 3 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 2 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 2 },
		},
	},
	robert_baratheon = { -- Big and heavy: short black hair, a full beard, a black and gold doublet.
		scales = { height = 1.05, width = 1.2, depth = 1.2, head = 1, bodyType = 0, proportion = 0 },
		items = {
			{ id = 10725826963, kind = "Head", name = "Man Face - Head", creator = "Roblox" },
			{ id = 10725837187, kind = "Eyebrow", name = "Man Face - Brows", creator = "Roblox", order = 1 },
			{ id = 86500008, kind = "Torso", name = "Man Torso", creator = "Roblox" },
			{ id = 86500054, kind = "LeftArm", name = "Man Left Arm", creator = "Roblox" },
			{ id = 86500036, kind = "RightArm", name = "Man Right Arm", creator = "Roblox" },
			{ id = 86500064, kind = "LeftLeg", name = "Man Left Leg", creator = "Roblox" },
			{ id = 86500078, kind = "RightLeg", name = "Man Right Leg", creator = "Roblox" },
			{ id = 9243992729, kind = "Hair", name = "Short and Sleek - Black", creator = "Roblox" },
			{ id = 17813924897, kind = "Face", name = "Full Beard [BLACK]", creator = "Midnight Customs", beard = true },
			{ id = 134796982311465, kind = "Jacket", name = "Black & Gold Embroidered prince jacket", creator = "Blue infinity studios", order = 3 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 1 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 2 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 2 },
		},
	},
} :: { [string]: Avatar }

return CharacterAvatars
