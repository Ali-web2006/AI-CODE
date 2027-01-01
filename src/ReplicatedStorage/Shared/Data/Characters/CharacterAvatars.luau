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
	female: boolean?,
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

local MAN: { Item } = {
	{ id = 86500008, kind = "Torso", name = "Man Torso", creator = "Roblox" },
	{ id = 86500054, kind = "LeftArm", name = "Man Left Arm", creator = "Roblox" },
	{ id = 86500036, kind = "RightArm", name = "Man Right Arm", creator = "Roblox" },
	{ id = 86500064, kind = "LeftLeg", name = "Man Left Leg", creator = "Roblox" },
	{ id = 86500078, kind = "RightLeg", name = "Man Right Leg", creator = "Roblox" },
}
local WOMAN: { Item } = {
	{ id = 86499666, kind = "Torso", name = "Woman Torso", creator = "Roblox" },
	{ id = 86499716, kind = "LeftArm", name = "Woman Left Arm", creator = "Roblox" },
	{ id = 86499698, kind = "RightArm", name = "Woman Right Arm", creator = "Roblox" },
	{ id = 86499753, kind = "LeftLeg", name = "Woman Left Leg", creator = "Roblox" },
	{ id = 86499793, kind = "RightLeg", name = "Woman Right Leg", creator = "Roblox" },
}
local function join(...: { Item }): { Item }
	local all = {}
	for _, list in { ... } do
		for _, item in list do
			table.insert(all, item)
		end
	end
	return all
end

local MAN_FACE: { Item } = {
	{ id = 10725826963, kind = "Head", name = "Man Face - Head", creator = "Roblox" },
	{ id = 10725837187, kind = "Eyebrow", name = "Man Face - Brows", creator = "Roblox", order = 1 },
}
local WOMAN_FACE: { Item } = {
	{ id = 10725626210, kind = "Head", name = "Woman Face - Head", creator = "Roblox" },
	{ id = 10725634831, kind = "Eyebrow", name = "Woman Face - Brows", creator = "Roblox", order = 1 },
}

