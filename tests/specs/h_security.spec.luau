-- Scenario H — Security: forged ids, malformed payloads, missing entities and request spam are
-- handled safely; no request can create gold or touch unauthorized state.

return function(t)
	local fx, expect, vr = t.fx, t.expect, t.vr
	local Codes = fx.Protocol.ResultCodes
	local Commands = fx.Protocol.Commands

	local function hostWithStark(options)
		local host, controls = fx.newHost(options)
		host:playerJoined(1, "Alys")
		host:handleRequest(1, Commands.SelectHouse, { houseId = "stark" })
		controls.advance(10) -- refill the rate limiter
		return host, controls
	end

	t.test("malformed command names are rejected", function()
		local host = hostWithStark()
		for _, name in { 42, "", string.rep("x", 1000), {}, true } do
			expect.result(host:handleRequest(1, name, nil), Codes.InvalidPayload)
		end
		expect.result(host:handleRequest(1, "GiveMeGold", {}), Codes.UnknownCommand)
	end)

	t.test("malformed payloads are rejected for every command", function()
		local host, controls = hostWithStark()
		local cases = {
			{ Commands.DevelopProvince, "winterfell" },
			{ Commands.DevelopProvince, 17 },
			{ Commands.DevelopProvince, {} },
			{ Commands.DevelopProvince, { provinceId = string.rep("a", 500) } },
			{ Commands.DevelopProvince, { provinceId = "winter fell" } },
			{ Commands.DevelopProvince, { provinceId = "../winterfell" } },
			{ Commands.DevelopProvince, { "winterfell" } },
			{ Commands.DevelopProvince, { provinceId = "winterfell", cost = 0 } },
			{ Commands.DevelopProvince, setmetatable({ provinceId = "winterfell" }, {}) },
			{ Commands.ImproveRelations, { targetHouseId = { "lannister" } } },
			{ Commands.SetSpeed, { speed = 0 } },
			{ Commands.SetSpeed, { speed = 99 } },
			{ Commands.SetSpeed, { speed = 1.5 } },
			{ Commands.SetSpeed, { speed = 0 / 0 } },
			{ Commands.SetSpeed, { speed = "3" } },
			{ Commands.SetPaused, { paused = "no" } },
			{ Commands.SelectHouse, { houseId = "stark", extra = true } },
			{ Commands.SaveCampaign, { force = true } },
			-- Army commands: the acting house never comes from the payload, and ids are plain ids.
			{ Commands.RaiseArmy, { provinceId = "winterfell", houseId = "lannister" } },
			{ Commands.RaiseArmy, nil },
			{ Commands.RaiseAllLevies, { provinceId = 5 } },
			{ Commands.MoveArmy, { armyId = "army_1" } },
			{ Commands.MoveArmy, { armyId = 1, provinceId = "moat_cailin" } },
			{ Commands.MoveArmy, { armyId = "army-1", provinceId = "moat_cailin" } },
			{ Commands.MoveArmy, { armyId = "army_1", provinceId = { "moat_cailin", "the_twins" } } },
			{ Commands.MarchTo, { armyId = "army_1", x = 400 } },
			{ Commands.MarchTo, { armyId = "army_1", x = "400", y = 500 } },
			{ Commands.MarchTo, { armyId = "army_1", x = 0 / 0, y = 500 } },
			{ Commands.MarchTo, { armyId = "army_1", x = math.huge, y = 500 } },
			{ Commands.SailArmy, { armyId = "army_1", x = -1, y = 500 } },
			{ Commands.SailArmy, { armyId = "army_1", x = 400, y = 500, fare = 0 } },
			{ Commands.StopArmy, { armyId = { "army_1" } } },
			{ Commands.SplitArmy, { armyId = "army_1", troops = 500 } },
			{ Commands.SplitArmy, { armyId = 0 / 0 } },
			{ Commands.MergeArmies, { armyId = "army_1" } },
			{ Commands.MergeArmies, { armyId = "army_1", intoArmyId = string.rep("a", 60) } },
			{ Commands.DisbandArmy, { armyId = "" } },
			{ Commands.DisbandArmy, { armyId = true } },
		}
		local big = {}
		for i = 1, 100 do
			big[`k{i}`] = i
		end
		table.insert(cases, { Commands.DevelopProvince, big })

		local before = fx.TableUtil.deepCopy(host.sim.state)
		for index, case in cases do
			controls.advance(1)
			expect.result(host:handleRequest(1, case[1], case[2]), Codes.InvalidPayload, `case {index} ({case[1]})`)
		end
		expect.deepEqual(host.sim.state, before, "no malformed request changed state")
	end)

	t.test("game commands without a house and for missing entities are rejected", function()
		local host, controls = fx.newHost()
		host:playerJoined(1, "Alys")
		expect.result(host:handleRequest(1, Commands.DevelopProvince, { provinceId = "winterfell" }), Codes.NoHouse)
		host:handleRequest(1, Commands.SelectHouse, { houseId = "stark" })
		controls.advance(5)
		expect.result(host:handleRequest(1, Commands.DevelopProvince, { provinceId = "nowhere" }), Codes.NotFound)
		expect.result(host:handleRequest(1, Commands.ImproveRelations, { targetHouseId = "nobody" }), Codes.NotFound)
	end)

	t.test("spammed requests are rate limited and cannot bypass costs", function()
		local host, controls = hostWithStark()
		local capacity = fx.GameConfig.Network.RateLimit.Capacity
		local okCount, limited = 0, 0
		for _ = 1, 50 do
			local result = host:handleRequest(1, Commands.ImproveRelations, { targetHouseId = "lannister" })
			if result.code == Codes.RateLimited then
				limited += 1
			elseif result.ok then
				okCount += 1
			end
		end
		expect.equal(okCount, 1, "only one envoy succeeded")
		expect.equal(limited, 50 - capacity, "requests beyond the burst capacity are rate limited")
		expect.equal(host.sim.state.houses.stark.treasury, 140 - 25, "the cost was charged exactly once")
		controls.advance(1)
		local refilled = host:handleRequest(1, Commands.ImproveRelations, { targetHouseId = "lannister" })
		expect.result(refilled, Codes.OnCooldown, "tokens refill over time, but the game cooldown still applies")
	end)

	t.test("persistence requests have their own cooldown", function()
		local host, controls = hostWithStark()
		expect.result(host:handleRequest(1, Commands.SaveCampaign, nil), Codes.Ok)
		controls.advance(1)
		expect.result(host:handleRequest(1, Commands.SaveCampaign, nil), Codes.RateLimited)
		controls.advance(fx.GameConfig.Network.PersistenceCooldownSeconds)
		expect.result(host:handleRequest(1, Commands.SaveCampaign, nil), Codes.Ok)
	end)

	t.test("reading the save slot is throttled to protect the DataStore budget", function()
		local host, controls = hostWithStark()
		expect.result(host:handleRequest(1, Commands.GetSaveInfo, nil), Codes.Ok)
		expect.result(host:handleRequest(1, Commands.GetSaveInfo, nil), Codes.RateLimited)
		controls.advance(fx.GameConfig.Network.SaveInfoCooldownSeconds)
		expect.result(host:handleRequest(1, Commands.GetSaveInfo, nil), Codes.Ok)
	end)

	t.test("non-hosts cannot save, load or change speed; debug commands are off in production", function()
		local host, controls = hostWithStark({ environment = "production" })
		host:playerJoined(2, "Bran")
		host:handleRequest(2, Commands.SelectHouse, { houseId = "lannister" })
		controls.advance(5)
		expect.result(host:handleRequest(2, Commands.SaveCampaign, nil), Codes.NotAuthorized)
		controls.advance(20)
		expect.result(host:handleRequest(2, Commands.LoadCampaign, nil), Codes.NotAuthorized)
		controls.advance(20)
		expect.result(host:handleRequest(2, Commands.OverwriteSave, nil), Codes.NotAuthorized)
		expect.result(host:handleRequest(2, Commands.SetSpeed, { speed = 2 }), Codes.NotAuthorized)
		expect.result(host:handleRequest(1, Commands.DebugAdvanceMonth, nil), Codes.NotAuthorized)
	end)

	t.test("fuzzed requests never throw and never create gold", function()
		local host, controls = hostWithStark({ config = fx.config({ ["AI.MaxEvaluationsPerMonth"] = 0 }) })
		-- A real army, so fuzzed army commands reach validation and execution.
		expect.result(host:handleRequest(1, Commands.RaiseArmy, { provinceId = "winterfell" }), Codes.Ok)
		local values = {
			nil, true, false, 0, -1, 1e308, -1e308, 0 / 0, "", "stark", "winterfell", "moat_cailin", "army_1",
			string.rep("z", 80), {}, { 1, 2 },
		}
		local names = {}
		for _, name in Commands do
			table.insert(names, name)
		end
		table.insert(names, "Unknown")
		local fields = { "provinceId", "targetHouseId", "houseId", "speed", "paused", "treasury", "armyId", "intoArmyId", "x", "y" }
		local armyCommands = {
			[Commands.RaiseArmy] = true,
			[Commands.RaiseAllLevies] = true,
			[Commands.MoveArmy] = true,
			[Commands.MarchTo] = true,
			[Commands.SailArmy] = true,
			[Commands.StopArmy] = true,
			[Commands.SplitArmy] = true,
			[Commands.MergeArmies] = true,
			[Commands.DisbandArmy] = true,
		}
		local armyOrders = 0
		local seed = 12345
		-- The low bits of this generator repeat with a short period, so draw from the high bits.
		local function nextInt(n)
			seed = (seed * 1103515245 + 12345) % 2147483648
			return math.floor(seed / 65536) % n + 1
		end
		local goldBefore = fx.totalTreasury(host.sim.state)
		for _ = 1, 2000 do
			controls.advance(0.5)
			local payload
			if nextInt(4) > 1 then
				payload = {}
				for _ = 1, nextInt(3) do
					payload[fields[nextInt(#fields)]] = values[nextInt(#values)]
				end
			else
				payload = values[nextInt(#values)]
			end
			local name = names[nextInt(#names)]
			-- Excluded: storage commands (covered in Scenario I) and the dev-only month advance,
			-- which legitimately produces a month of income.
			if name ~= Commands.SaveCampaign and name ~= Commands.LoadCampaign and name ~= Commands.DebugAdvanceMonth then
				local ok, result = pcall(host.handleRequest, host, 1, name, payload)
				expect.truthy(ok, `handleRequest threw for {name}: {tostring(result)}`)
				expect.truthy(type(result) == "table" and type(result.code) == "string", "always returns a result")
				expect.truthy(result.code ~= Codes.InternalError, `{name} failed on the server: {result.message}`)
				if armyCommands[name] and result.code ~= Codes.InvalidPayload then
					armyOrders += 1
				end
			end
		end
		expect.truthy(armyOrders > 0, "some fuzzed army orders reached validation")
		-- No time passed (update is never called), so gold may only have been spent, never created.
		expect.equal(host.sim.monthsProcessed, 0, "no month was processed")
		expect.truthy(fx.totalTreasury(host.sim.state) <= goldBefore + 1e-9, "no gold was created")
		expect.deepEqual(fx.StateInvariants.check(host.sim.state, fx.GameConfig), {}, "state still valid")
	end)

	t.test("fuzzed army orders over months of play keep the state valid and gold in the ledger", function()
		local CommandProcessor = vr.require("ServerScriptService.Simulation.CommandProcessor")
		local host, controls = hostWithStark({ config = fx.config({ ["AI.MaxEvaluationsPerMonth"] = 0 }) })
		-- A foreign army among the targets (army_1 belongs to House Greyjoy).
		expect.result(host.sim:submit({ kind = "player", userId = 2, houseId = "greyjoy" }, Commands.RaiseArmy, { provinceId = "pyke" }), Codes.Ok)
		local names = {
			Commands.RaiseArmy,
			Commands.RaiseAllLevies,
			Commands.MoveArmy,
			Commands.MarchTo,
			Commands.SailArmy,
			Commands.StopArmy,
			Commands.SplitArmy,
			Commands.MergeArmies,
			Commands.DisbandArmy,
		}
		-- Well-formed payloads: mostly real ids (the house's armies and provinces), some foreign or
		-- unknown ones.
		local provinceIds = { "winterfell", "moat_cailin", "white_harbor", "barrowlands", "wolfswood", "the_twins", "pyke", "dragonstone", "casterly_rock" }
		local seed = 4242
		local function nextInt(n)
			seed = (seed * 1103515245 + 12345) % 2147483648
			return math.floor(seed / 65536) % n + 1
		end
		local function pick(field: string): any
			if field == "provinceId" then
				return provinceIds[nextInt(#provinceIds)]
			end
			-- Points mostly on or near the realm, some out at sea.
			if field == "x" then
				return 150 + nextInt(650)
			elseif field == "y" then
				return 250 + nextInt(1100)
			end
			local armyIds = fx.TableUtil.sortedKeys(host.sim.state.armies)
			table.insert(armyIds, "army_0")
			table.insert(armyIds, "lannister")
			return armyIds[nextInt(#armyIds)]
		end
		-- Two of the house's armies standing together, if any.
		local function standingTogether(): (string?, string?)
			local at: { [string]: string } = {}
			for _, armyId in fx.TableUtil.sortedKeys(host.sim.state.armies) do
				local army = host.sim.state.armies[armyId]
				if army.houseId == "stark" and army.trip == nil then
					if at[army.locationId] then
						return armyId, at[army.locationId]
					end
					at[army.locationId] = armyId
				end
			end
			return nil, nil
		end
		local accepted = {}
		local fares: { [string]: number } = {}
		local VOYAGE = { [Commands.SailArmy] = true, [Commands.MarchTo] = true, [Commands.MoveArmy] = true, [Commands.StopArmy] = true }
		for step = 1, 1500 do
			controls.advance(0.5)
			local name = names[nextInt(#names)]
			local payload = {}
			for _, field in fx.TableUtil.sortedKeys(CommandProcessor.schemaFor(name)) do
				payload[field] = pick(field)
			end
			-- Random ids rarely name a mergeable pair, so half the merges are aimed at one.
			if name == Commands.MergeArmies and nextInt(2) == 1 then
				local first, second = standingTogether()
				if first then
					payload = { armyId = first, intoArmyId = second }
				end
			end
			local purses: { [string]: number } = {}
			for houseId, house in host.sim.state.houses do
				purses[houseId] = house.treasury
			end
			local ok, result = pcall(host.handleRequest, host, 1, name, payload)
			expect.truthy(ok, `handleRequest threw for {name}: {tostring(result)}`)
			expect.truthy(result.code ~= Codes.InternalError, `{name} failed on the server: {result.message}`)
			if result.ok then
				accepted[name] = (accepted[name] or 0) + 1
			end
			for houseId, house in host.sim.state.houses do
				local change = house.treasury - purses[houseId]
				if change ~= 0 then
					-- Only a voyage costs gold (and calling one off gives the fare back).
					expect.truthy(VOYAGE[name], `{name} changed {houseId}'s treasury by {change}`)
					fares[houseId] = (fares[houseId] or 0) + change
				end
			end
			if step % 10 == 0 then
				host.sim:advanceDay()
			end
			if step % 100 == 0 then
				expect.deepEqual(fx.StateInvariants.check(host.sim.state, host.config), {}, `state valid at step {step}`)
			end
		end
		for _, name in names do
			expect.truthy((accepted[name] or 0) > 0, `some {name} orders were carried out`)
		end
		-- Five months passed: every gold change is a ledger entry (upkeep included) or a fare.
		local bookmark = fx.Content.getBookmark(fx.GameConfig.DefaultBookmarkId)
		for houseId, house in host.sim.state.houses do
			local expected = bookmark.houses[houseId].treasury + (fares[houseId] or 0)
			expect.truthy((fares[houseId] or 0) <= 1e-6, `{houseId}: fares never create gold`)
			for _, entry in house.ledger do
				expected += entry.net
			end
			expect.near(house.treasury, expected, 1e-6, `{houseId} treasury follows its ledger`)
		end
		for _, line in controls.lines do
			expect.falsy(string.find(line, "error:", 1, true), `unexpected error diagnostic: {line}`)
		end
	end)
end
