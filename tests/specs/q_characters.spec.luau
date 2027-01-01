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

	local CLOTHES = { Shirt = true, Sweater = true, Jacket = true, Pants = true, DressSkirt = true, Shorts = true }

	t.test("the ten rulers and Cersei are real avatars, every item listed with its maker", function()
		local CharacterAvatars = t.vr.require("ReplicatedStorage.Shared.Data.Characters.CharacterAvatars")
		local wanted = { "cersei_lannister" }
		for _, house in t.vr.require("ReplicatedStorage.Shared.Data.Content").getBookmark("long_summer_297").houses do
			table.insert(wanted, house.rulerId)
		end
		table.sort(wanted)
		local names, heads = {}, {}
		for characterId in CharacterAvatars.Characters do
			table.insert(names, characterId)
		end
		table.sort(names)
		expect.equal(table.concat(names, ","), table.concat(wanted, ","))
		for characterId, avatar in CharacterAvatars.Characters do
			local look = CharacterLooks[characterId]
			local hair, beard, clothes = 0, 0, 0
			for _, item in avatar.items do
				assert(item.id > 0 and item.id % 1 == 0, `{characterId}: '{item.name}' has no real item id`)
				assert(item.name ~= "" and item.creator ~= "", `{characterId}: item {item.id} lacks its name or maker`)
				hair += if item.kind == "Hair" then 1 else 0
				beard += if item.beard then 1 else 0
				clothes += if CLOTHES[item.kind] then 1 else 0
				if item.kind == "Head" and characterId ~= "cersei_lannister" then
					heads[item.id] = true
				end
			end
			assert((hair > 0) == (look.hair ~= "shaved"), `{characterId}: hair does not follow the look`)
			assert((beard > 0) == (look.beard ~= "none"), `{characterId}: beard does not follow the look`)
			assert(clothes >= 1, `{characterId} needs layered clothing`)
		end
		local different = 0
		for _ in heads do
			different += 1
		end
		assert(different >= 8, `the ten lords share too few faces ({different} different heads)`)
	end)

	t.test("when an item cannot load, the fallbacks use Roblox's own clothes, then only Roblox's items", function()
		local CharacterAvatars = t.vr.require("ReplicatedStorage.Shared.Data.Characters.CharacterAvatars")
		for characterId, avatar in CharacterAvatars.Characters do
			local tiers = CharacterAvatars.wardrobes(characterId)
			expect.equal(#tiers, 3)
			expect.equal(tiers[1], avatar.items)
			local dressed, own = 0, 0
			for _, item in tiers[2] do
				if CharacterAvatars.Clothing[item.kind] then
					dressed += 1
					assert(item.creator == "Roblox", `{characterId}: plain clothes by {item.creator}`)
				else
					own += 1
				end
			end
			assert(dressed >= 2 and own >= 3, `{characterId}: plain clothes on their own face`)
			local whole = {}
			for _, item in tiers[3] do
				assert(item.creator == "Roblox", `{characterId}: the last resort uses {item.creator}'s '{item.name}'`)
				assert(not whole[item.kind], `{characterId}: two of {item.kind} in the last resort`)
				whole[item.kind] = true
			end
			expect.truthy(whole.Head and whole.Torso and whole.LeftLeg, `{characterId}: a whole person`)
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
