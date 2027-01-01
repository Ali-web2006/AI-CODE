-- Scenario N — Roblox adapters: the server's services are loaded with stand-ins for Players,
-- DataStoreService, the remotes and the task library, so their wiring is checked without Studio.

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")

return function(t)
	local vr, fx, expect = t.vr, t.fx, t.expect
	local Commands = fx.Protocol.Commands

	local function signal()
		local handlers = {}
		return {
			Connect = function(_, handler)
				table.insert(handlers, handler)
			end,
			Fire = function(_, ...)
				for _, handler in handlers do
					handler(...)
				end
			end,
		}
	end

	-- Loads a module of ServerScriptService.Services with the given engine stand-ins.
	local function loadService(name: string, engine: { [string]: any })
		local node = vr.game.ServerScriptService.Services[name]
		local fakeGame = {
			GetService = function(_, service)
				return engine.services[service] or vr.game:GetService(service)
			end,
			BindToClose = function(_, handler)
				engine.onClose = handler
			end,
		}
		local environment = {
			script = node,
			game = fakeGame,
			require = vr.requireInstance,
			Instance = engine.Instance,
			task = engine.task,
			Enum = { DataStoreRequestType = { GetAsync = { Name = "GetAsync" }, UpdateAsync = { Name = "UpdateAsync" } } },
		}
		return luau.load(fs.readFile(vr.pathOf(node)), { debugName = name, environment = environment })()
	end

	local function persistenceEngine()
		local engine = { services = {}, stores = {} }
		engine.services.DataStoreService = {
			GetDataStore = function(_, storeName)
				table.insert(engine.stores, storeName)
				return { GetAsync = function() end }
			end,
			GetRequestBudgetForRequestType = function()
				return 100
			end,
		}
		engine.services.HttpService = {
			JSONEncode = function(_, value)
				return serde.encode("json", value)
			end,
			JSONDecode = function(_, text)
				return serde.decode("json", text)
			end,
		}
		return engine
	end

	t.test("live servers use the production save store and Studio the development one", function()
		local persistence = fx.GameConfig.Persistence
		for environment, storeName in { production = persistence.ProductionDataStoreName, development = persistence.DevelopmentDataStoreName } do
			local engine = persistenceEngine()
			local setup = loadService("PersistenceService", engine).setup(environment, "session", function() end)
			expect.deepEqual(engine.stores, { storeName }, environment)
			expect.truthy(setup.status.persistent, "the DataStore is used")
		end
	end)

	t.test("remotes pass the caller, command and payload to the host and send it updates", function()
		local created = {}
		local fired = {}
		local engine = {
			services = {
				Players = {
					GetPlayerByUserId = function(_, userId)
						return { UserId = userId }
					end,
				},
			},
			Instance = {
				new = function(className)
					local object = { ClassName = className }
					function object.FireClient(_, player, payload)
						table.insert(fired, { player.UserId, payload })
					end
					object.OnServerEvent = {
						Connect = function(_, handler)
							object.handler = handler
						end,
					}
					table.insert(created, object)
					return object
				end,
			},
		}
		local calls = {}
		local host = {
			handleRequest = function(_, userId, command, payload)
				table.insert(calls, { userId, command, payload })
				return "handled"
			end,
			requestSync = function(_, userId)
				return userId
			end,
		}
		local asked = {}
		local remotes = loadService("RemoteService", engine).start(host, function(characterId)
			table.insert(asked, characterId)
		end)
		local byName = {}
		for _, object in created do
			byName[object.Name] = object
		end
		expect.equal(byName.Command.OnServerInvoke({ UserId = 7 }, "DevelopProvince", { provinceId = "pyke" }), "handled")
		expect.deepEqual(calls, { { 7, "DevelopProvince", { provinceId = "pyke" } } })
		expect.equal(byName.Sync.OnServerInvoke({ UserId = 9 }), 9)
		byName.Avatar.handler({ UserId = 7 }, "jon_arryn")
		expect.deepEqual(asked, { "jon_arryn" })
		remotes.send({ { userId = 4, payload = { seq = 1 } } })
		expect.deepEqual(fired, { { 4, { seq = 1 } } })
	end)

	-- The real campaign service around a real host with in-memory storage.
	local function running(backend: any?)
		local host, controls = fx.newHost({ backend = backend })
		local engine: any
		engine = {
			services = {
				Players = {
					PlayerAdded = signal(),
					PlayerRemoving = signal(),
					GetPlayers = function()
						return {}
					end,
				},
				RunService = { Heartbeat = signal() },
			},
			task = {
				spawn = function(loop)
					engine.autosaveLoop = loop -- it never ends: a test drives it as a coroutine
				end,
				wait = function()
					coroutine.yield()
				end,
			},
		}
		local sent = {}
		loadService("CampaignService", engine).start(host, {
			send = function(messages)
				table.move(messages, 1, #messages, #sent + 1, sent)
			end,
		})
		local player = { UserId = 1, DisplayName = "Alys" }
		engine.services.Players.PlayerAdded:Fire(player)
		expect.equal(host:handleRequest(1, Commands.SelectHouse, { houseId = "stark" }).code, "Ok")
		expect.equal(host:handleRequest(1, Commands.DebugAdvanceMonth, nil).code, "Ok")
		local function savedDate()
			local record = controls.backend:get("host_1")
			return record and record.summary.date
		end
		return { host = host, engine = engine, player = player, sent = sent, savedDate = savedDate }
	end

	t.test("the heartbeat sends the campaign's updates", function()
		local game = running()
		game.engine.services.RunService.Heartbeat:Fire(1)
		expect.truthy(#game.sent > 0)
	end)

	t.test("shutdown saves whether it comes before or after the player's removal", function()
		for _, shutdownFirst in { true, false } do
			local game = running()
			local remove = function()
				game.engine.services.Players.PlayerRemoving:Fire(game.player)
			end
			if shutdownFirst then
				game.engine.onClose()
				remove()
			else
				remove()
				game.engine.onClose()
			end
			expect.deepEqual(game.savedDate(), game.host.sim.state.clock.date, `shutdown first: {shutdownFirst}`)
		end
	end)

	t.test("shutdown waits for a write in progress, then saves what is left", function()
		local inner = fx.InMemoryBackend.new(fx.codec)
		local hold = false
		local game = running({
			name = "Slow",
			persistent = true,
			get = function(_, key)
				return inner:get(key)
			end,
			update = function(_, key, transform)
				if hold then
					hold = false
					coroutine.yield()
				end
				return inner:update(key, transform)
			end,
		})
		hold = true
		local writing = coroutine.create(function()
			game.host:saveForHost("autosave")
		end)
		coroutine.resume(writing)
		expect.equal(game.host:handleRequest(1, Commands.DebugAdvanceMonth, nil).code, "Ok", "a change during the write")
		local closing = coroutine.create(game.engine.onClose)
		coroutine.resume(closing)
		expect.equal(coroutine.status(closing), "suspended", "shutdown is waiting")
		coroutine.resume(writing)
		coroutine.resume(closing)
		expect.equal(coroutine.status(closing), "dead")
		expect.deepEqual(inner:get("host_1").summary.date, game.host.sim.state.clock.date)
	end)

	t.test("the autosave loop saves", function()
		local game = running()
		local loop = coroutine.create(game.engine.autosaveLoop)
		coroutine.resume(loop) -- runs to its first wait
		coroutine.resume(loop) -- one interval later
		expect.deepEqual(game.savedDate(), game.host.sim.state.clock.date)
	end)
end
