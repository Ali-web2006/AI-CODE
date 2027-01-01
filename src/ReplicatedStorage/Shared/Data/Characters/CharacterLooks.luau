--!strict
--[[
	CharacterLooks — how each character's 3D figure is built (UI/CharacterFigure): build, hair,
	beard and skin. Age and sex come from the character; clothes from the house colours.

	Our own designs: a few plain facts of colouring and build, nothing copied from any show's actors
	or costumes. A beard only on a man of sixteen or more at the bookmark.
]]

export type Build = "slight" | "average" | "broad" | "heavy" | "small"
export type Hair = "bald" | "shaved" | "cropped" | "short" | "long" | "braid" | "bun" | "curly"
export type HairColor = "black" | "dark_brown" | "brown" | "auburn" | "gold" | "sandy" | "grey" | "white"
export type Beard = "none" | "stubble" | "moustache" | "whiskers" | "short" | "full"
export type Skin = "pale" | "fair" | "tan" | "olive"
export type Look = { build: Build, hair: Hair, hairColor: HairColor, beard: Beard, skin: Skin }

local function look(build: Build, hair: Hair, hairColor: HairColor, beard: Beard, skin: Skin?): Look
	return { build = build, hair = hair, hairColor = hairColor, beard = beard, skin = skin or "fair" }
end

local CharacterLooks: { [string]: Look } = {
	-- Stark
	rickard_stark = look("average", "long", "dark_brown", "full"),
	eddard_stark = look("average", "long", "dark_brown", "short"),
	benjen_stark = look("slight", "long", "black", "stubble"),
	robb_stark = look("average", "curly", "auburn", "none"),
	jon_snow = look("slight", "curly", "black", "none"),
	sansa_stark = look("slight", "long", "auburn", "none", "pale"),
	arya_stark = look("slight", "short", "brown", "none"),
	bran_stark = look("slight", "short", "auburn", "none"),
	rickon_stark = look("slight", "curly", "auburn", "none"),
	-- Lannister
	tywin_lannister = look("average", "shaved", "gold", "whiskers"),
	joanna_lannister = look("slight", "long", "gold", "none"),
	kevan_lannister = look("broad", "cropped", "sandy", "short"),
	cersei_lannister = look("average", "long", "gold", "none"),
	jaime_lannister = look("broad", "short", "gold", "stubble"),
	tyrion_lannister = look("small", "short", "sandy", "none"),
	-- Baratheon
	steffon_baratheon = look("broad", "short", "black", "short"),
	robert_baratheon = look("heavy", "short", "black", "full"),
	stannis_baratheon = look("average", "cropped", "black", "stubble"),
	renly_baratheon = look("average", "long", "black", "none"),
	joffrey_baratheon = look("slight", "curly", "gold", "none", "pale"),
	myrcella_baratheon = look("slight", "curly", "gold", "none"),
	tommen_baratheon = look("average", "short", "gold", "none"),
	-- Tyrell
	olenna_tyrell = look("slight", "bun", "white", "none", "pale"),
	mace_tyrell = look("heavy", "curly", "brown", "short"),
	willas_tyrell = look("slight", "short", "brown", "short"),
	garlan_tyrell = look("broad", "short", "brown", "short"),
	loras_tyrell = look("slight", "curly", "brown", "none"),
	margaery_tyrell = look("slight", "long", "brown", "none"),
	-- Martell
	doran_martell = look("heavy", "short", "grey", "short", "olive"),
	elia_martell = look("slight", "long", "black", "none", "olive"),
	oberyn_martell = look("average", "short", "black", "moustache", "olive"),
	arianne_martell = look("average", "curly", "black", "none", "olive"),
	quentyn_martell = look("average", "short", "dark_brown", "none", "olive"),
	trystane_martell = look("slight", "short", "black", "none", "olive"),
	-- Tully
	hoster_tully = look("average", "short", "grey", "full"),
	brynden_tully = look("average", "short", "grey", "stubble", "tan"),
	catelyn_tully = look("average", "braid", "auburn", "none"),
	lysa_tully = look("heavy", "long", "auburn", "none", "pale"),
	edmure_tully = look("broad", "short", "auburn", "full"),
	-- Arryn
	jon_arryn = look("average", "short", "white", "short", "pale"),
	robert_arryn = look("slight", "long", "brown", "none", "pale"),
	-- Greyjoy
	balon_greyjoy = look("slight", "long", "grey", "stubble", "tan"),
	euron_greyjoy = look("average", "short", "black", "short", "pale"),
	victarion_greyjoy = look("broad", "long", "black", "full", "tan"),
	asha_greyjoy = look("slight", "cropped", "black", "none", "tan"),
	theon_greyjoy = look("average", "short", "dark_brown", "none"),
	-- Frey
	walder_frey = look("slight", "bald", "grey", "none", "pale"),
	stevron_frey = look("average", "cropped", "grey", "short"),
	lothar_frey = look("average", "short", "brown", "short"),
	walder_rivers = look("broad", "short", "brown", "full"),
	-- Bolton
	roose_bolton = look("slight", "short", "dark_brown", "none", "pale"),
	ramsay_snow = look("heavy", "long", "black", "none", "pale"),
}

return CharacterLooks