-- Plain clothes, every piece made by Roblox: what someone wears when their own will not load.
CharacterAvatars.Plain = {
	male = {
		body = join(MAN, MAN_FACE),
		clothes = {
			{ id = 9240758221, kind = "Sweater", name = "Knit Sweater - Gray", creator = "Roblox", order = 6 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		} :: { Item },
	},
	female = {
		body = join(WOMAN, WOMAN_FACE),
		clothes = {
			{ id = 6984769289, kind = "Sweater", name = "Knit Sweater - Beige", creator = "Roblox", order = 6 },
			{ id = 7192696851, kind = "DressSkirt", name = "Long Ruffle Skirt - Red", creator = "Roblox", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		} :: { Item },
	},
}

CharacterAvatars.Characters = {
	eddard_stark = { -- Long brown hair, a short beard, a dark leather doublet and a grey fur cloak.
		scales = { height = 1, width = 1, depth = 1, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, MAN_FACE, {
			{ id = 7193448258, kind = "Hair", name = "Wavy Middle Part - Brown", creator = "Roblox" },
			{ id = 135328208883054, kind = "Face", name = "Brown Beard", creator = "Domus Cygni", beard = true },
			{ id = 116771838823534, kind = "Jacket", name = "Medieval Black Leather Jacket", creator = "Aspectro Clothing", order = 5 },
			{ id = 122550688076466, kind = "Back", name = "fluffy chained grey fur cloak cape", creator = "plàtan" },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		}),
	},
	tywin_lannister = { -- Shaved head, golden side-whiskers, a long crimson coat worked in gold.
		scales = { height = 1.04, width = 1, depth = 1, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 139768455222826, kind = "Head", name = "Handsome Man (Man) - Dynamic Head", creator = "42ider" } }, {
			{ id = 7873206710, kind = "Face", name = "Blonde Mutton Chops", creator = "TheShipArchitect", beard = true },
			{ id = 102721857122156, kind = "Jacket", name = "Red and gold noble monarch coat", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		}),
	},
	robert_baratheon = { -- Big and heavy: short black hair, a full beard, a black and gold doublet.
		scales = { height = 1.05, width = 1.2, depth = 1.2, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, MAN_FACE, {
			{ id = 9243992729, kind = "Hair", name = "Short and Sleek - Black", creator = "Roblox" },
			{ id = 17813924897, kind = "Face", name = "Full Beard [BLACK]", creator = "Midnight Customs", beard = true },
			{ id = 134796982311465, kind = "Jacket", name = "Black & Gold Embroidered prince jacket", creator = "Blue infinity studios", order = 5 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		}),
	},
	mace_tyrell = { -- Heavy, curly brown hair and beard, a green and gold doublet.
		scales = { height = 0.99, width = 1.2, depth = 1.22, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 104933332970527, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } }, {
			{ id = 9244137452, kind = "Hair", name = "Short Curls - Cool Brown", creator = "Roblox" },
			{ id = 90217374955580, kind = "Face", name = "Brown Beard", creator = "KILLA.", beard = true },
			{ id = 109973384282379, kind = "Jacket", name = "Emerald Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		}),
	},
	doran_martell = { -- Heavy, short grey hair and beard, a pale robe under an orange cape.
		scales = { height = 0.97, width = 1.16, depth = 1.18, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 96357449027650, kind = "Head", name = "Handsome Man - Brown (Man) - Dynamic Head", creator = "42ider" } }, {
			{ id = 88453860494679, kind = "Hair", name = "Grey Relaxed Wall Street Side Part", creator = "Crooner" },
			{ id = 90919239001891, kind = "Face", name = "Grey Beard", creator = "Innovare Global", beard = true },
			{ id = 99623534437281, kind = "Jacket", name = "White and gold noble monarch coat", creator = "Blue infinity studios", order = 5 },
			{ id = 7826615196, kind = "Back", name = "Orange Royal Cape", creator = "Voidwoods" },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		}),
	},
	jon_arryn = { -- White hair and short white beard, a sky-blue tunic trimmed in white.
		scales = { height = 1.01, width = 1, depth = 1, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 78243750228655, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } }, {
			{ id = 7062104408, kind = "Hair", name = "White Slicked back hair", creator = "Willowthedumb" },
			{ id = 97669014490304, kind = "Face", name = "grey grandpa beard", creator = "WhoseTrade", beard = true },
			{ id = 82947303112753, kind = "Jacket", name = "Ice blue Winter ranger fur tunic", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		}),
	},
	hoster_tully = { -- Old, grey hair and full beard, a blue coat and a red cape.
		scales = { height = 1, width = 0.98, depth = 1, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 87480203914964, kind = "Head", name = "Old Man Face - Dynamic Head", creator = "the most sigma bacon" } }, {
			{ id = 139529051223974, kind = "Hair", name = "Old Man Formal Hair Grey", creator = "Crooner" },
			{ id = 17813922288, kind = "Face", name = "Full Beard [GREY]", creator = "Midnight Customs", beard = true },
			{ id = 110053043869183, kind = "Jacket", name = "Blue and gold noble monarch coat", creator = "Blue infinity studios", order = 5 },
			{ id = 96466294218140, kind = "Back", name = "Red Medieval Cape", creator = "Smooths Medieval Fortress" },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		}),
	},
	balon_greyjoy = { -- Lean and grim, long grey hair and stubble, a black coat edged in gold.
		scales = { height = 1, width = 0.9, depth = 0.9, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 17343379770, kind = "Head", name = "Serious Man Head (Recolorable) - Dynamic Head", creator = "Superfixe" } }, {
			{ id = 137342192749534, kind = "Hair", name = "Old Man White Hair", creator = "Academy X" },
			{ id = 134598382948045, kind = "Face", name = "Beard Stubble w/ Moustache (Grey)", creator = "Z's UGC", beard = true },
			{ id = 114767163949269, kind = "Jacket", name = "Black Noble merchant coat", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		}),
	},
	walder_frey = { -- Small and old, bald with grey tufts, a blue cloaked doublet.
		scales = { height = 0.93, width = 0.88, depth = 0.9, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 84767188836438, kind = "Head", name = "Old Man Jenkins - Head", creator = "Roblox" } }, {
			{ id = 7611015444, kind = "Hair", name = "Gray Grandpa Balding Old Man Hair", creator = "DawsonDelRey" },
			{ id = 88398806809625, kind = "Jacket", name = "Blue Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		}),
	},
	roose_bolton = { -- Lean and pale, short dark hair, clean-shaven, a dark red cloaked doublet.
		scales = { height = 1.02, width = 0.9, depth = 0.92, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, { { id = 74342232329553, kind = "Head", name = "Majestic Man Stare Stern Serious Face - Head", creator = "Ernesto Studio" } }, {
			{ id = 6993758617, kind = "Hair", name = "Short and Sleek - Brown", creator = "Roblox" },
			{ id = 126270891991954, kind = "Jacket", name = "Burgundy Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		}),
	},
	cersei_lannister = { -- Long golden waves and a crimson gown worked in gold.
		female = true,
		scales = { height = 0.96, width = 0.92, depth = 0.94, head = 1, bodyType = 0, proportion = 0 },
		items = join(WOMAN, WOMAN_FACE, {
			{ id = 92010231136853, kind = "Hair", name = "Long Wavy Layered Blowout in Gold Yellow", creator = "raekaro" },
			{ id = 85123839746505, kind = "DressSkirt", name = "Red & gold dutchess of silence gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		}),
	},
} :: { [string]: Avatar }

-- Kinds that are clothes: swapped for plain ones when they will not load.
CharacterAvatars.Clothing = {
	Jacket = true, Sweater = true, Shirt = true, Pants = true, Shorts = true, DressSkirt = true,
	LeftShoe = true, RightShoe = true, Back = true, Neck = true, Shoulder = true, Front = true, Waist = true,
} :: { [string]: boolean }

-- What to build a character from, best first: as designed; their own face and hair in plain
-- clothes; and, should one of those be another maker's that will not load, only Roblox's items.
function CharacterAvatars.wardrobes(characterId: string): { { Item } }
	local avatar = CharacterAvatars.Characters[characterId]
	local plain = CharacterAvatars.Plain[if avatar.female then "female" else "male"]
	local person: { Item }, ownHair: { Item } = {}, {}
	for _, item in avatar.items do
		if not CharacterAvatars.Clothing[item.kind] then
			table.insert(person, item)
		end
		if (item.kind == "Hair" or item.kind == "Face") and item.creator == "Roblox" then
			table.insert(ownHair, item)
		end
	end
	return { avatar.items, join(person, plain.clothes), join(plain.body, ownHair, plain.clothes) }
end

return CharacterAvatars
