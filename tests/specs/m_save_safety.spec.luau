-- Scenario M — Save safety: a running campaign writes only into save slots it loaded, saved,
-- found empty or was told to replace; the last progress is saved when the host leaves; and a
-- save that fails is reported. Two hosts sharing one backend stand for two servers.

return function(t)
	local fx, expect = t.fx, t.expect
	local Codes = fx.Protocol.ResultCodes
	local Commands = fx.Protocol.Commands

	local function newBackend()
		return fx.InMemoryBackend.new(fx.codec)
	end

	local function join(host, userId, houseId)
		host:playerJoined(userId, `Player{userId}`)
		expect.result(host:handleRequest(userId, Commands.SelectHouse, { houseId = houseId }), Codes.Ok, "select house")
	end

	local servers = 0
	local function server(backend, userId, houseId)
		servers += 1
		local host, controls = fx.newHost({ backend = backend, sessionId = `server-{servers}` })
		join(host, userId, houseId)
		return host, controls
	end

	-- A request from the host, spaced past the storage cooldowns.
	local function request(host, controls, userId, command)
		controls.advance(60)
		return host:handleRequest(userId, command, nil)
	end

	local function play(host, controls, userId)
		expect.result(request(host, controls, userId, Commands.DebugAdvanceMonth), Codes.Ok, "advance a month")
	end

	-- One turn of the autosave loop.
	local function autosave(host)
		return host:saveUnsaved("autosave")
	end

	local function stored(backend, userId)
		return backend:get(`host_{userId}`)
	end

	local function failureEvents(host)
		local found = {}
		for _, message in host:collectReplication(true) do
			for _, event in message.payload.events or {} do
				if event.kind == "SaveFailed" then
					table.insert(found, event)
				end
			end
		end
		return found
	end

	-- `control.beforeGet` / `beforeUpdate` run once while that call is "yielding"; `control.failing`
	-- makes writes fail, `control.errorAfterWrite` makes the next one commit and then error.
	local function hookedBackend()
		local inner = newBackend()
		local control = { failing = false, errorAfterWrite = false } :: any
		local function once(name)
			local action = control[name]
			control[name] = nil
			if action then
				action()
			end
		end
		local backend = {
			name = "Hooked",
			persistent = true,
			get = function(_, key)
				once("beforeGet")
				return inner:get(key)
			end,
			update = function(_, key, transform)
				once("beforeUpdate")
				if control.failing then
					error("503")
				end
				local value = inner:update(key, transform)
				if control.errorAfterWrite then
					control.errorAfterWrite = false
					error("timed out")
				end
				return value
			end,
		}
		return backend, inner, control
	end

	-- A backend holding House Stark's save by user 1, written by an earlier server.
	local function backendWithOldSave()
		local backend = newBackend()
		local host, controls = server(backend, 1, "stark")
		play(host, controls, 1)
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok, "the old save")
		return backend
	end

	t.test("a new campaign never autosaves over the host's older save", function()
		local backend = backendWithOldSave()
		local old = stored(backend, 1)
		local host, controls = server(backend, 1, "lannister")
		play(host, controls, 1)
		expect.result(autosave(host), Codes.OverwriteRequired)
		expect.deepEqual(stored(backend, 1), old, "the older save is untouched")
		local events = failureEvents(host)
		expect.equal(#events, 1, "the players are told")
		local EventText = t.vr.require("ReplicatedStorage.Shared.Text.EventText")
		local text, tone = EventText.format(events[1], "lannister")
		expect.truthy(tone == "bad" and string.find(text, "Autosave is off", 1, true), text)
	end)

	t.test("saving over an older save asks first; only the confirmation replaces it", function()
		local backend = backendWithOldSave()
		local old = stored(backend, 1)
		local host, controls = server(backend, 1, "lannister")
		play(host, controls, 1)
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.OverwriteRequired)
		expect.deepEqual(stored(backend, 1), old, "asking writes nothing")

		-- The confirmation follows at once: it is not held back by the storage cooldown.
		expect.result(host:handleRequest(1, Commands.OverwriteSave, nil), Codes.Ok)
		expect.equal(stored(backend, 1).summary.hostHouseId, "lannister")
		expect.equal(stored(backend, 1).revision, 2)
		play(host, controls, 1)
		expect.result(autosave(host), Codes.Ok, "the slot now belongs to this campaign")
	end)

	t.test("a replacement nobody was asked about is refused", function()
		local backend = backendWithOldSave()
		local old = stored(backend, 1)
		local host, controls = server(backend, 1, "lannister")
		expect.result(request(host, controls, 1, Commands.OverwriteSave), Codes.InvalidTarget)
		expect.deepEqual(stored(backend, 1), old)
	end)

	t.test("save information says whether the running campaign writes to that save", function()
		local backend = backendWithOldSave()
		local host, controls = server(backend, 1, "lannister")
		expect.equal(request(host, controls, 1, Commands.GetSaveInfo).data.claimed, false, "a new campaign")
		expect.result(request(host, controls, 1, Commands.LoadCampaign), Codes.Ok)
		expect.equal(request(host, controls, 1, Commands.GetSaveInfo).data.claimed, true, "after loading it")
	end)

	t.test("a confirmation replaces only the save the host was asked about", function()
		-- An autosave asks nobody, so it leaves nothing to confirm.
		local backend = backendWithOldSave()
		local old = stored(backend, 1)
		local host, controls = server(backend, 1, "lannister")
		play(host, controls, 1)
		autosave(host)
		expect.result(request(host, controls, 1, Commands.OverwriteSave), Codes.InvalidTarget)
		expect.deepEqual(stored(backend, 1), old)

		-- Another server saves between the question and the answer: the answer no longer applies.
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.OverwriteRequired)
		local elsewhere, elsewhereControls = server(backend, 1, "stark")
		expect.result(request(elsewhere, elsewhereControls, 1, Commands.LoadCampaign), Codes.Ok)
		play(elsewhere, elsewhereControls, 1)
		expect.result(request(elsewhere, elsewhereControls, 1, Commands.SaveCampaign), Codes.Ok)
		local newer = stored(backend, 1)
		play(host, controls, 1)
		autosave(host)
		expect.result(request(host, controls, 1, Commands.OverwriteSave), Codes.OverwriteRequired)
		expect.deepEqual(stored(backend, 1), newer)
	end)

	t.test("a host without a save is saved at once, and a loaded save without asking", function()
		local backend = newBackend()
		local host, controls = server(backend, 1, "stark")
		play(host, controls, 1)
		expect.result(autosave(host), Codes.Ok)

		local later, laterControls = server(backend, 1, "stark")
		expect.result(request(later, laterControls, 1, Commands.LoadCampaign), Codes.Ok)
		play(later, laterControls, 1)
		expect.result(autosave(later), Codes.Ok)
		expect.equal(stored(backend, 1).revision, 2)
	end)

	t.test("a change of host never writes into the new host's own save", function()
		local backend = newBackend()
		local theirs, theirControls = server(backend, 2, "tyrell")
		play(theirs, theirControls, 2)
		expect.result(request(theirs, theirControls, 2, Commands.SaveCampaign), Codes.Ok)
		local old = stored(backend, 2)

		local host, controls = server(backend, 1, "stark")
		join(host, 2, "lannister")
		play(host, controls, 1)
		host:playerLeft(1)
		play(host, controls, 2)
		expect.result(autosave(host), Codes.OverwriteRequired)
		expect.deepEqual(stored(backend, 2), old)
		expect.equal(stored(backend, 1).summary.hostHouseId, "stark", "the leaving host's progress was saved")
	end)

	t.test("the last player leaving saves what changed", function()
		local backend = newBackend()
		local host, controls = server(backend, 1, "stark")
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok)
		play(host, controls, 1)
		host:playerLeft(1)
		expect.deepEqual(stored(backend, 1).summary.date, host.sim.state.clock.date)
		expect.equal(stored(backend, 1).summary.hostHouseId, "stark")
		expect.falsy(host:shouldAutosave(), "nothing is left for shutdown")
	end)

	t.test("if the write fails as the last player leaves, shutdown still saves", function()
		local inner = newBackend()
		local failing = false
		local flaky = {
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
		local host, controls = server(flaky, 1, "stark")
		play(host, controls, 1)
		failing = true
		host:playerLeft(1)
		expect.equal(stored(inner, 1), nil)
		failing = false
		autosave(host) -- what is owed to the departed host is written
		expect.deepEqual(stored(inner, 1).summary.date, host.sim.state.clock.date)
	end)

	t.test("reading the save slot never lets an older campaign replace a newer save", function()
		local backend = newBackend()
		local first, firstControls = server(backend, 1, "stark")
		expect.result(request(first, firstControls, 1, Commands.SaveCampaign), Codes.Ok)

		local second, secondControls = server(backend, 1, "stark")
		expect.result(request(second, secondControls, 1, Commands.LoadCampaign), Codes.Ok)

		play(first, firstControls, 1)
		expect.result(request(first, firstControls, 1, Commands.SaveCampaign), Codes.Ok)
		local newer = stored(backend, 1)

		expect.result(request(second, secondControls, 1, Commands.GetSaveInfo), Codes.Ok)
		play(second, secondControls, 1)
		expect.result(request(second, secondControls, 1, Commands.SaveCampaign), Codes.SaveConflict)
		expect.deepEqual(stored(backend, 1), newer)
		expect.result(request(second, secondControls, 1, Commands.SaveCampaign), Codes.OverwriteRequired, "not stuck for good")
	end)

	t.test("a save that cannot be loaded is never autosaved over", function()
		local backend = backendWithOldSave()
		local record = stored(backend, 1)
		record.schemaVersion = 99
		backend.store.host_1 = fx.codec.encode(record)
		local newer = stored(backend, 1)

		local host, controls = server(backend, 1, "stark")
		expect.result(request(host, controls, 1, Commands.LoadCampaign), Codes.InvalidSave)
		play(host, controls, 1)
		expect.result(autosave(host), Codes.OverwriteRequired)
		expect.deepEqual(stored(backend, 1), newer)
	end)

	t.test("a failing autosave is reported once, not every time", function()
		local backend = backendWithOldSave()
		local host, controls = server(backend, 1, "lannister")
		play(host, controls, 1)
		autosave(host)
		expect.equal(#failureEvents(host), 1)
		play(host, controls, 1)
		expect.result(autosave(host), Codes.OverwriteRequired)
		expect.equal(#failureEvents(host), 0)
	end)

	-- Two players; user 1 hosts, and both have saved progress behind them.
	local function twoPlayers()
		local backend, inner, control = hookedBackend()
		local host, controls = server(backend, 1, "stark")
		join(host, 2, "lannister")
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok)
		play(host, controls, 1)
		return host, controls, inner, control
	end

	t.test("a departing host is still saved after a failed write, while others play on", function()
		local host, controls, inner, control = twoPlayers()
		control.failing = true
		host:playerLeft(1)
		control.failing = false
		play(host, controls, 2)
		autosave(host)
		expect.deepEqual(stored(inner, 1).summary.date, host.sim.state.clock.date)
	end)

	t.test("a host who leaves during a write is still saved", function()
		local host, controls, inner, control = twoPlayers()
		control.beforeUpdate = function()
			play(host, controls, 1)
			host:playerLeft(1)
		end
		autosave(host)
		autosave(host) -- the next turn of the loop, or shutdown
		expect.deepEqual(stored(inner, 1).summary.date, host.sim.state.clock.date)
	end)

	t.test("a write that landed despite an error is not mistaken for another server's", function()
		local backend, inner, control = hookedBackend()
		local host, controls = server(backend, 1, "stark")
		control.errorAfterWrite = true
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok)
		play(host, controls, 1)
		expect.result(autosave(host), Codes.Ok)
		expect.deepEqual(stored(inner, 1).summary.date, host.sim.state.clock.date)
	end)

	t.test("only the host is told that saving fails, and a new host is told why", function()
		local backend = backendWithOldSave()
		local host, controls = server(backend, 1, "lannister")
		play(host, controls, 1)
		autosave(host)
		host:collectReplication(true)
		expect.truthy(host:syncPayload(1).session.saveFailing, "the host sees the mark")
		join(host, 2, "tyrell")
		expect.falsy(host:syncPayload(2).session.saveFailing, "a guest does not")
		host.sim:context().journal:markSession()
		play(host, controls, 1)
		autosave(host)
		for _, message in host:collectReplication(true) do
			for _, event in message.payload.events or {} do
				expect.falsy(event.kind == "SaveFailed" and message.userId ~= 1, "a guest is not sent the failure")
			end
		end
		-- User 2 has an old save of their own, and becomes host.
		local theirs, theirControls = server(backend, 2, "tyrell")
		expect.result(request(theirs, theirControls, 2, Commands.SaveCampaign), Codes.Ok)
		host:playerLeft(1)
		host:collectReplication(true)
		play(host, controls, 2)
		autosave(host)
		expect.equal(#failureEvents(host), 1, "announced to the new host")
		expect.truthy(host:syncPayload(2).session.saveFailing, "and marked for them")
	end)

	t.test("a load is not applied once the host who asked has left", function()
		local host, controls, _, control = twoPlayers()
		local before
		control.beforeGet = function()
			host:playerLeft(1)
			before = fx.TableUtil.deepCopy(host.sim.state)
		end
		expect.result(request(host, controls, 1, Commands.LoadCampaign), Codes.NotAuthorized)
		expect.deepEqual(host.sim.state, before)
	end)

	t.test("a confirmed replacement is not asked for again if its write fails", function()
		local backend, inner, control = hookedBackend()
		local old, oldControls = server(backend, 1, "stark")
		expect.result(request(old, oldControls, 1, Commands.SaveCampaign), Codes.Ok)
		local host, controls = server(backend, 1, "lannister")
		play(host, controls, 1)
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.OverwriteRequired)
		control.failing = true
		expect.result(host:handleRequest(1, Commands.OverwriteSave, nil), Codes.StorageUnavailable)
		control.failing = false
		expect.result(autosave(host), Codes.Ok)
		expect.equal(stored(inner, 1).summary.hostHouseId, "lannister")
	end)

	t.test("stored data that is not a save can still be replaced once confirmed", function()
		local backend = newBackend()
		backend.store.host_1 = fx.codec.encode({ note = "not a campaign", revision = 5 })
		local host, controls = server(backend, 1, "stark")
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.OverwriteRequired)
		expect.result(host:handleRequest(1, Commands.OverwriteSave, nil), Codes.Ok)
		expect.equal(stored(backend, 1).summary.hostHouseId, "stark")
	end)

	t.test("loading never writes over the very save being asked for", function()
		local host, controls, inner, control = twoPlayers()
		local old = stored(inner, 1)
		control.failing = true
		host:playerLeft(1) -- their progress is owed
		host:playerJoined(1, "Player1")
		play(host, controls, 2)
		host:playerLeft(2) -- user 1 hosts again
		control.failing = false
		expect.result(request(host, controls, 1, Commands.LoadCampaign), Codes.Ok)
		expect.deepEqual(host.sim.state.clock.date, old.summary.date, "the stored save was loaded")
		expect.deepEqual(stored(inner, 1), old, "and not overwritten first")
	end)

	t.test("a load waits for a departed host's unsaved progress", function()
		local host, controls, inner, control = twoPlayers()
		control.failing = true
		host:playerLeft(1)
		local before = fx.TableUtil.deepCopy(host.sim.state)
		expect.result(request(host, controls, 2, Commands.LoadCampaign), Codes.StorageUnavailable)
		expect.deepEqual(host.sim.state, before, "the campaign they are owed is not replaced")
		control.failing = false
		expect.result(request(host, controls, 2, Commands.LoadCampaign), Codes.NoSave, "user 2 has no save")
		expect.deepEqual(stored(inner, 1).summary.date, host.sim.state.clock.date)
	end)

	t.test("a host who leaves while a debt is being paid is not skipped", function()
		local host, controls, _, control = twoPlayers()
		control.failing = true
		host:playerLeft(1)
		control.failing = false
		expect.result(request(host, controls, 2, Commands.SaveCampaign), Codes.Ok)
		control.beforeUpdate = function()
			host:playerLeft(2)
		end
		host:writeOwedSaves()
		expect.equal(next(host.owedSaves), nil)
	end)

	t.test("a change made while a save is being written is still unsaved", function()
		local inner = newBackend()
		local during
		local slow = {
			name = "Slow",
			persistent = true,
			get = function(_, key)
				return inner:get(key)
			end,
			update = function(_, key, transform)
				local action = during
				during = nil
				if action then
					action()
				end
				return inner:update(key, transform)
			end,
		}
		local host, controls = server(slow, 1, "stark")
		play(host, controls, 1)
		during = function()
			expect.result(host:handleRequest(1, Commands.DevelopProvince, { provinceId = "winterfell" }), Codes.Ok)
		end
		expect.result(request(host, controls, 1, Commands.SaveCampaign), Codes.Ok)
		expect.truthy(host:shouldAutosave(), "the development made during the write is not saved yet")
	end)
end
