-- Scenario P — New game: the host restarts at the bookmark date without touching any save.

return function(t)
	local fx, expect = t.fx, t.expect
	local Codes = fx.Protocol.ResultCodes
	local Commands = fx.Protocol.Commands
	local CalendarDate = t.vr.require("ReplicatedStorage.Shared.Util.CalendarDate")

	local START = { year = 297, month = 1, day = 1 }

	local function join(host, userId, houseId)
		host:playerJoined(userId, `Player{userId}`)
		if houseId then
			expect.result(host:handleRequest(userId, Commands.SelectHouse, { houseId = houseId }), Codes.Ok)
		end
	end

	-- A request spaced past the storage cooldowns.
	local function request(host, controls, userId, command, payload)
		controls.advance(60)
		return host:handleRequest(userId, command, payload)
	end

	local function newGame(host, controls, userId, confirm)
		return request(host, controls, userId, Commands.NewGame, { confirm = confirm })
	end

	local function play(host, controls)
		expect.result(request(host, controls, 1, Commands.DebugAdvanceMonth), Codes.Ok)
	end

	local function stored(controls, userId)
		return fx.codec.encode(controls.backend:get(`host_{userId}`))
	end

	-- A host who plays a month as Stark and saves, on the backend given.
	local function savedGame(backend)
		local host, controls = fx.newHost({ backend = backend })
		join(host, 1, "stark")
		play(host, controls)
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok)
		return host, controls
	end

	t.test("new game restarts at 1 January 297 AC, paused, with nobody leading a house", function()
		local host, controls = savedGame()
		local treasury = fx.Content.getBookmark(fx.GameConfig.DefaultBookmarkId).houses.stark.treasury
		expect.truthy(CalendarDate.compare(host.sim.state.clock.date, START) > 0, "the game had moved on")
		expect.result(newGame(host, controls, 1, false), Codes.Ok)
		expect.deepEqual(host.sim.state.clock.date, START)
		expect.truthy(host.sim.state.clock.paused, "paused")
		expect.equal(host.sim.state.houses.stark.treasury, treasury)
		expect.equal(host.sessions:houseOf(1), nil, "back to the map table")
		local message = host:collectReplication(true)[1].payload
		expect.truthy(message.resync, "clients take a fresh copy")
		local kinds = {}
		for _, event in message.events or {} do
			table.insert(kinds, event.kind)
		end
		expect.contains(kinds, "NewGame")
		expect.result(host:handleRequest(1, Commands.SelectHouse, { houseId = "lannister" }), Codes.Ok)
	end)

	t.test("new game never touches the old save, then or by autosave later", function()
		local host, controls = savedGame()
		local old = stored(controls, 1)
		expect.result(newGame(host, controls, 1, false), Codes.Ok)
		expect.equal(stored(controls, 1), old, "untouched by the new game")
		expect.result(request(host, controls, 1, Commands.SelectHouse, { houseId = "tyrell" }), Codes.Ok)
		play(host, controls)
		expect.result(host:saveUnsaved("autosave"), Codes.OverwriteRequired, "the new game has no claim on the old save")
		expect.equal(stored(controls, 1), old, "untouched by autosave")
		expect.result(request(host, controls, 1, Commands.LoadCampaign), Codes.Ok, "the old save still loads")
		expect.equal(host.sessions:houseOf(1), "stark")
	end)

	t.test("a client's chronicle starts over with the new game", function()
		local ReplicaStore = t.vr.require("StarterPlayer.StarterPlayerScripts.Controllers.ReplicaStore")
		local host, controls = savedGame()
		local replica = ReplicaStore.new()
		replica:applyFull(host:syncPayload(1))
		local function pump()
			for _, message in host:collectReplication(true) do
				if replica:applyDelta(message.payload) == "resync" then
					replica:applyFull(host:syncPayload(1))
				end
			end
		end
		play(host, controls)
		pump()
		expect.truthy(#replica.eventLog > 0, "the old campaign left its mark")
		expect.result(newGame(host, controls, 1, true), Codes.Ok)
		pump()
		expect.equal(#replica.eventLog, 1)
		expect.equal(replica.eventLog[1].kind, "NewGame")
	end)

	t.test("a host alone is asked first only when unsaved progress would be lost", function()
		local host, controls = savedGame()
		play(host, controls)
		local date = CalendarDate.clone(host.sim.state.clock.date)
		local asked = newGame(host, controls, 1, false)
		expect.result(asked, Codes.ConfirmRequired)
		expect.truthy(string.find(asked.message, "since the last save", 1, true), asked.message)
		expect.deepEqual(host.sim.state.clock.date, date)
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok)
		expect.result(newGame(host, controls, 1, false), Codes.Ok, "nothing to lose")
		expect.result(newGame(host, controls, 1, false), Codes.Ok, "nor in a game not yet played")
	end)

	t.test("only the host may start a new game", function()
		local host, controls = savedGame()
		join(host, 2, "tyrell")
		local date = CalendarDate.clone(host.sim.state.clock.date)
		expect.result(newGame(host, controls, 2, true), Codes.NotAuthorized)
		expect.deepEqual(host.sim.state.clock.date, date)
		expect.equal(host.sessions:houseOf(2), "tyrell")
	end)

	t.test("with other players in, new game asks first and changes nothing until confirmed", function()
		local host, controls = savedGame()
		join(host, 2, "tyrell")
		local date = CalendarDate.clone(host.sim.state.clock.date)
		local asked = newGame(host, controls, 1, false)
		expect.result(asked, Codes.ConfirmRequired)
		expect.equal(asked.data.others, 1)
		expect.deepEqual(host.sim.state.clock.date, date)
		expect.equal(host.sessions:houseOf(1), "stark")
		expect.equal(host.sessions:houseOf(2), "tyrell")
		expect.result(newGame(host, controls, 1, true), Codes.Ok)
		expect.deepEqual(host.sim.state.clock.date, START)
		expect.equal(host.sessions:houseOf(2), nil, "everyone is back at the map table")
	end)

	t.test("new game is refused while a save is being written", function()
		local host, controls = savedGame()
		local date = CalendarDate.clone(host.sim.state.clock.date)
		host.saving = true
		expect.result(newGame(host, controls, 1, false), Codes.SaveInProgress)
		expect.deepEqual(host.sim.state.clock.date, date)
	end)

	t.test("new game waits until a departed host's progress is written", function()
		local inner = fx.InMemoryBackend.new(fx.codec)
		local failing = false
		local backend = {
			name = "Flaky",
			persistent = true,
			get = function(_, key)
				return inner:get(key)
			end,
			update = function(_, key, transform)
				if failing then
					error("503")
				end
				return inner:update(key, transform)
			end,
		}
		local host, controls = savedGame(backend)
		join(host, 2)
		play(host, controls)
		failing = true
		host:playerLeft(1) -- user 2 is host now; user 1 is owed their progress
		local date = CalendarDate.clone(host.sim.state.clock.date)
		expect.result(newGame(host, controls, 2, true), Codes.StorageUnavailable)
		expect.deepEqual(host.sim.state.clock.date, date, "the campaign is still there to be saved")
		failing = false
		expect.result(newGame(host, controls, 2, true), Codes.Ok)
		expect.deepEqual(inner:get("host_1").summary.date, date, "paid before the restart")
	end)

	t.test("a save made from the lobby still records the house its host last led", function()
		local host, controls = savedGame()
		expect.result(host:handleRequest(1, Commands.LeaveHouse, nil), Codes.Ok)
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok)
		expect.equal(controls.backend:get("host_1").summary.hostHouseId, "stark")
		expect.result(newGame(host, controls, 1, false), Codes.Ok)
		expect.equal(host.lastHouse[1], nil, "a new game forgets it")
	end)

	t.test("new game takes a well-formed confirm flag", function()
		local host, controls = savedGame()
		for _, payload in { {}, { confirm = "yes" }, { confirm = true, extra = 1 } } do
			expect.result(request(host, controls, 1, Commands.NewGame, payload), Codes.InvalidPayload)
		end
		expect.equal(host.sessions:houseOf(1), "stark")
	end)
end
