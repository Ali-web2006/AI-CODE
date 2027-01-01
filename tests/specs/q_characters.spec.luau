-- Scenario Q — Characters on screen: everyone has a look for their 3D figure, and every house a
-- starting difficulty.

return function(t)
	local fx, expect = t.fx, t.expect
	local Content = fx.Content
	local CharacterLooks = t.vr.require("ReplicatedStorage.Shared.Data.Characters.CharacterLooks")
	local CharacterRules = t.vr.require("ReplicatedStorage.Shared.Rules.CharacterRules")
	local bookmark = Content.getBookmark(fx.GameConfig.DefaultBookmarkId)

	t.test("every character has a look, and no look is left over", function()
		local count = 0
		for _, character in bookmark.characters do
			count += 1
			local look = CharacterLooks[character.id]
			expect.truthy(look ~= nil, `{character.id} has a look`)
			for _, field in { "build", "hair", "hairColor", "beard", "skin" } do
				expect.truthy(type(look[field]) == "string", `{character.id} {field}`)
			end
		end
		local looks = 0
		for _ in CharacterLooks do
			looks += 1
		end
		expect.equal(count, 52)
		expect.equal(looks, count)
	end)

	t.test("beards only grow on men of sixteen or more", function()
		for _, character in bookmark.characters do
			if CharacterLooks[character.id].beard ~= "none" then
				expect.equal(character.sex, "male", character.id)
				expect.truthy(CharacterRules.age(character, bookmark.startDate) >= 16, `{character.id} is old enough`)
			end
		end
	end)

	t.test("Tywin: shaved head, bare chin, golden side-whiskers", function()
		local look = CharacterLooks.tywin_lannister
		expect.equal(look.hair, "shaved")
		expect.equal(look.beard, "whiskers")
		expect.equal(look.hairColor, "gold")
	end)

	t.test("three lords are real avatars, every item listed with its maker", function()
		local CharacterAvatars = t.vr.require("ReplicatedStorage.Shared.Data.Characters.CharacterAvatars")
		local names = {}
		for characterId in CharacterAvatars.Characters do
			table.insert(names, characterId)
		end
		table.sort(names)
		expect.equal(table.concat(names, ","), "cersei_lannister,eddard_stark,robert_baratheon")
		local CLOTHES = { Shirt = true, Sweater = true, Jacket = true, Pants = true, DressSkirt = true, Shorts = true }
		for characterId, avatar in CharacterAvatars.Characters do
			local hair, beard, clothes = 0, 0, 0
			for _, item in avatar.items do
				assert(item.id > 0 and item.id % 1 == 0, `{characterId}: '{item.name}' has no real item id`)
				assert(item.name ~= "" and item.creator ~= "", `{characterId}: item {item.id} lacks its name or maker`)
				hair += if item.kind == "Hair" then 1 else 0
				beard += if item.beard then 1 else 0
				clothes += if CLOTHES[item.kind] then 1 else 0
			end
			expect.equal(hair >= 1, true)
			expect.equal(beard > 0, CharacterLooks[characterId].beard ~= "none")
			assert(clothes >= 1, `{characterId} needs layered clothing`)
		end
	end)

	t.test("difficulty is as designed and follows starting income", function()
		local wanted = {
			easy = { "tyrell", "lannister", "baratheon" },
			medium = { "stark", "arryn", "tully", "martell" },
			hard = { "frey", "greyjoy", "bolton" },
		}
		local sim = fx.newSim()
		local Economy = t.vr.require("ServerScriptService.Simulation.Economy")
		local lowest, highest = {}, {}
		for level, houseIds in wanted do
			lowest[level], highest[level] = math.huge, -math.huge
			for _, houseId in houseIds do
				expect.equal(Content.houses[houseId].difficulty, level, houseId)
				local net = Economy.budgetFor(sim:context(), houseId).net
				lowest[level], highest[level] = math.min(lowest[level], net), math.max(highest[level], net)
			end
		end
		expect.truthy(lowest.easy > highest.medium and lowest.medium > highest.hard, "richer houses are the easier ones")
		expect.equal(#Content.houseIds, 10)
	end)

	t.test("children are listed oldest first, whoever the parent", function()
		local characters = fx.newSim().state.characters
		local function ids(parentId: string): { string }
			local found = {}
			for _, child in CharacterRules.childrenOf(characters, parentId) do
				table.insert(found, child.id)
			end
			return found
		end
		expect.deepEqual(ids("eddard_stark"), { "jon_snow", "robb_stark", "sansa_stark", "arya_stark", "bran_stark", "rickon_stark" })
		expect.deepEqual(ids("joanna_lannister"), { "cersei_lannister", "jaime_lannister", "tyrion_lannister" })
		expect.deepEqual(ids("rickon_stark"), {})
	end)
end
