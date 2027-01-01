--!strict
--[[
	CharacterAvatars — every character as a real Roblox R15 avatar.

	The server builds each one from a HumanoidDescription (Services/AvatarService) into
	ReplicatedStorage.CharacterAvatars; UI/CharacterFigure shows it. The rulers wear their own
	clothes; family members wear their house's man's, woman's or child's clothes (HouseOutfits),
	with their own face, hair and beard. Every catalogue item is listed with its asset id, name and
	maker (also in ASSETS.md). The looks are our own: nothing here copies the show's actors or
	costumes.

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
	house: string?, -- family members only: whose clothes, and which
	wears: string?,
	items: { Item },
	scales: { height: number, width: number, depth: number, head: number, bodyType: number, proportion: number },
}

local CharacterAvatars = {}

-- Item kinds that replace part of the body rather than being worn.
CharacterAvatars.BodyParts = { Head = true, Torso = true, LeftArm = true, RightArm = true, LeftLeg = true, RightLeg = true } :: { [string]: boolean }

-- Kinds that are clothes: swapped for plain ones when they will not load.
CharacterAvatars.Clothing = {
	Jacket = true, Sweater = true, Shirt = true, Pants = true, Shorts = true, DressSkirt = true,
	LeftShoe = true, RightShoe = true, Back = true, Neck = true, Shoulder = true, Front = true, Waist = true,
} :: { [string]: boolean }

-- Roblox's own standing animation, the one player avatars use.
CharacterAvatars.IdleAnimation = "rbxassetid://507766388"

-- RGB, by CharacterLooks.skin; the block figures use the same.
CharacterAvatars.SkinTones = {
	pale = { 241, 214, 196 },
	fair = { 229, 188, 155 },
	tan = { 196, 149, 112 },
	olive = { 181, 137, 96 },
} :: { [string]: { number } }

local function join(...: { Item }): { Item }
	local all = {}
	for _, list in { ... } do
		for _, item in list do
			table.insert(all, item)
		end
	end
	return all
end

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

local FACE: { [string]: { Item } } = {
	man = { { id = 10725826963, kind = "Head", name = "Man Face - Head", creator = "Roblox" }, { id = 10725837187, kind = "Eyebrow", name = "Man Face - Brows", creator = "Roblox", order = 1 } },
	woman = { { id = 10725626210, kind = "Head", name = "Woman Face - Head", creator = "Roblox" }, { id = 10725634831, kind = "Eyebrow", name = "Woman Face - Brows", creator = "Roblox", order = 1 } },
	greyGreen = { { id = 139768455222826, kind = "Head", name = "Handsome Man (Man) - Dynamic Head", creator = "42ider" } },
	brownEyes = { { id = 96357449027650, kind = "Head", name = "Handsome Man - Brown (Man) - Dynamic Head", creator = "42ider" } },
	softBrown = { { id = 104933332970527, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } },
	blue = { { id = 78243750228655, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } },
	teal = { { id = 83028305663569, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } },
	archedBlue = { { id = 121648333375545, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } },
	violet = { { id = 114055039290177, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } },
	pale = { { id = 120372002943474, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } },
	hazel = { { id = 136615017359638, kind = "Head", name = "Handsome Man - Dynamic Head", creator = "GLORY Works" } },
	serious = { { id = 17343379770, kind = "Head", name = "Serious Man Head (Recolorable) - Dynamic Head", creator = "Superfixe" } },
	stern = { { id = 74342232329553, kind = "Head", name = "Majestic Man Stare Stern Serious Face - Head", creator = "Ernesto Studio" } },
	oldMan = { { id = 87480203914964, kind = "Head", name = "Old Man Face - Dynamic Head", creator = "the most sigma bacon" } },
	jenkins = { { id = 84767188836438, kind = "Head", name = "Old Man Jenkins - Head", creator = "Roblox" } },
	sly = { { id = 75853796532602, kind = "Head", name = "Sly Guy Face - Head", creator = "Roblox" } },
	classicGirl = { { id = 11159990982, kind = "Head", name = "Classic Female Face - Head", creator = "Roblox" }, { id = 11160000497, kind = "Eyebrow", name = "Classic Female Face - Eyebrow", creator = "Roblox", order = 1 } },
	classicBoy = { { id = 11180212350, kind = "Head", name = "Classic Male Face - Head", creator = "Roblox" }, { id = 11180217534, kind = "Eyebrow", name = "Classic Male Face - EyeBrow", creator = "Roblox", order = 1 } },
	friendly = { { id = 13692975981, kind = "Head", name = "Friendly Smile - Head", creator = "Roblox" }, { id = 13693016266, kind = "Eyebrow", name = "Friendly Smile - Brows", creator = "Roblox", order = 1 } },
	joyful = { { id = 12954264879, kind = "Head", name = "Joyful Smile - Head", creator = "Roblox" }, { id = 12954261247, kind = "Eyebrow", name = "Joyful Smile - Brows", creator = "Roblox", order = 1 } },
	winning = { { id = 11163789916, kind = "Head", name = "The Winning Smile - Head", creator = "Roblox" }, { id = 11163793818, kind = "Eyebrow", name = "The Winning Smile - Eyebrows", creator = "Roblox", order = 1 } },
	trusting = { { id = 128202565043011, kind = "Head", name = "Friendly Trusting Smile - Head", creator = "Roblox" } },
	disdain = { { id = 113844754653240, kind = "Head", name = "Lady Subtle Disdain Face - Dynamic Head", creator = "Underwórld" } },
	smiling = { { id = 120522348436929, kind = "Head", name = "Smiling Lady Face - Dynamic Head", creator = "Cloud Coalition" } },
	oldLady = { { id = 82969664256901, kind = "Head", name = "Classy Old Lady - Dynamic Head", creator = "unhoIygraiI" } },
}

local HAIR: { [string]: Item } = {
	bangsBrown = { id = 7193449810, kind = "Hair", name = "Straight Bangs - Brown", creator = "Roblox" },
	curlsBlonde = { id = 9244134513, kind = "Hair", name = "Short Curls - Blonde", creator = "Roblox" },
	princessBlonde = { id = 93589657356503, kind = "Hair", name = "princess long curly flowy hair bangs blonde", creator = "derpmeow" },
	wavyBlack = { id = 9244111257, kind = "Hair", name = "Wavy Middle Part - Black", creator = "Roblox" },
	buzzBlack = { id = 14022927544, kind = "Hair", name = "Black Buzz Cut", creator = "TRAGIC WEAR" },
	sleekBlack = { id = 9243992729, kind = "Hair", name = "Short and Sleek - Black", creator = "Roblox" },
	fringeBlonde = { id = 7193397693, kind = "Hair", name = "Short Fringe - Blonde", creator = "Roblox" },
	bangsBlack = { id = 6993754725, kind = "Hair", name = "Straight Bangs - Black", creator = "Roblox" },
	sleekBrown = { id = 6993758617, kind = "Hair", name = "Short and Sleek - Brown", creator = "Roblox" },
	sweptGrey = { id = 109329453999073, kind = "Hair", name = "Silver Waves | Swept Back Gray Hair", creator = "XyPMaQQ" },
	sideGrey = { id = 88453860494679, kind = "Hair", name = "Grey Relaxed Wall Street Side Part", creator = "Crooner" },
	sideBrown = { id = 7193419595, kind = "Hair", name = "Side Part - Brown", creator = "Roblox" },
	fringeBlack = { id = 7193401217, kind = "Hair", name = "Short Fringe - Black", creator = "Roblox" },
	sideBlack = { id = 9244021842, kind = "Hair", name = "Side Part - Black", creator = "Roblox" },
	fringeBrown = { id = 9243976603, kind = "Hair", name = "Short Fringe - Brown", creator = "Roblox" },
	ponytailBlack = { id = 7193442167, kind = "Hair", name = "Pony Tail - Black", creator = "Roblox" },
	sideBlonde = { id = 7193386173, kind = "Hair", name = "Side Part - Blonde", creator = "Roblox" },
	wavyBlonde = { id = 7193445686, kind = "Hair", name = "Wavy Middle Part - Blonde", creator = "Roblox" },
	buzzSandy = { id = 75707750799761, kind = "Hair", name = "Blonde Trecky Buzz Cut", creator = "byzoo" },
	sleekBlonde = { id = 9243987340, kind = "Hair", name = "Short and Sleek - Blonde", creator = "Roblox" },
	curlyBlack = { id = 125784110569268, kind = "Hair", name = "Long Curly Black Hair", creator = "plàtan" },
	longBlack = { id = 1772372988, kind = "Hair", name = "Black Long and Straight Hair", creator = "Roblox" },
	middleBlack = { id = 9244089488, kind = "Hair", name = "Medium Middle Part - Black", creator = "Roblox" },
	middleBrown = { id = 7193437847, kind = "Hair", name = "Medium Middle Part - Brown", creator = "Roblox" },
	curlsBlack = { id = 7193452166, kind = "Hair", name = "Short Curls - Black", creator = "Roblox" },
	ponytailBrown = { id = 9244097555, kind = "Hair", name = "Pony Tail - Brown", creator = "Roblox" },
	curlsRed = { id = 9244145658, kind = "Hair", name = "Short Curls - Red", creator = "Roblox" },
	fadeRed = { id = 9244014391, kind = "Hair", name = "Curly Fade - Red", creator = "Roblox" },
	wavyRed = { id = 9244114211, kind = "Hair", name = "Wavy Middle Part - Red", creator = "Roblox" },
	braidRed = { id = 7193455510, kind = "Hair", name = "Braided Hair - Red", creator = "Roblox" },
	sideRed = { id = 9244024443, kind = "Hair", name = "Side Part - Red", creator = "Roblox" },
	straightRed = { id = 9244122897, kind = "Hair", name = "Straight Bangs - Red", creator = "Roblox" },
	curlsBrown = { id = 9244137452, kind = "Hair", name = "Short Curls - Cool Brown", creator = "Roblox" },
	fadeBrown = { id = 9244010432, kind = "Hair", name = "Curly Fade - Brown", creator = "Roblox" },
	wavyBrown = { id = 7193448258, kind = "Hair", name = "Wavy Middle Part - Brown", creator = "Roblox" },
	bunGrey = { id = 104765022578937, kind = "Hair", name = "Low Messy Curly Bun Hair (Grey)", creator = "dollfit" },
	middleRed = { id = 9244091757, kind = "Hair", name = "Medium Middle Part - Red", creator = "Roblox" },
}

local BEARD: { [string]: Item } = {
	stubbleBlack = { id = 122697572218112, kind = "Face", name = "Beard Stubble w/ Moustache (Black)", creator = "Z's UGC", beard = true },
	stubbleGold = { id = 103038389930434, kind = "Face", name = "Beard Stubble w/ Moustache (Blonde)", creator = "Z's UGC", beard = true },
	stubbleGrey = { id = 134598382948045, kind = "Face", name = "Beard Stubble w/ Moustache (Grey)", creator = "Z's UGC", beard = true },
	shortBlack = { id = 13631090328, kind = "Face", name = "Black Full Trimmed Beard", creator = "The Barber Shoppe", beard = true },
	neatBlack = { id = 122529465337911, kind = "Face", name = "Full Black Beard", creator = "Optic Enhancements", beard = true },
	fullBlack = { id = 14148678801, kind = "Face", name = "1.0 Black Full Beard", creator = "Dankattsu", beard = true },
	fullBrown = { id = 17813913865, kind = "Face", name = "Full Beard [BROWN]", creator = "Midnight Customs", beard = true },
	fullDark = { id = 14079133867, kind = "Face", name = "1.0 Brown Full Beard", creator = "Dankattsu", beard = true },
	fullAuburn = { id = 97459363580465, kind = "Face", name = "Fluffy Curly Beard (Ginger)", creator = "Crusader Kings Official", beard = true },
	shortBrown = { id = 115357766809358, kind = "Face", name = "Brown Beard", creator = "House of gears", beard = true },
	shortDark = { id = 135328208883054, kind = "Face", name = "Brown Beard", creator = "Domus Cygni", beard = true },
	chinBrown = { id = 90217374955580, kind = "Face", name = "Brown Beard", creator = "KILLA.", beard = true },
	shortGrey = { id = 90919239001891, kind = "Face", name = "Grey Beard", creator = "Innovare Global", beard = true },
	shortSandy = { id = 124116342738743, kind = "Face", name = "Blonde Beard", creator = "Innovare Global", beard = true },
	moustache = { id = 987022351, kind = "Face", name = "Master of Disguise Mustache", creator = "Roblox", beard = true },
}

-- Plain clothes, every piece made by Roblox: what someone wears when their own will not load.
CharacterAvatars.Plain = {
	male = {
		face = FACE.man,
		clothes = {
			{ id = 9240758221, kind = "Sweater", name = "Knit Sweater - Gray", creator = "Roblox", order = 6 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		} :: { Item },
	},
	female = {
		face = FACE.woman,
		clothes = {
			{ id = 6984769289, kind = "Sweater", name = "Knit Sweater - Beige", creator = "Roblox", order = 6 },
			{ id = 7192696851, kind = "DressSkirt", name = "Long Ruffle Skirt - Red", creator = "Roblox", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		} :: { Item },
	},
}

-- Each house's clothes for its family members.
CharacterAvatars.HouseOutfits = {
	stark = {
		man = {
			{ id = 138595467981954, kind = "Jacket", name = "Brown Medieval Outlaw jacket", creator = "Blue infinity studios", order = 5 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 111824756081892, kind = "DressSkirt", name = "White & silver medieval gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 9240758221, kind = "Sweater", name = "Knit Sweater - Gray", creator = "Roblox", order = 6 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		},
	},
	lannister = {
		man = {
			{ id = 115169635998265, kind = "Jacket", name = "Burgundy & Gold Embroidered prince jacket", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 74479893449902, kind = "DressSkirt", name = "Red & gold lace princess gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044843668, kind = "LeftShoe", name = "Dress Shoes - Black - Left", creator = "Roblox", order = 3 },
			{ id = 8044852814, kind = "RightShoe", name = "Dress Shoes - Black - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 126270891991954, kind = "Jacket", name = "Burgundy Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
	},
	baratheon = {
		man = {
			{ id = 114357891133505, kind = "Jacket", name = "Black & Gold Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 140544890371810, kind = "DressSkirt", name = "Black and gold Royal princess gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044843668, kind = "LeftShoe", name = "Dress Shoes - Black - Left", creator = "Roblox", order = 3 },
			{ id = 8044852814, kind = "RightShoe", name = "Dress Shoes - Black - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 134796982311465, kind = "Jacket", name = "Black & Gold Embroidered prince jacket", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
	},
	tyrell = {
		man = {
			{ id = 125068365167159, kind = "Shirt", name = "Green Renaissance nobleman outfit", creator = "Blue infinity studios", order = 5 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 133438693439582, kind = "DressSkirt", name = "Green & silver medieval gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 109973384282379, kind = "Jacket", name = "Emerald Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		},
	},
	martell = {
		man = {
			{ id = 119998817095520, kind = "Jacket", name = "Jungle Brown Tunic", creator = "Aspectro Clothing", order = 5 },
			{ id = 7826615196, kind = "Back", name = "Orange Royal Cape", creator = "Voidwoods" },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 136644769038882, kind = "DressSkirt", name = "Orange dark witch gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 119998817095520, kind = "Jacket", name = "Jungle Brown Tunic", creator = "Aspectro Clothing", order = 5 },
			{ id = 7826615196, kind = "Back", name = "Orange Royal Cape", creator = "Voidwoods" },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		},
	},
	arryn = {
		man = {
			{ id = 99550656008218, kind = "Jacket", name = "White & Gold Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 106789473103016, kind = "DressSkirt", name = "Light blue Royal princess gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044843668, kind = "LeftShoe", name = "Dress Shoes - Black - Left", creator = "Roblox", order = 3 },
			{ id = 8044852814, kind = "RightShoe", name = "Dress Shoes - Black - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 82947303112753, kind = "Jacket", name = "Ice blue Winter ranger fur tunic", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		},
	},
	tully = {
		man = {
			{ id = 118187816878965, kind = "Jacket", name = "Blue Noble Doublet", creator = "Aspectro Clothing", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 107244306530636, kind = "DressSkirt", name = "Blue & silver medieval gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 118187816878965, kind = "Jacket", name = "Blue Noble Doublet", creator = "Aspectro Clothing", order = 5 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9542367726, kind = "LeftShoe", name = "Military Boots - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 9542376078, kind = "RightShoe", name = "Military Boots - Brown - Right", creator = "Roblox", order = 4 },
		},
	},
	greyjoy = {
		man = {
			{ id = 116771838823534, kind = "Jacket", name = "Medieval Black Leather Jacket", creator = "Aspectro Clothing", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 116771838823534, kind = "Jacket", name = "Medieval Black Leather Jacket", creator = "Aspectro Clothing", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 9240757332, kind = "Sweater", name = "Knit Sweater - Black", creator = "Roblox", order = 6 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
	},
	frey = {
		man = {
			{ id = 72483467851466, kind = "Jacket", name = "Blue Renaissance nobleman outfit", creator = "Blue infinity studios", order = 5 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 103119496696148, kind = "DressSkirt", name = "Black & silver medieval gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044843668, kind = "LeftShoe", name = "Dress Shoes - Black - Left", creator = "Roblox", order = 3 },
			{ id = 8044852814, kind = "RightShoe", name = "Dress Shoes - Black - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 9240758221, kind = "Sweater", name = "Knit Sweater - Gray", creator = "Roblox", order = 6 },
			{ id = 6984740059, kind = "Pants", name = "Cargo Pants - Brown", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		},
	},
	bolton = {
		man = {
			{ id = 98045528033595, kind = "Jacket", name = "Dark red Vampire Prince Coat", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
		woman = {
			{ id = 126174997913241, kind = "DressSkirt", name = "Pink & silver medieval gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044843668, kind = "LeftShoe", name = "Dress Shoes - Black - Left", creator = "Roblox", order = 3 },
			{ id = 8044852814, kind = "RightShoe", name = "Dress Shoes - Black - Right", creator = "Roblox", order = 4 },
		},
		child = {
			{ id = 6984771334, kind = "Sweater", name = "Knit Sweater - Pink", creator = "Roblox", order = 6 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		},
	},
} :: { [string]: { [string]: { Item } } }

local function scales(height: number, width: number, head: number?)
	return { height = height, width = width, depth = width, head = head or 1, bodyType = 0, proportion = 0 }
end

-- A family member: their own face, hair and beard over their house's clothes. A child keeps a
-- larger head for their size.
local function kin(house: string, wears: string, female: boolean, face: { Item }, own: { Item }, height: number, width: number): Avatar
	return {
		female = female,
		house = house,
		wears = wears,
		scales = scales(height, width, if wears == "child" then (1 + height) / 2 else 1),
		items = join(if female then WOMAN else MAN, face, own, CharacterAvatars.HouseOutfits[house][wears]),
	}
end

CharacterAvatars.Characters = {
	-- The ten rulers and Cersei, in their own clothes.
	eddard_stark = { -- Long brown hair, a short beard, a dark leather doublet and a grey fur cloak.
		scales = { height = 1, width = 1, depth = 1, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, FACE.man, {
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
		items = join(MAN, FACE.greyGreen, {
			{ id = 7873206710, kind = "Face", name = "Blonde Mutton Chops", creator = "TheShipArchitect", beard = true },
			{ id = 102721857122156, kind = "Jacket", name = "Red and gold noble monarch coat", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614836327, kind = "LeftShoe", name = "Military Boots - Black - Left", creator = "Roblox", order = 3 },
			{ id = 9614841343, kind = "RightShoe", name = "Military Boots - Black - Right", creator = "Roblox", order = 4 },
		}),
	},
	robert_baratheon = { -- Big and heavy: short black hair, a full beard, a black and gold doublet.
		scales = { height = 1.05, width = 1.2, depth = 1.2, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, FACE.man, {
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
		items = join(MAN, FACE.softBrown, {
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
		items = join(MAN, FACE.brownEyes, {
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
		items = join(MAN, FACE.blue, {
			{ id = 7062104408, kind = "Hair", name = "White Slicked back hair", creator = "Willowthedumb" },
			{ id = 17813927175, kind = "Face", name = "Full Beard [WHITE]", creator = "Midnight Customs", beard = true },
			{ id = 82947303112753, kind = "Jacket", name = "Ice blue Winter ranger fur tunic", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		}),
	},
	hoster_tully = { -- Old, grey hair and full beard, a blue coat and a red cape.
		scales = { height = 1, width = 0.98, depth = 1, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, FACE.oldMan, {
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
		items = join(MAN, FACE.serious, {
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
		items = join(MAN, FACE.jenkins, {
			{ id = 7611015444, kind = "Hair", name = "Gray Grandpa Balding Old Man Hair", creator = "DawsonDelRey" },
			{ id = 88398806809625, kind = "Jacket", name = "Blue Royal Prince Cape Doublet", creator = "Blue infinity studios", order = 5 },
			{ id = 9120251003, kind = "Pants", name = "Wetsuit Pants - Black", creator = "Roblox", order = 2 },
			{ id = 9614770900, kind = "LeftShoe", name = "Military Boots - Gray - Left", creator = "Roblox", order = 3 },
			{ id = 9614772565, kind = "RightShoe", name = "Military Boots - Gray - Right", creator = "Roblox", order = 4 },
		}),
	},
	roose_bolton = { -- Lean and pale, short dark hair, clean-shaven, a dark red cloaked doublet.
		scales = { height = 1.02, width = 0.9, depth = 0.92, head = 1, bodyType = 0, proportion = 0 },
		items = join(MAN, FACE.stern, {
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
		items = join(WOMAN, FACE.woman, {
			{ id = 92010231136853, kind = "Hair", name = "Long Wavy Layered Blowout in Gold Yellow", creator = "raekaro" },
			{ id = 85123839746505, kind = "DressSkirt", name = "Red & gold dutchess of silence gown", creator = "Blue infinity studios", order = 5 },
			{ id = 8044823721, kind = "LeftShoe", name = "Dress Shoes - Brown - Left", creator = "Roblox", order = 3 },
			{ id = 8044826993, kind = "RightShoe", name = "Dress Shoes - Brown - Right", creator = "Roblox", order = 4 },
		}),
	},

	-- Family members.
	rickard_stark = kin("stark", "man", false, FACE.serious, { HAIR.ponytailBrown, BEARD.fullDark }, 1.0, 1.0),
	benjen_stark = kin("stark", "man", false, FACE.stern, { HAIR.wavyBlack, BEARD.stubbleBlack }, 1.0, 0.9),
	robb_stark = kin("stark", "man", false, FACE.blue, { HAIR.fadeRed }, 0.93, 0.93),
	jon_snow = kin("stark", "man", false, FACE.man, { HAIR.curlsBlack }, 0.92, 0.84),
	sansa_stark = kin("stark", "child", true, FACE.classicGirl, { HAIR.wavyRed }, 0.86, 0.77),
	arya_stark = kin("stark", "child", true, FACE.sly, { HAIR.middleBrown }, 0.76, 0.68),
	bran_stark = kin("stark", "child", false, FACE.winning, { HAIR.middleRed }, 0.73, 0.66),
	rickon_stark = kin("stark", "child", false, FACE.joyful, { HAIR.curlsRed }, 0.55, 0.5),
	joanna_lannister = kin("lannister", "woman", true, FACE.woman, { HAIR.wavyBlonde }, 0.95, 0.86),
	kevan_lannister = kin("lannister", "man", false, FACE.teal, { HAIR.buzzSandy, BEARD.shortSandy }, 1.0, 1.12),
	jaime_lannister = kin("lannister", "man", false, FACE.greyGreen, { HAIR.sideBlonde, BEARD.stubbleGold }, 1.03, 1.12),
	tyrion_lannister = kin("lannister", "man", false, FACE.hazel, { HAIR.sleekBlonde }, 0.72, 0.9),
	steffon_baratheon = kin("baratheon", "man", false, FACE.pale, { HAIR.sleekBlack, BEARD.shortBlack }, 1.03, 1.12),
	stannis_baratheon = kin("baratheon", "man", false, FACE.serious, { HAIR.buzzBlack, BEARD.stubbleBlack }, 1.02, 1.0),
	renly_baratheon = kin("baratheon", "man", false, FACE.archedBlue, { HAIR.wavyBlack }, 1.01, 1.0),
	joffrey_baratheon = kin("baratheon", "child", false, FACE.sly, { HAIR.curlsBlonde }, 0.86, 0.77),
	myrcella_baratheon = kin("baratheon", "child", true, FACE.friendly, { HAIR.princessBlonde }, 0.73, 0.66),
	tommen_baratheon = kin("baratheon", "child", false, FACE.trusting, { HAIR.fringeBlonde }, 0.69, 0.65),
	olenna_tyrell = kin("tyrell", "woman", true, FACE.oldLady, { HAIR.bunGrey }, 0.92, 0.84),
	willas_tyrell = kin("tyrell", "man", false, FACE.brownEyes, { HAIR.sideBrown, BEARD.chinBrown }, 1.0, 0.9),
	garlan_tyrell = kin("tyrell", "man", false, FACE.softBrown, { HAIR.curlsBrown, BEARD.shortDark }, 1.02, 1.12),
	loras_tyrell = kin("tyrell", "man", false, FACE.hazel, { HAIR.fadeBrown }, 0.95, 0.86),
	margaery_tyrell = kin("tyrell", "woman", true, FACE.smiling, { HAIR.wavyBrown }, 0.9, 0.81),
	oberyn_martell = kin("martell", "man", false, FACE.brownEyes, { HAIR.middleBlack, BEARD.moustache }, 1.01, 1.0),
	elia_martell = kin("martell", "woman", true, FACE.smiling, { HAIR.longBlack }, 0.95, 0.86),
	arianne_martell = kin("martell", "woman", true, FACE.woman, { HAIR.curlyBlack }, 0.94, 0.94),
	quentyn_martell = kin("martell", "man", false, FACE.softBrown, { HAIR.sleekBrown }, 0.97, 0.97),
	trystane_martell = kin("martell", "child", false, FACE.classicBoy, { HAIR.fringeBlack }, 0.86, 0.77),
	robert_arryn = kin("arryn", "child", false, FACE.trusting, { HAIR.bangsBrown }, 0.65, 0.58),
	brynden_tully = kin("tully", "man", false, FACE.oldMan, { HAIR.sweptGrey, BEARD.stubbleGrey }, 1.01, 1.0),
	edmure_tully = kin("tully", "man", false, FACE.pale, { HAIR.sideRed, BEARD.fullAuburn }, 1.01, 1.12),
	catelyn_tully = kin("tully", "woman", true, FACE.woman, { HAIR.braidRed }, 0.96, 0.92),
	lysa_tully = kin("tully", "woman", true, FACE.disdain, { HAIR.straightRed }, 0.95, 1.1),
	victarion_greyjoy = kin("greyjoy", "man", false, FACE.stern, { HAIR.ponytailBlack, BEARD.fullBlack }, 1.04, 1.12),
	euron_greyjoy = kin("greyjoy", "man", false, FACE.teal, { HAIR.sideBlack, BEARD.neatBlack }, 1.01, 1.0),
	asha_greyjoy = kin("greyjoy", "woman", true, FACE.classicGirl, { HAIR.fringeBlack }, 0.95, 0.86),
	theon_greyjoy = kin("greyjoy", "man", false, FACE.sly, { HAIR.fringeBrown }, 0.98, 0.98),
	stevron_frey = kin("frey", "man", false, FACE.oldMan, { HAIR.sideGrey, BEARD.shortGrey }, 0.98, 1.0),
	walder_rivers = kin("frey", "man", false, FACE.serious, { HAIR.sideBrown, BEARD.fullBrown }, 1.01, 1.12),
	lothar_frey = kin("frey", "man", false, FACE.man, { HAIR.sleekBrown, BEARD.shortBrown }, 0.99, 1.0),
	ramsay_snow = kin("bolton", "man", false, FACE.violet, { HAIR.bangsBlack }, 0.96, 1.15),
} :: { [string]: Avatar }

-- What to build a character from, best first: as designed; their own face and hair in plain
-- clothes; and, should one of those be another maker's that will not load, only Roblox's items.
function CharacterAvatars.wardrobes(characterId: string): { { Item } }
	local avatar = CharacterAvatars.Characters[characterId]
	local plain = CharacterAvatars.Plain[if avatar.female then "female" else "male"]
	local person: { Item }, own: { Item } = {}, {}
	local ownFace = false
	for _, item in avatar.items do
		if not CharacterAvatars.Clothing[item.kind] then
			table.insert(person, item)
			if item.creator == "Roblox" then
				table.insert(own, item)
				ownFace = ownFace or item.kind == "Head"
			end
		end
	end
	local face: { Item } = if ownFace then {} else plain.face
	return { avatar.items, join(person, plain.clothes), join(own, face, plain.clothes) }
end

return CharacterAvatars
