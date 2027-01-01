--!strict
--[[
	Noble house identities: name, words, seat, heraldry and map colour. These are content, shared by
	every bookmark. Which character rules a house and how much gold it holds at the start of a
	campaign is defined by the bookmark.

	Heraldry is drawn procedurally (field colour, a division pattern in the charge colour, and a
	monogram) so the prototype bundles no third-party artwork.

	courtUpkeep: base monthly cost of the house's court, before trait modifiers.

	difficulty: how hard the house is to lead from the start, by its starting income (shown on the
	house panel).

	liege: the great house a minor house is sworn to. So far only the map reads it (a vassal's land
	shows as part of its liege's realm); taxes, levies and rebellion come with the feudal milestone.

	mapColor: the house's colour on the map and on its army banners. A great house's colour is its
	realm's colour. Muted, like a painted atlas.
]]

local GameTypes = require(script.Parent.Parent.Parent.Types.GameTypes)

local definitions: { GameTypes.HouseDefinition } = {
	{
		id = "stark",
		name = "House Stark",
		surname = "Stark",
		tier = "great",
		seatName = "Winterfell",
		words = "Winter Is Coming",
		regionId = "north",
		description = "Wardens of the North and heirs of the old Kings of Winter. Vast lands, thin purses, iron loyalty.",
		mapColor = { 178, 184, 186 },
		heraldry = { field = { 196, 200, 204 }, charge = { 70, 78, 86 }, division = "chief", monogram = "S" },
		courtUpkeep = 3,
		difficulty = "medium",
		playable = true,
	},
	{
		id = "lannister",
		name = "House Lannister",
		surname = "Lannister",
		tier = "great",
		seatName = "Casterly Rock",
		words = "Hear Me Roar!",
		regionId = "westerlands",
		description = "Wardens of the West, enriched by the gold mines beneath the Rock. Feared, envied and rarely loved.",
		mapColor = { 158, 74, 66 },
		heraldry = { field = { 142, 27, 27 }, charge = { 212, 167, 58 }, division = "plain", monogram = "L" },
		courtUpkeep = 4,
		difficulty = "easy",
		playable = true,
	},
	{
		id = "baratheon",
		name = "House Baratheon",
		surname = "Baratheon",
		tier = "great",
		seatName = "Storm's End",
		words = "Ours Is the Fury",
		regionId = "stormlands",
		description = "The royal house since Robert's Rebellion. The crown holds the capital, but the royal court devours gold.",
		mapColor = { 181, 162, 80 },
		heraldry = { field = { 214, 172, 48 }, charge = { 30, 30, 30 }, division = "plain", monogram = "B" },
		courtUpkeep = 6,
		difficulty = "easy",
		playable = true,
	},
	{
		id = "tyrell",
		name = "House Tyrell",
		surname = "Tyrell",
		tier = "great",
		seatName = "Highgarden",
		words = "Growing Strong",
		regionId = "reach",
		description = "Wardens of the South, masters of the realm's breadbasket and its largest host.",
		mapColor = { 100, 140, 88 },
		heraldry = { field = { 78, 122, 58 }, charge = { 217, 184, 72 }, division = "bordure", monogram = "T" },
		courtUpkeep = 4,
		difficulty = "easy",
		playable = true,
	},
	{
		id = "martell",
		name = "House Martell",
		surname = "Martell",
		tier = "great",
		seatName = "Sunspear",
		words = "Unbowed, Unbent, Unbroken",
		regionId = "dorne",
		description = "Princes of Dorne, never conquered by dragons. Patient, proud, and nursing an old wound.",
		mapColor = { 188, 132, 80 },
		heraldry = { field = { 200, 105, 43 }, charge = { 156, 42, 32 }, division = "pale", monogram = "M" },
		courtUpkeep = 3,
		difficulty = "medium",
		playable = true,
	},
	{
		id = "arryn",
		name = "House Arryn",
		surname = "Arryn",
		tier = "great",
		seatName = "The Eyrie",
		words = "As High as Honor",
		regionId = "vale",
		description = "Defenders of the Vale behind impregnable mountains. Lord Jon Arryn is Hand of the King.",
		mapColor = { 94, 154, 162 },
		heraldry = { field = { 92, 134, 176 }, charge = { 241, 238, 228 }, division = "fess", monogram = "A" },
		courtUpkeep = 3,
		difficulty = "medium",
		playable = true,
	},
	{
		id = "tully",
		name = "House Tully",
		surname = "Tully",
		tier = "great",
		seatName = "Riverrun",
		words = "Family, Duty, Honor",
		regionId = "riverlands",
		description = "Lords Paramount of the Trident, ruling the open, war-trodden heart of the realm.",
		mapColor = { 78, 106, 150 },
		heraldry = { field = { 47, 92, 138 }, charge = { 155, 45, 45 }, division = "fess", monogram = "T" },
		courtUpkeep = 3,
		difficulty = "medium",
		playable = true,
	},
	{
		id = "greyjoy",
		name = "House Greyjoy",
		surname = "Greyjoy",
		tier = "great",
		seatName = "Pyke",
		words = "We Do Not Sow",
		regionId = "iron_islands",
		description = "Lords of the Iron Islands, humbled by Robert yet dreaming of the Old Way.",
		mapColor = { 96, 98, 102 },
		heraldry = { field = { 43, 43, 43 }, charge = { 197, 164, 74 }, division = "plain", monogram = "G" },
		courtUpkeep = 3,
		difficulty = "hard",
		playable = true,
	},
	{
		id = "frey",
		name = "House Frey",
		surname = "Frey",
		tier = "minor",
		seatName = "The Twins",
		words = "We Stand Together",
		regionId = "riverlands",
		liege = "tully",
		description = "Upstart lords of the Crossing who grew rich on tolls. Small, wealthy, and keenly aware of every slight.",
		mapColor = { 156, 140, 108 },
		heraldry = { field = { 139, 133, 119 }, charge = { 46, 74, 122 }, division = "quarterly", monogram = "F" },
		courtUpkeep = 1.5,
		difficulty = "hard",
		playable = true,
	},
	{
		id = "bolton",
		name = "House Bolton",
		surname = "Bolton",
		tier = "minor",
		seatName = "The Dreadfort",
		words = "Our Blades Are Sharp",
		regionId = "north",
		liege = "stark",
		description = "Ancient rivals of the Starks, now sworn to them. Quiet, patient and cruel.",
		mapColor = { 168, 92, 110 },
		heraldry = { field = { 34, 30, 32 }, charge = { 201, 143, 143 }, division = "pale", monogram = "B" },
		courtUpkeep = 1.5,
		difficulty = "hard",
		playable = true,
	},
}

return definitions
