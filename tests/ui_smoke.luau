--[[
	UI smoke test (Lune): runs the real client code against the real server pipeline, headlessly.

	How it works:
	  * Every Instance the client creates is a real @lune/roblox Instance behind a thin proxy, so
	    every property assignment is validated against Roblox's reflection database (unknown
	    property names and wrong value types raise errors).
	  * The proxy emulates what Lune lacks: signals (Activated, MouseEnter, ...), attribute and
	    property-changed signals, AbsoluteSize, Players.LocalPlayer, UserInputService, TweenService,
	    GuiService.MenuOpened.
	  * RemoteFunction:InvokeServer is routed to an in-process CampaignHost; replication messages
	    are deep-copied (as the network would) and fired through StateDelta.OnClientEvent.
	  * The test then plays the core loop by "clicking" real buttons found by their text.

	It verifies that the client code runs without errors and that clicks produce the right server
	requests and on-screen results. Visual layout and real input devices still need Studio
	(docs/TEST_PLAN.md).

	Usage:
	  rojo build default.project.json -o build/IronThrone.rbxl
	  lune run tests/ui_smoke.luau build/IronThrone.rbxl
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local placePath = process.args[1] or "build/IronThrone.rbxl"
local place = roblox.deserializePlace(fs.readFile(placePath))

local failures = 0
local handlerErrors = {}
local function check(condition: any, message: string)
	if condition then
		print(`  ok    {message}`)
	else
		failures += 1
		print(`  FAIL  {message}`)
	end
end

-- Signals --------------------------------------------------------------------------------------

local function newSignal()
	local handlers = {}
	local signal = {}
	function signal:Connect(fn)
		local entry = { fn = fn, connected = true }
		table.insert(handlers, entry)
		return {
			Disconnect = function()
				entry.connected = false
			end,
		}
	end
	function signal:Fire(...)
		for _, entry in table.clone(handlers) do
			if entry.connected then
				local ok, err = xpcall(entry.fn, debug.traceback, ...)
				if not ok then
					table.insert(handlerErrors, tostring(err))
				end
			end
		end
	end
	-- How many handlers are connected (the test's view of whether anything listens).
	function signal:connectedCount(): number
		local count = 0
		for _, entry in handlers do
			if entry.connected then
				count += 1
			end
		end
		return count
	end
	return signal
end

-- Instance proxies -----------------------------------------------------------------------------

local EVENTS = {
	MouseEnter = true, MouseLeave = true, Activated = true, MouseButton1Click = true, InputBegan = true,
	InputChanged = true, InputEnded = true, TouchLongPress = true, AncestryChanged = true, Changed = true,
	OnClientEvent = true, OnServerEvent = true, ChildAdded = true, ChildRemoved = true,
}
local VIEWPORT = roblox.Vector2.new(1280, 720)

local reals = setmetatable({}, { __mode = "k" })
local sizeOverrides = setmetatable({}, { __mode = "k" }) -- AbsoluteSize of a proxy other than VIEWPORT
local workspaceCamera = setmetatable({}, { __mode = "k" }) -- the Workspace proxy's CurrentCamera
local proxies = setmetatable({}, { __mode = "k" })
local signals = setmetatable({}, { __mode = "k" })
local remoteRouter: { [string]: (...any) -> ...any } = {}

local wrap
local function unwrap(value)
	if type(value) == "table" and reals[value] then
		return reals[value]
	end
	return value
end

local function signalFor(proxy, key: string)
	local set = signals[proxy]
	if not set then
		set = {}
		signals[proxy] = set
	end
	if not set[key] then
		set[key] = newSignal()
	end
	return set[key]
end

local methods = {}
function methods.WaitForChild(self, name)
	local child = reals[self]:FindFirstChild(name)
	if not child then
		error(`WaitForChild would wait forever for {name} under {reals[self]:GetFullName()}`, 2)
	end
	return wrap(child)
end
function methods.FindFirstChild(self, name, recursive)
	local child = reals[self]:FindFirstChild(name, recursive)
	return child and wrap(child)
end
function methods.FindFirstChildOfClass(self, className)
	local child = reals[self]:FindFirstChildOfClass(className)
	return child and wrap(child)
end
function methods.Clone(self)
	return wrap(reals[self]:Clone())
end
-- Moves every part so that the model's PrimaryPart ends up at `target`.
function methods.PivotTo(self, target)
	local model = reals[self]
	local pivot = model.PrimaryPart.CFrame
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.CFrame = target * pivot:ToObjectSpace(part.CFrame)
		end
	end
end
local accessories = setmetatable({}, { __mode = "k" })
local function accessoriesOf(description)
	return accessories[description] or {}
end
function methods.SetAccessories(self, list, includeRigid)
	assert(reals[self].ClassName == "HumanoidDescription" and includeRigid, "SetAccessories")
	for _, entry in list do
		assert(type(entry.AssetId) == "number" and typeof(entry.AccessoryType) == "EnumItem", "accessory entry")
	end
	accessories[self] = list
end
local playing = setmetatable({}, { __mode = "k" }) -- animator -> the animation id it loops
function methods.LoadAnimation(self, animation)
	local animator, id = self, animation.AnimationId
	local track = { Looped = false }
	function track:Play()
		playing[animator] = if self.Looped then id else nil
	end
	return track
end
function methods.GetChildren(self)
	local list = {}
	for _, child in reals[self]:GetChildren() do
		table.insert(list, wrap(child))
	end
	return list
end
function methods.GetDescendants(self)
	local list = {}
	for _, child in reals[self]:GetDescendants() do
		table.insert(list, wrap(child))
	end
	return list
end
function methods.IsA(self, className)
	return reals[self]:IsA(className)
end
function methods.Destroy(self)
	reals[self]:Destroy()
end
function methods.ClearAllChildren(self)
	reals[self]:ClearAllChildren()
end
function methods.IsDescendantOf(self, other)
	local target = unwrap(other)
	if type(target) == "table" then
		return true -- the fake DataModel
	end
	return reals[self]:IsDescendantOf(target)
end
function methods.GetFullName(self)
	return reals[self]:GetFullName()
end
function methods.SetAttribute(self, name, value)
	reals[self]:SetAttribute(name, value)
	signalFor(self, `attr:{name}`):Fire()
end
function methods.GetAttribute(self, name)
	return reals[self]:GetAttribute(name)
end
function methods.GetAttributeChangedSignal(self, name)
	return signalFor(self, `attr:{name}`)
end
function methods.GetPropertyChangedSignal(self, name)
	return signalFor(self, `prop:{name}`)
end
-- Path2D's control points are a datatype Lune does not have; the shim keeps them on the proxy.
local controlPoints = setmetatable({}, { __mode = "k" })
function methods.SetControlPoints(self, points)
	assert(reals[self].ClassName == "Path2D", "SetControlPoints on a non-Path2D")
	assert(type(points) == "table" and #points >= 2, "a Path2D needs at least two control points")
	for _, point in points do
		assert(type(point) == "table" and point.isControlPoint, "control points must be Path2DControlPoint values")
	end
	controlPoints[self] = points
end
function methods.GetControlPoints(self)
	return controlPoints[self] or {}
end
function methods.GetMaxControlPoints(_self)
	return 64 -- small, so the test also exercises splitting long outlines
end
function methods.FireServer(self, ...)
	local route = remoteRouter[reals[self].Name]
	assert(route, `no server route for remote {reals[self].Name}`)
	route(...)
end
function methods.InvokeServer(self, ...)
	local route = remoteRouter[reals[self].Name]
	assert(route, `no server route for remote {reals[self].Name}`)
	return route(...)
end

local Proxy = {}
Proxy.__index = function(self, key)
	local method = methods[key]
	if method then
		return method
	end
	if EVENTS[key] then
		return signalFor(self, key)
	end
	if key == "AbsoluteSize" then
		return sizeOverrides[self] or VIEWPORT
	elseif key == "AbsolutePosition" then
		return roblox.Vector2.zero
	end
	if key == "CurrentCamera" and workspaceCamera[self] then
		return workspaceCamera[self]
	end
	local real = reals[self]
	local value = real[key]
	if typeof(value) == "Instance" then
		return wrap(value)
	end
	return value
end
Proxy.__newindex = function(self, key, value)
	local real = reals[self]
	real[key] = unwrap(value)
	local set = signals[self]
	if set and set[`prop:{key}`] then
		set[`prop:{key}`]:Fire()
	end
	local parentSignals = key == "Parent" and value and signals[value]
	if parentSignals and parentSignals.ChildAdded then
		parentSignals.ChildAdded:Fire(self)
	end
end
Proxy.__tostring = function(self)
	return reals[self].Name
end

wrap = function(real)
	local proxy = proxies[real]
	if not proxy then
		proxy = setmetatable({}, Proxy)
		proxies[real] = proxy
		reals[proxy] = real
	end
	return proxy
end

local ShimInstance = {
	new = function(className, parent)
		local proxy = wrap(roblox.Instance.new(className))
		if parent then
			proxy.Parent = parent
		end
		return proxy
	end,
}

-- Fake engine services -------------------------------------------------------------------------

local describedAvatars = {}
local brokenAssets = {}
local playerGui = wrap(roblox.Instance.new("Folder"))
playerGui.Name = "PlayerGui"
local camera = { ViewportSize = VIEWPORT, CameraType = roblox.Enum.CameraType.Custom, CFrame = roblox.CFrame.new(0, 10, 0), FieldOfView = 70 }
local viewportChanged = newSignal()
function camera:GetPropertyChangedSignal()
	return viewportChanged
end
local downloads = { held = false, asked = {} }
local services = {
	ContentProvider = {
		PreloadAsync = function(_, list, callback)
			for _, instance in list do
				downloads.asked[instance.Name] = true
			end
			while downloads.held do
				task.wait()
			end
			if callback then
				for _, instance in list do
					callback(instance.Name, roblox.Enum.AssetFetchStatus.Success)
				end
			end
		end,
	},
	Players = {
		LocalPlayer = {
			Name = "Tester",
			DisplayName = "Tester",
			UserId = 1,
			WaitForChild = function(_, name)
				assert(name == "PlayerGui", name)
				return playerGui
			end,
		},
		-- Stands for the avatar service of Roblox: a rig with a root and a head.
		CreateHumanoidModelFromDescriptionAsync = function(_, description, rigType)
			assert(rigType == roblox.Enum.HumanoidRigType.R15, "avatars are R15")
			table.insert(describedAvatars, description)
			-- brokenAssets[id] is "error" (the call fails) or "missing" (the item is left off).
			local worn = {}
			for _, entry in accessoriesOf(description) do
				local broken = brokenAssets[entry.AssetId]
				assert(broken ~= "error", `asset {entry.AssetId} failed to load`)
				if not broken then
					table.insert(worn, entry)
				end
			end
			for _, part in { "Head", "Torso" } do
				assert(not brokenAssets[description[part]], `{part} failed to load`)
			end
			local rig = roblox.Instance.new("Model")
			for _, entry in worn do
				local accessory = roblox.Instance.new("Accessory")
				accessory.Name = tostring(entry.AssetId)
				accessory.AccessoryType = entry.AccessoryType
				accessory.Parent = rig
			end
			for _, spec in { { "HumanoidRootPart", 3 }, { "Head", 4.5 } } do
				local part = roblox.Instance.new("Part")
				part.Name = spec[1]
				part.Size = roblox.Vector3.new(2, 2, 1)
				part.CFrame = roblox.CFrame.new(7, spec[2], 7)
				part.Parent = rig
			end
			local humanoid = roblox.Instance.new("Humanoid")
			humanoid.HipHeight = 2
			humanoid.Parent = rig
			return wrap(rig)
		end,
	},
	UserInputService = {
		InputBegan = newSignal(),
		InputChanged = newSignal(),
		InputEnded = newSignal(),
		TouchPinch = newSignal(),
		GetMouseLocation = function()
			return roblox.Vector2.zero
		end,
	},
	TweenService = {
		-- A tween arrives at once.
		Create = function(_, instance, _info, goal)
			return {
				Play = function()
					for key, value in goal do
						instance[key] = value
					end
				end,
			}
		end,
	},
	StarterGui = { SetCoreGuiEnabled = function() end },
	-- The Roblox menu (Esc opens it); the test fires MenuOpened to stand for it.
	GuiService = { MenuOpened = newSignal() },
	Workspace = wrap(place:GetService("Workspace")),
	RunService = {
		IsStudio = function()
			return true
		end,
		-- Frames: the test fires RenderStepped itself (settle(), below).
		RenderStepped = newSignal(),
	},
}

-- Runs frames of 1/60 s until the map camera's motion has ended (it disconnects from
-- RenderStepped then); at most ten seconds of frames. Returns whether it ended.
local renderStepped = services.RunService.RenderStepped
local function settle(): boolean
	for _ = 1, 600 do
		if renderStepped:connectedCount() == 0 then
			return true
		end
		renderStepped:Fire(1 / 60)
	end
	return renderStepped:connectedCount() == 0
end
local fakeGame = {}
function fakeGame:GetService(name)
	if services[name] then
		return services[name]
	end
	return wrap(place:GetService(name))
end

-- Module loader --------------------------------------------------------------------------------

local datatypes = {
	"Axes", "BrickColor", "CFrame", "Color3", "ColorSequence", "ColorSequenceKeypoint", "Enum", "Faces", "Font",
	"NumberRange", "NumberSequence", "NumberSequenceKeypoint", "Rect", "UDim", "UDim2", "Vector2", "Vector3",
}
local cache = {}
-- Lune's CFrame.lookAt turns a tilted camera the wrong way, so the code under test gets a right one.
local CFrameFixed = setmetatable({
	lookAt = function(at, target, upward)
		if upward then
			return roblox.CFrame.lookAt(at, target, upward) -- the map's top-down cameras
		end
		local look = (target - at).Unit
		local right = look:Cross(roblox.Vector3.new(0, 1, 0)).Unit
		return roblox.CFrame.fromMatrix(at, right, right:Cross(look), -look)
	end,
}, { __index = roblox.CFrame })
local function requireModule(module)
	local real = unwrap(module)
	if cache[real] then
		return cache[real].value
	end
	assert(real.ClassName == "ModuleScript", `require target {real:GetFullName()} is not a ModuleScript`)
	local env = {
		script = wrap(real),
		game = fakeGame,
		workspace = services.Workspace,
		require = requireModule,
		Instance = ShimInstance,
		task = task,
		warn = function(...)
			local parts = table.pack(...)
			local text = {}
			for i = 1, parts.n do
				table.insert(text, tostring(parts[i]))
			end
			table.insert(handlerErrors, table.concat(text, " "))
		end,
	}
	for _, name in datatypes do
		env[name] = (roblox :: any)[name]
	end
	env.CFrame = CFrameFixed
	env.Path2DControlPoint = {
		new = function(position, left, right)
			assert(typeof(position) == "UDim2", "Path2DControlPoint position must be a UDim2")
			return { isControlPoint = true, Position = position, LeftTangent = left, RightTangent = right }
		end,
	}
	-- Lune has no TweenInfo datatype; tweens are inert in this test (TweenService is faked).
	env.TweenInfo = {
		new = function(...)
			return table.pack(...)
		end,
	}
	local value = luau.load(real.Source, { debugName = real:GetFullName(), environment = env })()
	cache[real] = { value = value }
	return value
end

local function requirePath(path: string)
	local node = place
	for part in string.gmatch(path, "[^%.]+") do
		node = node:FindFirstChild(part) or error(`missing {part} in {path}`)
	end
	return requireModule(node)
end

-- Server: an in-process campaign host with in-memory persistence -------------------------------

local GameConfig = requirePath("ReplicatedStorage.Shared.Config.GameConfig")
local Diagnostics = requirePath("ServerScriptService.Simulation.Diagnostics")
local CampaignHost = requirePath("ServerScriptService.App.CampaignHost")
local CampaignRepository = requirePath("ServerScriptService.App.CampaignRepository")
local InMemoryBackend = requirePath("ServerScriptService.App.InMemoryBackend")
local Protocol = requirePath("ReplicatedStorage.Shared.Net.Protocol")

local codec = {
	encode = function(value)
		return serde.encode("json", value)
	end,
	decode = function(text)
		return serde.decode("json", text)
	end,
}
local clock = { now = 0 }
local serverLog = {}
local backend = InMemoryBackend.new(codec)
local host = CampaignHost.new({
	config = GameConfig,
	environment = "development",
	seed = 1337,
	campaignId = "ui-smoke",
	now = function()
		return clock.now
	end,
	wallClock = function()
		return 1700000000
	end,
	diagnostics = Diagnostics.new(function(level, line)
		table.insert(serverLog, `{level}: {line}`)
	end, function()
		return clock.now
	end, 0),
	repository = CampaignRepository.new({
		backend = backend,
		codec = codec,
		config = GameConfig.Persistence,
		sleep = function() end,
		sessionId = "ui-smoke",
	}),
	persistence = { available = true, backendName = backend.name, persistent = false, reason = "in-memory storage" },
})

-- The host already has a save from an earlier session.
do
	local CampaignSerializer = requirePath("ServerScriptService.App.CampaignSerializer")
	backend:update("host_1", function()
		local record = CampaignSerializer.serialize(host.sim.state, 1600000000, "stark")
		record.revision = 1
		return record
	end)
end

-- Remotes as the server would create them.
local net = roblox.Instance.new("Folder")
net.Name = Protocol.RemoteFolderName
for _, spec in { { "RemoteFunction", Protocol.Remotes.Command }, { "RemoteFunction", Protocol.Remotes.Sync }, { "RemoteEvent", Protocol.Remotes.StateDelta }, { "RemoteEvent", Protocol.Remotes.Avatar } } do
	local remote = roblox.Instance.new(spec[1])
	remote.Name = spec[2]
	remote.Parent = net
end
net.Parent = place:GetService("ReplicatedStorage")
workspaceCamera[services.Workspace] = camera
place:GetService("Lighting").ClockTime = 14 -- Lune gives a fresh place no time of day
local castle = roblox.Instance.new("Model")
castle.Name = "winterfell-full-size"
for _, mesh in {
	{ "Wall100ft_stone", -100, 20, 0, 4, 46, 200 },
	{ "Wall100ft_stone", 100, 20, 0, 4, 46, 200 },
	{ "PathMain_path", 0, 3, 300, 20, 2, 400 },
	{ "Wolfswood1", 600, 30, -800, 100, 60, 100 },
} do
	local group = roblox.Instance.new("Model")
	group.Name = mesh[1]
	local part = roblox.Instance.new("MeshPart")
	part.Size = roblox.Vector3.new(mesh[5], mesh[6], mesh[7])
	part.CFrame = roblox.CFrame.new(mesh[2], mesh[3], mesh[4])
	part.Parent = group
	group.Parent = castle
end
castle.Parent = place:GetService("Workspace")
requirePath("ServerScriptService.Services.SceneService").start() -- as Bootstrap does

local AvatarService = requirePath("ServerScriptService.Services.AvatarService")
AvatarService.retryDelay, AvatarService.cooldown = 0, 0
remoteRouter[Protocol.Remotes.Avatar] = AvatarService.request -- as RemoteService does
-- Three catalogue items that will not load: Tywin's coat, Mace's doublet and Balon's head.
brokenAssets[102721857122156] = "error"
brokenAssets[109973384282379] = "missing"
brokenAssets[17343379770] = "error"
-- Eyebrows that never show as an accessory, and a Roblox hair that no outfit can load.
brokenAssets[10725837187] = "missing"
brokenAssets[6993758617] = "missing"
AvatarService.start() -- as Bootstrap does
-- Lets the server's builds run to their end (each retry gives up a frame).
local function letBuildsFinish()
	for _ = 1, 20 do
		task.wait()
	end
end
letBuildsFinish()
local avatarsAtStart = {}
for _, child in place:GetService("ReplicatedStorage"):FindFirstChild("CharacterAvatars"):GetChildren() do
	avatarsAtStart[child.Name] = true
end
-- The failed builds say so; anything else would be a real error.
local avatarWarnings = 0
for i = #handlerErrors, 1, -1 do
	if string.find(handlerErrors[i], "[IronThrone][Avatars]", 1, true) then
		avatarWarnings += 1
		table.remove(handlerErrors, i)
	end
end

local function networkCopy(value)
	return serde.decode("json", serde.encode("json", value))
end
local requestLog = {}
remoteRouter[Protocol.Remotes.Command] = function(commandName, payload)
	table.insert(requestLog, commandName)
	return networkCopy(host:handleRequest(1, commandName, networkCopy(payload)))
end
remoteRouter[Protocol.Remotes.Sync] = function()
	return networkCopy(host:requestSync(1))
end
local deltaRemote = wrap(net:FindFirstChild(Protocol.Remotes.StateDelta))

local function pump()
	for _, message in host:collectReplication(true) do
		if message.userId == 1 then
			deltaRemote.OnClientEvent:Fire(networkCopy(message.payload))
		end
	end
end

-- Client --------------------------------------------------------------------------------------

host:playerJoined(1, "Tester")
local NetClient = requirePath("StarterPlayer.StarterPlayerScripts.Controllers.NetClient")
local StateController = requirePath("StarterPlayer.StarterPlayerScripts.Controllers.StateController")
local UIController = requirePath("StarterPlayer.StarterPlayerScripts.Controllers.UIController")

print("Client startup")
NetClient.connect()
UIController.start()
StateController.start()
pump()

local store = StateController.store
check(store.ready, "client received the full snapshot")

local function guiRoot()
	return playerGui:FindFirstChild("IronThroneMain")
end

local function findByText(text: string, className: string?)
	for _, descendant in reals[playerGui]:GetDescendants() do
		local ok, value = pcall(function()
			return descendant.Text
		end)
		if ok and value == text and (className == nil or descendant.ClassName == className) then
			local visible = true
			local node = descendant
			while node and node ~= reals[playerGui] do
				local hasVisible, isVisible = pcall(function()
					return node.Visible
				end)
				if hasVisible and isVisible == false then
					visible = false
					break
				end
				node = node.Parent
			end
			if visible then
				return wrap(descendant)
			end
		end
	end
	return nil
end

local function findContaining(fragment: string)
	for _, descendant in reals[playerGui]:GetDescendants() do
		local ok, value = pcall(function()
			return descendant.Text
		end)
		if ok and type(value) == "string" and string.find(value, fragment, 1, true) then
			return wrap(descendant)
		end
	end
	return nil
end

local function click(button)
	button.Activated:Fire()
	pump()
end

-- Home screen: a host with a save is shown their lord first.
local lobby = guiRoot().Root.Lobby
check(lobby.Visible, "the home screen is shown before a house is chosen")
task.wait(0)
pump()
local opening = lobby:FindFirstChild("Opening", true)
check(opening.Visible and findByText("Continue", "TextButton") ~= nil and findByText("New game", "TextButton") ~= nil, "a host with a save is offered Continue and New game")
check(opening:FindFirstChild("eddard_stark", true) ~= nil and opening:FindFirstChild("Landscape", true) ~= nil, "their lord from the save stands in his own country")
check(findByText("Iron Throne", "TextLabel") ~= nil and findContaining("Local Test") == nil, "under the title Iron Throne")
check(findContaining("Tester (host)") ~= nil and findContaining("Last save:") ~= nil, "with the save's details and the players")
do
	local hidden = lobby:FindFirstChild("Map", true)
	settle()
	hidden.MouseEnter:Fire()
	local before = hidden:FindFirstChild("Canvas").Size
	services.UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseWheel, Position = roblox.Vector3.new(300, 360, 1) })
	settle()
	check(hidden:FindFirstChild("Canvas").Size == before, "the wheel does not zoom the map hidden behind the opening screen")
end
click(findByText("Continue", "TextButton"))
check(store:myHouseId() == "stark" and guiRoot().Root.Game.Visible, "Continue loads the save and leads its house")

-- Change house: the campaign is running now, so the map table comes straight up.
clock.now += 30
click(findByText("Campaign", "TextButton"))
click(findByText("Change house", "TextButton"))
check(lobby.Visible and not opening.Visible, "back from a game, the map table")
check(lobby:FindFirstChild("Map", true) ~= nil and guiRoot().Root.Game:FindFirstChild("Map", true) == nil, "the one map is on the home screen")
check(lobby:FindFirstChild("MapModes", true).Visible == false, "without its map mode box")
local Content0 = requirePath("ReplicatedStorage.Shared.Data.Content")
local crests = 0
for _, houseId in Content0.houseIds do
	if lobby:FindFirstChild(`Crest_{houseId}`, true) then
		crests += 1
	end
end
check(crests == 10, `all ten crests are along the bottom ({crests})`)
clock.now += 30
task.wait(3.3)
pump()
check(findContaining("carries on the running campaign") ~= nil, "the save card says the campaign carries on")
click(findByText("New game", "TextButton"))
check(table.find(requestLog, Protocol.Commands.NewGame) ~= nil and findContaining("leaves that save untouched") ~= nil,
	"New game starts again and leaves the old save alone")
click(lobby:FindFirstChild("Crest_stark", true))
check(findByText("House Stark", "TextLabel") ~= nil and lobby:FindFirstChild("Figure_eddard_stark", true) ~= nil, "picking a crest opens the house panel with its lord")
local lead = findByText("Lead this house", "TextButton")
check(lead ~= nil, "which offers to lead the house")
click(lead)
check(store:myHouseId() == "stark", "server confirmed the house selection")
check(guiRoot().Root.Game.Visible and not lobby.Visible, "game screen replaced the home screen")
check(guiRoot().Root.Game:FindFirstChild("Map", true) ~= nil and lobby:FindFirstChild("Map", true) == nil, "and the map moved with it")
check(guiRoot().Root.Game:FindFirstChild("Shield", true).ClassName == "ViewportFrame", "the top bar shows the drawn crest, not a letter shield")
-- A crest is a 3D view: rebuilding it on every update would make it flicker.
do
	local shield = guiRoot().Root.Game:FindFirstChild("Shield", true)
	host.sim.journal:markSession()
	pump()
	check(guiRoot().Root.Game:FindFirstChild("Shield", true) == shield, "and keeps it through updates that do not change the house")
end
-- The first view glides to the house seat: a flight on RenderStepped, then it lets go.
local startSettled = renderStepped:connectedCount() == 1 and settle()
check(findByText("House Stark", "TextLabel") ~= nil, "top bar shows the house")
check(findByText("1 January 297 AC", "TextLabel") ~= nil, "top bar shows the campaign date")
check(findByText("140.0", "TextLabel") ~= nil, "top bar shows the starting treasury")

-- Province inspection and development (Winterfell is pre-selected as the seat).
check(findByText("Winterfell", "TextLabel") ~= nil, "province panel shows the seat")
local develop = findByText("Develop (44 gold)", "TextButton")
check(develop ~= nil, "Develop button shows the server-supplied cost")
click(develop)
check(store:province("winterfell").development == 5, "development rose to 5")
check(findByText("5 / 10", "TextLabel") ~= nil, "province panel shows the new development")
check(findByText("96.0", "TextLabel") ~= nil, "treasury dropped by the cost")

-- Inspect a foreign province by clicking its map node.
local riverrunNode = guiRoot():FindFirstChild("Province_riverrun", true)
check(riverrunNode ~= nil, "map has a node for Riverrun")
click(riverrunNode)
check(findByText("House Tully", "TextLabel") ~= nil, "province panel shows Riverrun's owner")
check(findByText("Develop (44 gold)", "TextButton") == nil, "no Develop button on a foreign province")

-- The world map: drawn land, crests and labels, then a click and a hover on the land itself.
local MapData = requirePath("ReplicatedStorage.Shared.Data.World.MapData")
local Content = requirePath("ReplicatedStorage.Shared.Data.Content")
local mapRoot = guiRoot():FindFirstChild("Map", true)
local fills = mapRoot:FindFirstChild("Fills")
local function countWedges(model): number
	local count = 0
	for _, part in reals[model]:GetDescendants() do
		if part.ClassName == "WedgePart" then
			count += 1
		end
	end
	return count
end
local wedgeCount = countWedges(fills)
check(wedgeCount > 4000 and fills:FindFirstChild(MapData.subTerritories[1].id, true) ~= nil, `map land is drawn with flat triangles, grouped by sub-territory ({wedgeCount} wedges)`)
check(mapRoot:FindFirstChild("Crest_stark", true) == nil and mapRoot:FindFirstChild("Crest_crownlands", true) == nil, "the map carries no crests: realms and duchies are named instead")
check(findByText("TARGARYEN", "TextLabel") == nil, "no Targaryen label in 297 AC")
local duchyBorders = mapRoot:FindFirstChild("DuchyBorders", true)
local paths = 0
if duchyBorders then
	for _, line in reals[duchyBorders]:GetChildren() do
		if line.ClassName == "Path2D" then
			paths += 1
		end
	end
end
check(duchyBorders ~= nil and not duchyBorders.Visible and paths >= #Content.provinceIds, `duchy borders are drawn ({paths} paths), hidden in the wide view`)

-- The view, read from the map-sized canvas (placed in whole pixels, so zoom is exact to about
-- 0.001): the map point in the middle of the map area and the zoom (UI scale 1).
local ZOOM_EPS = 1e-3
local function mapView()
	local canvas = mapRoot:FindFirstChild("Canvas")
	local area = mapRoot.AbsoluteSize
	local zoom = canvas.Size.Y.Offset / MapData.height
	local origin = roblox.Vector2.new(canvas.Position.X.Offset, canvas.Position.Y.Offset)
	return (area / 2 - origin) / zoom, zoom, area
end
local function canvasZoom(): number
	local _, zoom = mapView()
	return zoom
end
-- Screen position of a map point.
local function screenAt(x: number, y: number)
	local centre, zoom, area = mapView()
	local point = area / 2 + (roblox.Vector2.new(x, y) - centre) * zoom
	return roblox.Vector3.new(point.X, point.Y, 0)
end
local MapController = requirePath("StarterPlayer.StarterPlayerScripts.Controllers.MapController")
local MapConfig = requirePath("StarterPlayer.StarterPlayerScripts.UI.MapConfig")
-- On painted land (the Houses and Terrain maps zoomed in) the borders are UI/PaintedBorders', and
-- the lines between duchies are its white dashes.
local function paintedDashes(): number
	local borders = mapRoot:FindFirstChild("PaintedBorders", true)
	local shown = 0
	if borders.Visible then
		for _, line in reals[borders]:GetDescendants() do
			if line.ClassName == "Path2D" and line.Color3 == MapConfig.Painted.Duchy.color and line.Parent.Visible then
				shown += 1
			end
		end
	end
	return shown
end
local winterfellAt = screenAt(Content.provinces.winterfell.position.x, Content.provinces.winterfell.position.y)
check(startSettled and renderStepped:connectedCount() == 0, "the first view glides to the seat and lets go of RenderStepped when it lands")
-- (The first view is the wide view: the 1280 px map area's width over the frame's.)
local function wideZoomAt(width: number): number
	return width / (MapConfig.View.Bounds.maxX - MapConfig.View.Bounds.minX) * MapConfig.View.FitMargin
end
check(math.abs(canvasZoom() - wideZoomAt(1280)) < ZOOM_EPS and MapController.blend() == 0
	and winterfellAt.X > 0 and winterfellAt.X < 1280 and winterfellAt.Y > 0 and winterfellAt.Y < 720,
	"the first view fills the width, centred on Winterfell")
check(findByText("THE\nNORTH", "TextLabel") ~= nil and findByText("WINTERFELL", "TextLabel") == nil, "and shows the realms, not yet the duchies")
-- Rough boxes (duchy capitals draw about 0.8 of their size wide): on the game's real map area, at
-- the first zoom that shows duchies, no duchy name lies on another.
do
	local zooms = MapConfig.Zoom
	sizeOverrides[mapRoot] = roblox.Vector2.new(816, 662)
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	MapController.focusProvince("winterfell", wideZoomAt(816) * (zooms.BlendStart + (zooms.BlendEnd - zooms.BlendStart) * zooms.BorderSwitch) * 1.01)
	settle()
	check(findByText("WINTERFELL", "TextLabel") ~= nil and findByText("THE\nWOLFSWOOD", "TextLabel") ~= nil and paintedDashes() > 0, "scrolling closer shows the duchies")
	local canvas = mapRoot:FindFirstChild("Canvas")
	local boxes, clashes = {}, {}
	for _, provinceId in Content.provinceIds do
		local name = mapRoot:FindFirstChild(`DuchyLabel_{provinceId}`, true)
		local lines = string.split(name.Text, "\n")
		local longest = 0
		for _, line in lines do
			longest = math.max(longest, #line)
		end
		local h = #lines * name.TextSize
		local box = {
			id = provinceId,
			x = name.Position.X.Scale * canvas.Size.X.Offset + name.Position.X.Offset,
			y = name.Position.Y.Scale * canvas.Size.Y.Offset + name.Position.Y.Offset - (name.AnchorPoint.Y - 0.5) * h,
			w = longest * name.TextSize * 0.8,
			h = h,
		}
		for _, other in boxes do
			if math.abs(box.x - other.x) * 2 < box.w + other.w and math.abs(box.y - other.y) * 2 < box.h + other.h then
				table.insert(clashes, `{other.id}/{box.id}`)
			end
		end
		table.insert(boxes, box)
	end
	check(#clashes == 0, `no duchy name lies over another (clashing: {table.concat(clashes, ", ")})`)
	sizeOverrides[mapRoot] = nil
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	MapController.focusProvince("winterfell", wideZoomAt(1280) * 1.8)
	settle()
end
local UserInputService = services.UserInputService
local harrenhal = Content.provinces.harrenhal.position
local press = { UserInputType = roblox.Enum.UserInputType.MouseButton1, Position = screenAt(harrenhal.x, harrenhal.y) }
mapRoot:FindFirstChild("DragCatcher").InputBegan:Fire(press)
UserInputService.InputEnded:Fire(press)
pump()
check(findContaining("of Harrenhal ·") ~= nil, "clicking the land of Harrenhal selects it")
check(#reals[mapRoot:FindFirstChild("Selection", true)]:GetChildren() > 0, "the selected province is outlined")

mapRoot.MouseEnter:Fire()
local eyrie = Content.provinces.the_eyrie.position
UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Position = screenAt(eyrie.x, eyrie.y) })
check(mapRoot:FindFirstChild("Glow_vale", true).Visible == true, "hovering the Vale outlines the whole region")
check(mapRoot:FindFirstChild("Glow_north", true).Visible == false, "other regions are not outlined")
UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Position = screenAt(990, 20) })
check(mapRoot:FindFirstChild("Glow_vale", true).Visible == false, "moving over the sea clears the hover")
mapRoot.MouseLeave:Fire()

click(findByText("Duchy borders: on", "TextButton"))
check(duchyBorders.Visible == false and paintedDashes() == 0, "the duchy border toggle hides the thin borders")
click(findByText("Duchy borders: off", "TextButton"))
check(paintedDashes() > 0, "and shows them again")
click(findByText("Terrain", "TextButton"))
click(findByText("Houses", "TextButton"))

-- Diplomacy: send an envoy to House Lannister.
click(findByText("Diplomacy", "TextButton"))
local lannisterRow = findByText("House Lannister", "TextLabel")
check(lannisterRow ~= nil, "diplomacy lists House Lannister")
click(lannisterRow.Parent)
local envoy = findByText("Send envoy (25 gold)", "TextButton")
check(envoy ~= nil, "envoy button is offered")
click(envoy)
local relation = store:relation("stark", "lannister")
check(relation and relation.score == 2, "relations with Lannister improved from -10 to 2")
check(findContaining("Relations: <b>2</b>") ~= nil, "diplomacy panel shows the new score")

-- Armies: raise Winterfell's levies, inspect the token and the Military tab, order a march.
local EventText = requirePath("ReplicatedStorage.Shared.Text.EventText")
local Commands = Protocol.Commands
local function countRequests(name: string): number
	local count = 0
	for _, entry in requestLog do
		if entry == name then
			count += 1
		end
	end
	return count
end
local function pressLand(position, inputType)
	local input = { UserInputType = inputType or roblox.Enum.UserInputType.MouseButton1, Position = position }
	mapRoot:FindFirstChild("DragCatcher").InputBegan:Fire(input)
	UserInputService.InputEnded:Fire(input)
	pump()
end
clock.now += 3 -- refill the request budget (8 requests, 3 per second)
click(guiRoot():FindFirstChild("Province_winterfell", true))
local winterfellLevies = store:province("winterfell").levies
check(findByText(`{EventText.troops(winterfellLevies)} / {EventText.troops(store:province("winterfell").leviesMax)}`, "TextLabel") ~= nil, "province panel shows Winterfell's levies")
local raise = findByText(`Raise levies here ({EventText.troops(winterfellLevies)} men)`, "TextButton")
check(raise ~= nil, "province panel offers 'Raise levies here' with the levy count")
check(findByText("Call all levies here", "TextButton") ~= nil, "province panel offers 'Call all levies here'")
click(raise)
local army = store:army("army_1")
check(table.find(requestLog, Commands.RaiseArmy) ~= nil and army ~= nil and army.troops == winterfellLevies, "RaiseArmy raised Winterfell's levies as army_1")
check(store:province("winterfell").levies == 0, "Winterfell's levy pool is empty")
check(findByText(`Raise levies here (0 men)`, "TextButton"):GetAttribute("Enabled") == false, "raising again is disabled with an empty pool")
check(guiRoot():FindFirstChild("ArmyLink_army_1", true) ~= nil, "province panel lists the army standing in Winterfell")
local token = mapRoot:FindFirstChild("Army_army_1", true)
check(token ~= nil, "the map shows a token for the army")
check(token:FindFirstChild("Count", true).Text == EventText.troops(winterfellLevies), "the token shows the troop count")
local winterfell = Content.provinces.winterfell.position
check(math.abs(token.Position.X.Scale - winterfell.x / MapData.width) < 1e-5 and token.Position.Y.Offset < 0, "the token stands just above Winterfell")

click(token)
local armyPanel = guiRoot():FindFirstChild("ArmyPanel", true)
check(armyPanel.Visible, "clicking the token opens the Military tab")
local commander = store:character(army.commanderId)
local function statValue(label: string)
	local row = findByText(label, "TextLabel")
	local value = row and row.Parent:FindFirstChild("Value")
	return value and value.Text
end
check(commander.id == "eddard_stark" and statValue("Commander") == "Eddard Stark", "the Military tab shows the army's commander")
check(statValue("Martial") == tostring(commander.skills.martial), "and the commander's martial")
do
	local link = guiRoot():FindFirstChild("CommanderLink", true)
	check(link ~= nil, "the commander's name is a link")
	if link then
		click(link)
		local page = guiRoot():FindFirstChild("CharacterPage", true)
		check(page.Visible and page:FindFirstChild("CharacterName", true).Text == "Eddard Stark" and page:FindFirstChild("Figure_eddard_stark", true) ~= nil,
			"to their page, with their 3D figure")
		click(findByText("Close", "TextButton"))
		check(not page.Visible, "which closes again")
	end
end
check(findContaining("Idle at Winterfell") ~= nil, "the Military tab shows the army idle")
local function edge(armyToken)
	return armyToken:FindFirstChild("Banner"):FindFirstChild("UIStroke").Thickness
end
check(edge(token) > 2, "the selected token has a gold edge")

-- A supply tick (every 5 days) changes only morale and supply: the Military tab moves its meters
-- in place instead of rebuilding, so a button under the pointer survives it.
local function restUntilMoraleRises(): (number, number)
	local before = store:army("army_1").morale
	for _ = 1, GameConfig.Military.SupplyTickDays do
		host.sim:advanceDay()
		pump()
		if store:army("army_1").morale ~= before then
			break
		end
	end
	return before, store:army("army_1").morale
end
local moveButton = findByText("Move…", "TextButton")
local moraleBefore, moraleNow = restUntilMoraleRises()
check(moraleNow > moraleBefore, `resting at home, the army recovers morale ({moraleBefore} -> {moraleNow})`)
check(findByText("Move…", "TextButton") == moveButton, "the supply tick did not rebuild the Military tab")
check(findByText(`{moraleNow} / {GameConfig.Military.MoraleMax}`, "TextLabel") ~= nil, "the morale meter shows the new value")
-- Nor does it redraw the province panel of Winterfell, where the army stands.
click(findByText("Map", "TextButton"))
local developText = `Develop ({store:province("winterfell").developmentCost} gold)`
local developButton = findByText(developText, "TextButton")
moraleBefore, moraleNow = restUntilMoraleRises()
check(developButton ~= nil and moraleNow > moraleBefore and findByText(developText, "TextButton") == developButton, "nor the province panel (its Develop button survives)")
click(token)

click(findByText("Move…", "TextButton"))
check(findByText("Cancel move", "TextButton") ~= nil, "Move… starts move mode")
UserInputService.InputBegan:Fire({ KeyCode = roblox.Enum.KeyCode.Escape, UserInputType = roblox.Enum.UserInputType.Keyboard }, false)
pump()
check(findByText("Move…", "TextButton") ~= nil, "Esc cancels move mode")
click(findByText("Move…", "TextButton"))
services.GuiService.MenuOpened:Fire()
pump()
check(findByText("Move…", "TextButton") ~= nil, "the Roblox menu opening (Esc) cancels move mode too")
click(findByText("Move…", "TextButton"))
local whiteHarbor = Content.provinces.white_harbor.position
pressLand(screenAt(whiteHarbor.x, whiteHarbor.y), roblox.Enum.UserInputType.MouseButton2)
check(findByText("Move…", "TextButton") ~= nil and countRequests(Commands.MoveArmy) == 0, "a right-click in move mode cancels it without an order")
check(edge(token) > 2, "the army stays selected")
-- Move mode does not outlive the Military tab: after another tab or hiding the panel, a click on
-- land inspects the province instead of marching.
local moatCailin = Content.provinces.moat_cailin.position
click(findByText("Move…", "TextButton"))
click(findByText("Map", "TextButton"))
pressLand(screenAt(moatCailin.x, moatCailin.y))
check(countRequests(Commands.MoveArmy) == 0 and findContaining("of Moat Cailin ·") ~= nil, "switching tabs cancels move mode: the next click selects the province")
click(token)
click(findByText("Move…", "TextButton"))
click(findByText("Hide panel", "TextButton"))
pressLand(screenAt(moatCailin.x, moatCailin.y))
check(countRequests(Commands.MoveArmy) == 0 and findContaining("of Moat Cailin ·") ~= nil, "so does hiding the panel")
click(token)
check(armyPanel.Visible and edge(token) > 2, "a click on the token selects the army again")
click(findByText("Move…", "TextButton"))
pressLand(screenAt(moatCailin.x, moatCailin.y))
local MovementRules = requirePath("ReplicatedStorage.Shared.Rules.MovementRules")
local function boundFor(marcher, provinceId: string): boolean
	if not marcher or not marcher.trip then
		return false
	end
	local x, y = MovementRules.destination(marcher.trip)
	local cx, cy = MovementRules.castle(provinceId)
	return math.abs(x - cx) < 0.01 and math.abs(y - cy) < 0.01
end
local function daysFor(marcher): number
	return math.ceil(marcher.trip.depart + marcher.trip.days[#marcher.trip.days] - store.campaign.clock.dayNumber - 1e-6)
end
local function marchBar()
	return mapRoot.Parent:FindFirstChild("MarchBar")
end
check(marchBar() ~= nil and countRequests(Commands.MoveArmy) == 0 and findContaining("Winterfell to Moat Cailin") ~= nil, "a click on land in move mode shows the ways there, ordering nothing yet")
check(findContaining("days, no gold") ~= nil and findByText("Go by sea", "TextButton") ~= nil, "on foot with its days, and the sea apart")
local preview = mapRoot:FindFirstChild("Preview", true)
check(preview ~= nil and preview:FindFirstChild("March", true) ~= nil, "the road is previewed on the map")
click(findByText("March", "TextButton"))
army = store:army("army_1")
check(countRequests(Commands.MoveArmy) == 1 and boundFor(army, "moat_cailin"), "March sends the army to Moat Cailin")
check(armyPanel.Visible, "the click did not select the province instead")
local marchDays = daysFor(army)
check(findContaining(`Marching to Moat Cailin — arrives in {marchDays} days`) ~= nil, "the Military tab shows the marching order")
check(findContaining(`marches to Moat Cailin ({marchDays} days)`) ~= nil, "the order is confirmed in a toast")
check(findByText("Move…", "TextButton") ~= nil and marchBar() == nil and preview:FindFirstChild("March", true) == nil, "move mode, bar and preview ended with the order")
local rings = 0
for provinceId, definition in Content.provinces do
	local button = definition.gate and mapRoot:FindFirstChild(`Province_{provinceId}`, true)
	if button and button:FindFirstChild("GateRing") then
		rings += 1
	end
end
check(rings == 5, `the five gate castles are ringed in gold ({rings})`)
local markParts = 0
for _, tile in mapRoot:FindFirstChild("Fills"):GetChildren() do
	local marks = tile:FindFirstChild("Marks")
	markParts += if marks then #marks:GetChildren() else 0
end
check(markParts > 100 and markParts < 2500, `the land carries light terrain marks, few enough for phones ({markParts} parts)`)
local route = mapRoot:FindFirstChild("Route_army_1", true)
check(route ~= nil and route:FindFirstChild("March") ~= nil and route:FindFirstChild("Arrow") ~= nil and route:FindFirstChild("Dash") == nil, "a solid arrow leads to Moat Cailin")
click(findByText("+", "TextButton"))
click(findByText("+", "TextButton"))
click(findByText("-", "TextButton"))
click(findByText("-", "TextButton"))
settle()
route = mapRoot:FindFirstChild("Route_army_1", true)
check(route ~= nil and route:FindFirstChild("March") ~= nil and route:FindFirstChild("Arrow") ~= nil, "zooming redraws the arrow")

-- Time: resume, run two months at speed 3, pause. Ten days in, the army is on the road and the
-- arrow starts where it has got to.
local function routeStartsAtArmy(): boolean
	local holder = mapRoot:FindFirstChild("Route_army_1", true)
	local line = holder and holder:FindFirstChild("March")
	local marching = store:army("army_1")
	if not line or not marching.trip then
		return false
	end
	local x, y = MovementRules.at(marching.trip, store.campaign.clock.dayNumber - marching.trip.depart)
	local first = line:GetControlPoints()[1].Position
	local home = Content.provinces.winterfell.position
	return math.abs(first.X.Scale - x / MapData.width) < 1e-5 and math.abs(first.Y.Scale - y / MapData.height) < 1e-5
		and math.abs(y - home.y) > 40
end
local marchStart = store.campaign.clock.dayNumber
click(findByText("Resume", "TextButton"))
click(findByText(">>>", "TextButton"))
local midMarchChecked = false
for _ = 1, 60 * 6 do
	host:update(1 / 60)
	clock.now += 1 / 60
	pump()
	if not midMarchChecked and store.campaign.clock.dayNumber >= marchStart + 10 then
		midMarchChecked = true
		local marching = store:army("army_1")
		check(marching.trip ~= nil and routeStartsAtArmy(), "mid-march, the arrow starts where the army has got to")
		local left = marchDays - (store.campaign.clock.dayNumber - marchStart)
		check(findContaining(`Marching to Moat Cailin — arrives in {left} days`) ~= nil, `and the arrival estimate counts down ({left} days left)`)
	end
end
check(midMarchChecked, "the time run passed the middle of the march")
check(#store:house("stark").ledger >= 2, "monthly ledgers reached the client")
check(findByText("1 January 297 AC", "TextLabel") == nil, "the date in the top bar advanced")
click(findByText("Pause", "TextButton"))
check(store.campaign.clock.paused == true, "the campaign is paused")

-- The march ended: the army stands at Moat Cailin and its route is gone.
army = store:army("army_1")
check(army ~= nil and army.locationId == "moat_cailin" and army.trip == nil, "the army reached Moat Cailin")
check(mapRoot:FindFirstChild("Route_army_1", true) == nil, "its arrow is gone on arrival")
token = mapRoot:FindFirstChild("Army_army_1", true)
check(math.abs(token.Position.X.Scale - army.x / MapData.width) < 1e-5 and math.abs(army.x - moatCailin.x) < 20, "paused, the flag stands at Moat Cailin")
check(findContaining("Idle at Moat Cailin") ~= nil, "the Military tab shows the army idle at Moat Cailin")

-- The Military map mode and the top bar.
local militaryMode = guiRoot():FindFirstChild("Mode_military", true)
check(militaryMode ~= nil and militaryMode.Text == "Military", "the map modes include Military")
click(militaryMode or findByText("Military", "TextButton"))
check(findContaining("Many men (") ~= nil, "the Military map mode shows its legend")
local garrisonLabel = mapRoot:FindFirstChild("Province_winterfell", true):FindFirstChild("Garrison")
check(garrisonLabel.Visible and garrisonLabel.Text == `Garrison {EventText.troops(store:province("winterfell").garrisonTroops)}`, "holdings show their garrison in the Military mode")
click(findByText("Houses", "TextButton"))
check(garrisonLabel.Visible == false, "garrison labels hide in other modes")
local military = store:house("stark").military
check(findByText(EventText.troops(military.total), "TextLabel") ~= nil and findByText("Troops · 1 army", "TextLabel") ~= nil, "the top bar shows the house's troops")
click(findByText("Map", "TextButton"))
click(guiRoot():FindFirstChild("Troops", true))
check(armyPanel.Visible, "clicking the top bar troops opens the Military tab")

-- Split, merge, right-click march, stop, disband.
clock.now += 3
local before = army.troops
click(findByText("Split", "TextButton"))
local half = store:army("army_2")
check(half ~= nil and half.troops + store:army("army_1").troops == before, "Split divides the army in two")
local halfToken = mapRoot:FindFirstChild("Army_army_2", true)
check(halfToken ~= nil, "the map shows a token for the new army")
check(halfToken.Position.Y.Offset < mapRoot:FindFirstChild("Army_army_1", true).Position.Y.Offset, "the two tokens stack at Moat Cailin")
local merge = findByText(`Merge with Army of Winterfell ({EventText.troops(half.troops)})`, "TextButton")
check(merge ~= nil, "the Military tab offers merging the armies")
click(merge)
check(store:army("army_2") == nil and store:army("army_1").troops == before, "Merge joins them again")
check(mapRoot:FindFirstChild("Army_army_2", true) == nil, "the merged army's token is gone")

local moves = countRequests(Commands.MoveArmy)
pressLand(screenAt(winterfell.x, winterfell.y), roblox.Enum.UserInputType.MouseButton2)
army = store:army("army_1")
check(countRequests(Commands.MoveArmy) == moves + 1 and boundFor(army, "winterfell"), "a right-click on a castle marches the selected army there")
check(mapRoot:FindFirstChild("Route_army_1", true) ~= nil, "the new route is drawn")
click(findByText("Stop", "TextButton"))
army = store:army("army_1")
check(army.trip == nil, "Stop halts the army where it is")

clock.now += 3
local leviesBefore = store:house("stark").military.levies
click(findByText("Disband…", "TextButton"))
local confirmDisband = findByText("Confirm disband", "TextButton")
check(confirmDisband ~= nil and store:army("army_1") ~= nil, "Disband asks for confirmation first")
-- The prompt says how many come back at once, and the server does exactly that.
local prompt = findContaining("Disband the Army of Winterfell?")
local function count(pattern: string): number?
	local digits = prompt and string.match(prompt.Text, pattern)
	return if digits then tonumber((string.gsub(digits, ",", ""))) else nil
end
local promised = count("All ([%d,]+) men return") or count("%? ([%d,]+) men return to your levies now")
	or (prompt and string.find(prompt.Text, "Nobody returns at once", 1, true) and 0) or -1
click(confirmDisband)
check(store:army("army_1") == nil, "the army is disbanded")
check(mapRoot:FindFirstChild("Army_army_1", true) == nil and mapRoot:FindFirstChild("Route_army_1", true) == nil, "its token and route are gone")
check(store:house("stark").military.levies - leviesBefore == promised and store:house("stark").military.raised == 0, `the men the prompt promised came back to the levies ({promised})`)
check(findContaining("No armies in the field") ~= nil, "the Military tab shows no armies")

-- An army on the march when the campaign is saved (its token must come back on load).
clock.now += 3
click(guiRoot():FindFirstChild("Province_white_harbor", true))
local whiteHarborLevies = store:province("white_harbor").levies
-- A house in debt cannot raise men, and the buttons say so before the server has to.
local function setTreasury(value: number)
	host.sim.state.houses.stark.treasury = value
	host.sim.journal:markHouse("stark")
	pump()
end
local treasuryBefore = host.sim.state.houses.stark.treasury
setTreasury(-5)
check(findByText(`Raise levies here ({EventText.troops(whiteHarborLevies)} men)`, "TextButton"):GetAttribute("Enabled") == false
	and findByText("Call all levies here", "TextButton"):GetAttribute("Enabled") == false, "in debt, neither raise button can be pressed")
setTreasury(treasuryBefore)
click(findByText(`Raise levies here ({EventText.troops(whiteHarborLevies)} men)`, "TextButton"))
check(store:army("army_3") ~= nil, "a second army is raised at White Harbor")
click(mapRoot:FindFirstChild("Army_army_3", true))
pressLand(screenAt(winterfell.x, winterfell.y), roblox.Enum.UserInputType.MouseButton2)
check(store:army("army_3").trip ~= nil, "and sent towards Winterfell")
check(edge(mapRoot:FindFirstChild("Army_army_3", true)) > 2, "the clicked token is the selected one")
pressLand(screenAt(moatCailin.x, moatCailin.y))
check(edge(mapRoot:FindFirstChild("Army_army_3", true)) < 2 and findContaining("of Moat Cailin ·") ~= nil, "a left click on the map selects the province and lets go of the army")
local ordersBefore = countRequests(Commands.MoveArmy)
pressLand(screenAt(whiteHarbor.x, whiteHarbor.y), roblox.Enum.UserInputType.MouseButton2)
check(countRequests(Commands.MoveArmy) == ordersBefore, "so a right-click then gives no order")

-- Dragging the map by a token pans it; releasing over the token (which moved along) is no click.
local army3Token = mapRoot:FindFirstChild("Army_army_3", true)
local canvasAt = mapRoot:FindFirstChild("Canvas").Position
local grab = { UserInputType = roblox.Enum.UserInputType.MouseButton1, Position = roblox.Vector3.new(600, 300, 0) }
army3Token.InputBegan:Fire(grab)
UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Position = roblox.Vector3.new(640, 260, 0) })
UserInputService.InputEnded:Fire(grab)
army3Token.Activated:Fire()
pump()
check(mapRoot:FindFirstChild("Canvas").Position ~= canvasAt and edge(army3Token) < 2 and not armyPanel.Visible, "dragging the map by a token pans it without selecting the army")
local tap = { UserInputType = roblox.Enum.UserInputType.MouseButton1, Position = roblox.Vector3.new(640, 300, 0) }
army3Token.InputBegan:Fire(tap)
UserInputService.InputEnded:Fire(tap)
army3Token.Activated:Fire()
pump()
check(edge(army3Token) > 2 and armyPanel.Visible, "a click on the token selects the army")

-- A right-click on a token never targets the land drawn under the raised banner: on the selected
-- army's own token it gives no order; on another army's token it marches to where that army stands.
local function rightClickToken(armyToken, x: number, y: number)
	local input = { UserInputType = roblox.Enum.UserInputType.MouseButton2, Position = screenAt(x, y) }
	armyToken.InputBegan:Fire(input)
	UserInputService.InputEnded:Fire(input)
	pump()
end
clock.now += 3
local ordersNow = countRequests(Commands.MoveArmy)
rightClickToken(army3Token, moatCailin.x, moatCailin.y)
check(countRequests(Commands.MoveArmy) == ordersNow, "a right-click on the selected army's own token gives no order, whatever land lies under it")
click(guiRoot():FindFirstChild("Province_moat_cailin", true))
click(findByText(`Raise levies here ({EventText.troops(store:province("moat_cailin").levies)} men)`, "TextButton"))
local army4Token = mapRoot:FindFirstChild("Army_army_4", true)
check(store:army("army_4") ~= nil and army4Token ~= nil, "a third army is raised at Moat Cailin")
click(army3Token)
rightClickToken(army4Token, whiteHarbor.x, whiteHarbor.y)
local army3 = store:army("army_3")
check(countRequests(Commands.MoveArmy) == ordersNow + 1 and boundFor(army3, "moat_cailin"), "a right-click on another army's token marches the selected army to where that army stands")
clock.now += 3
click(army4Token)
click(findByText("Disband…", "TextButton"))
click(findByText("Confirm disband", "TextButton"))
check(store:army("army_4") == nil and mapRoot:FindFirstChild("Army_army_4", true) == nil, "the third army is disbanded again")

-- Realm and chronicle panels render with live data.
click(findByText("Realm", "TextButton"))
check(findContaining("Settled months") ~= nil or findContaining("SETTLED MONTHS") ~= nil, "realm panel shows the settled months")
click(findByText("Chronicle", "TextButton"))
check(findContaining("Your envoy was received") ~= nil, "chronicle records the envoy")

-- Save and load through the campaign menu.
clock.now += 30
click(findByText("Campaign", "TextButton"))
click(findByText("Save campaign", "TextButton"))
check(table.find(requestLog, Protocol.Commands.SaveCampaign) ~= nil, "save request reached the server")
check(findByText("Replace old save", "TextButton") ~= nil, "saving over an older save asks first")
check(backend:get("host_1").revision == 1, "and writes nothing yet")
if findByText("Keep old save", "TextButton") then
	click(findByText("Keep old save", "TextButton"))
end
check(findByText("Replace old save", "TextButton") == nil, "keeping the old save closes the question")
clock.now += 30
click(findByText("Save campaign", "TextButton"))
if findByText("Replace old save", "TextButton") then
	click(findByText("Replace old save", "TextButton"))
end
check(backend:get("host_1").revision == 2, "confirming replaces the older save")
local savedDate = table.clone(store.campaign.clock.date)
host.sim:advanceToNextMonth()
pump()
clock.now += 30
-- The campaign menu is still open after saving.
local loadButton = findByText("Load last save", "TextButton")
check(loadButton ~= nil, "campaign menu offers loading")
click(loadButton)
pump()
check(store.campaign.clock.date.month == savedDate.month and store.campaign.clock.date.day == savedDate.day, "loading restored the saved date on the client")
local loadedArmy = store:army("army_3")
local tokenCount = 0
for _, node in reals[mapRoot]:GetDescendants() do
	if string.sub(node.Name, 1, 5) == "Army_" then
		tokenCount += 1
	end
end
check(loadedArmy ~= nil and loadedArmy.trip ~= nil and mapRoot:FindFirstChild("Army_army_3", true) ~= nil and tokenCount == 1, "after loading, the marching army's token is back (and only it)")

-- A loaded campaign restores its own army id counter, so an id can come back as another house's
-- army. Stand-in for loading such a save: a full snapshot in which army_3 is House Lannister's,
-- arriving while army_3 (still Stark's) is selected and in move mode.
local function sameColor(a, rgb): boolean
	return math.abs(a.R * 255 - rgb[1]) < 0.5 and math.abs(a.G * 255 - rgb[2]) < 0.5 and math.abs(a.B * 255 - rgb[3]) < 0.5
end
clock.now += 30
local closeMenu = findByText("Close", "TextButton")
if closeMenu then
	click(closeMenu)
end
click(mapRoot:FindFirstChild("Army_army_3", true))
click(findByText("Move…", "TextButton"))
check(findByText("Cancel move", "TextButton") ~= nil, "army_3 is selected and in move mode")
local starkToken = mapRoot:FindFirstChild("Army_army_3", true)
check(sameColor(starkToken:FindFirstChild("Banner").BackgroundColor3, Content.houses.stark.mapColor), "army_3's banner has Stark's colour")
local reused = networkCopy(host:syncPayload(1))
reused.campaign.armies.army_3.houseId = "lannister"
store:applyFull(reused)
local lannisterToken = mapRoot:FindFirstChild("Army_army_3", true)
check(lannisterToken ~= nil and lannisterToken ~= starkToken and sameColor(lannisterToken:FindFirstChild("Banner").BackgroundColor3, Content.houses.lannister.mapColor), "after the snapshot the token is rebuilt with Lannister's colour")
check(edge(lannisterToken) < 2, "and the army id's old selection is let go")
local movesBeforeClick = countRequests(Commands.MoveArmy)
pressLand(screenAt(moatCailin.x, moatCailin.y))
check(countRequests(Commands.MoveArmy) == movesBeforeClick, "so is the pending move order: the next click on land gives no order")

-- The map goes to the home screen and back: its tokens follow the game there too. Stand-in: in
-- the lobby a load removes every army.
local session = networkCopy(host:syncPayload(1)).session
local inLobby = networkCopy(host:syncPayload(1))
inLobby.session.houseId = nil
inLobby.campaign.armies = {}
store:applyFull(inLobby)
check(lobby.Visible and mapRoot:FindFirstChild("Army_army_3", true) == nil, "the home screen's map follows the game too")
store:applyDelta({ seq = store.seq + 1, session = session })
check(guiRoot().Root.Game.Visible and mapRoot:FindFirstChild("Army_army_3", true) == nil, "back in the game, tokens of armies that no longer exist are gone")
store:applyFull(networkCopy(host:syncPayload(1)))
check(mapRoot:FindFirstChild("Army_army_3", true) ~= nil, "and the real state is restored")

-- A save that fails leaves a lasting mark: the toast alone is gone after a few seconds.
backend:update("host_1", function(current)
	current.revision += 1 -- another server saved in the meantime
	current.writerSessionId = "another-server"
	return current
end)
host:saveForHost("autosave")
pump()
check(findByText("Not saved!", "TextButton") ~= nil, "a failed save marks the Campaign button")
clock.now += 30
click(findByText("Not saved!", "TextButton") or findByText("Campaign", "TextButton"))
click(findByText("Save campaign", "TextButton"))
if findByText("Replace old save", "TextButton") then
	click(findByText("Replace old save", "TextButton"))
end
check(findByText("Campaign", "TextButton") ~= nil and findByText("Not saved!", "TextButton") == nil, "a successful save clears the mark")

-- The realm names that lie over one another. Rough boxes: serif capitals are about 0.75 of their
-- size wide.
local function realmClashes(): { string }
	local canvas = mapRoot:FindFirstChild("Canvas")
	local boxes, clashes = {}, {}
	for _, region in MapData.regions do
		local name = mapRoot:FindFirstChild(`RealmLabel_{region.id}`, true)
		local lines = string.split(name.Text, "\n")
		local longest = 0
		for _, line in lines do
			longest = math.max(longest, #line)
		end
		local box = {
			id = region.id,
			x = name.Position.X.Scale * canvas.Size.X.Offset,
			y = name.Position.Y.Scale * canvas.Size.Y.Offset,
			w = longest * name.TextSize * 0.75,
			h = #lines * name.TextSize,
		}
		for _, other in boxes do
			if math.abs(box.x - other.x) * 2 < box.w + other.w - 8 and math.abs(box.y - other.y) * 2 < box.h + other.h - 8 then
				table.insert(clashes, `{other.id}/{box.id}`)
			end
		end
		table.insert(boxes, box)
	end
	return clashes
end

-- The map's framing, camera and zoom levels (UI/MapConfig) ------------------------------------------
-- (In a function of its own: the main chunk is close to Luau's limit of 200 locals.)
local function mapCameraChecks()
	-- The map area is 1280 x 720 here (the shim's AbsoluteSize) at a UI scale of 1.
	local AREA = roblox.Vector2.new(1280, 720)
	local bounds = MapConfig.View.Bounds
	local canvasNode = mapRoot:FindFirstChild("Canvas")
	local dragCatcher = mapRoot:FindFirstChild("DragCatcher")
	local detailFills = mapRoot:FindFirstChild("DetailFills")
	local MouseButton1 = roblox.Enum.UserInputType.MouseButton1
	local MouseMovement = roblox.Enum.UserInputType.MouseMovement
	local function near(a: number, b: number, tolerance: number): boolean
		return math.abs(a - b) <= tolerance
	end
	-- The map point under a point of the map area.
	local function mapPointUnder(x: number, y: number)
		local centre, zoom, area = mapView()
		return centre + (roblox.Vector2.new(x, y) - area / 2) / zoom
	end
	-- The map point is drawn within a pixel of (x, y) (the canvas is placed in whole pixels).
	local function stillUnder(point, x: number, y: number): boolean
		local drawn = screenAt(point.X, point.Y)
		return math.abs(drawn.X - x) <= 1 and math.abs(drawn.Y - y) <= 1
	end
	local function frameEdges()
		local topLeft, bottomRight = screenAt(bounds.minX, bounds.minY), screenAt(bounds.maxX, bounds.maxY)
		return topLeft.X, topLeft.Y, bottomRight.X, bottomRight.Y
	end
	-- The colours' frames are placed exactly like the canvas of borders, labels and tokens.
	local function canvasOnFills(): boolean
		for _, layer in { fills, detailFills } do
			if layer.Position ~= canvasNode.Position or layer.Size ~= canvasNode.Size then
				return false
			end
		end
		return true
	end
	local function tiles(layer)
		local found = {}
		for _, node in reals[layer]:GetChildren() do
			if node.ClassName == "ViewportFrame" then
				table.insert(found, wrap(node))
			end
		end
		return found
	end
	-- A press and release on a button without moving, then its activation (a click).
	local function tap(button)
		local input = { UserInputType = MouseButton1, Position = roblox.Vector3.new(640, 360, 0) }
		button.InputBegan:Fire(input)
		UserInputService.InputEnded:Fire(input)
		button.Activated:Fire()
		pump()
	end
	local function flyToProvince(provinceId: string, zoom: number): boolean
		MapController.focusProvince(provinceId, zoom)
		return settle() and near(canvasZoom(), zoom, ZOOM_EPS)
	end
	local function dragMap(dx: number, dy: number)
		local press = { UserInputType = MouseButton1, Position = roblox.Vector3.new(640, 360, 0) }
		dragCatcher.InputBegan:Fire(press)
		UserInputService.InputChanged:Fire({ UserInputType = MouseMovement, Position = roblox.Vector3.new(640 + dx, 360 + dy, 0) })
		UserInputService.InputEnded:Fire(press)
		pump()
	end
	local function wheel(x: number, y: number, z: number)
		UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseWheel, Position = roblox.Vector3.new(x, y, z) })
	end
	mapRoot.MouseEnter:Fire()

	-- The whole-map view: Westeros from Beyond the Wall to Dorne fills the map area's height.
	-- The [ ] button glides there: an eased flight on RenderStepped.
	local fitZoom = AREA.Y / (bounds.maxY - bounds.minY) * MapConfig.View.FitMargin -- all of Westeros
	local wideZoom = wideZoomAt(AREA.X)
	-- A zoom in each level (the levels count from the wide view).
	local levels = MapConfig.Zoom
	local blendZoom = wideZoom * (levels.BlendStart + (levels.BlendEnd - levels.BlendStart) * 0.35)
	local atlasZoom = wideZoom * (levels.Atlas + 0.3)
	local closeZoom = wideZoom * levels.Close * 1.01
	-- The [ ] button, until the view is all of Westeros (or the wide view).
	local function showAll()
		if canvasZoom() > fitZoom + ZOOM_EPS then
			click(findByText("[ ]", "TextButton"))
			settle()
		end
	end
	check(flyToProvince("harrenhal", 1.0), "a flight to Harrenhal at zoom 1.0 ends there")
	click(findByText("[ ]", "TextButton"))
	local flying = renderStepped:connectedCount() == 1
	renderStepped:Fire(1 / 60)
	local firstFrame = canvasZoom()
	check(flying and firstFrame < 1 - 1e-3 and firstFrame > fitZoom + 1e-3, `[ ] starts a glide: one frame in, the zoom is on its way ({string.format("%.3f", firstFrame)})`)
	-- Ease-out: the first frame covers more than twice an even pace's share of the way.
	check(math.log(1 / firstFrame) / math.log(1 / fitZoom) > 2 * (1 / 60) / MapConfig.Camera.FlyTime, "the glide starts quickly and slows down (eased)")
	check(settle(), "the [ ] flight to the whole map ends and lets go of RenderStepped")
	local left, top, right, bottom = frameEdges()
	check(near(canvasZoom(), fitZoom, ZOOM_EPS) and near(top, 0, 1) and near(bottom, AREA.Y, 1), `the whole-map view fits the frame to the map area's height (zoom {string.format("%.3f", canvasZoom())})`)
	check(near((left + right) / 2, AREA.X / 2, 1), "and centres the frame horizontally")
	check(MapController.zoomLevel() == "political" and MapController.blend() == 0 and fills.Visible and not detailFills.Visible, "the whole-map view is the political map")
	check(canvasOnFills(), "the canvas of borders and labels sits on the fills")
	click(findByText("[ ]", "TextButton"))
	check(settle() and near(canvasZoom(), wideZoom, ZOOM_EPS), "[ ] again goes back to the wide view")
	local wideLeft, _, wideRight = frameEdges()
	local northName = mapRoot:FindFirstChild("RealmLabel_north", true)
	check(near(wideLeft, 0, 1) and near(wideRight, AREA.X, 1) and MapController.blend() == 0 and northName.Visible and northName.TextSize >= 40,
		`which fills the width, one colour a realm with large names ({northName.TextSize})`)
	local winterfellName = mapRoot:FindFirstChild("Province_winterfell", true):FindFirstChild("Label")
	local deepwoodName = mapRoot:FindFirstChild("Province_wolfswood", true):FindFirstChild("Label")
	check(mapRoot:FindFirstChild("Province_winterfell", true).Visible and not winterfellName.Visible and not deepwoodName.Visible,
		"the wide view shows castle icons without their names")
	showAll()
	check(mapRoot:FindFirstChild("Province_winterfell", true).Visible == false, "all of Westeros shows no castle icons")

	-- The colour of each province in a layer (every wedge of its sub-territories), or nil if mixed.
	local function colourOf(layer, provinceId: string): string?
		local ids = {}
		for _, sub in MapData.subTerritories do
			if sub.provinceId == provinceId then
				ids[sub.id] = true
			end
		end
		local found: string? = nil
		for _, part in reals[layer]:GetDescendants() do
			if part.ClassName == "WedgePart" and ids[part.Parent.Name] then
				local hex = part.Color:ToHex()
				if found and found ~= hex then
					return nil
				end
				found = hex
			end
		end
		return found
	end
	local function realmLevelChecks()
		local mixed, realms = {}, {}
		for _, region in MapData.regions do
			local shade: string? = nil
			for _, provinceId in Content.provinceIds do
				if Content.provinces[provinceId].regionId == region.id then
					local colour = colourOf(fills, provinceId)
					if colour == nil or (shade ~= nil and shade ~= colour) then
						table.insert(mixed, provinceId)
					end
					shade = shade or colour
				end
			end
			realms[shade or "?"] = region.id
		end
		local count = 0
		for _ in realms do
			count += 1
		end
		check(#mixed == 0 and count == 9, `zoomed all the way out, each of the nine realms is one solid colour ({count} colours; mixed: {table.concat(mixed, ", ")})`)
		check(colourOf(fills, "the_twins") == colourOf(fills, "riverrun") and colourOf(fills, "dreadfort") == colourOf(fills, "winterfell"),
			"a vassal's land shows as part of its liege's realm (Frey in the Riverlands, Bolton in the North)")
		check(findByText("THE\nNORTH", "TextLabel") ~= nil and findByText("THE\nVALE", "TextLabel") ~= nil and findByText("WINTERFELL", "TextLabel") == nil,
			"the realms are named, the duchies are not")
		local smallest = math.huge
		for _, region in MapData.regions do
			local name = mapRoot:FindFirstChild(`RealmLabel_{region.id}`, true)
			smallest = math.min(smallest, name and name.TextSize or 0)
		end
		check(smallest >= 15, `every realm name is large enough to read from afar (smallest {smallest})`)
		local clashes = realmClashes()
		check(#clashes == 0, `no realm name lies over another (clashing: {table.concat(clashes, ", ")})`)
		check(mapRoot:FindFirstChild("RegionBorders", true).Visible and not duchyBorders.Visible, "only the realm borders are drawn")
		-- Your own lands are ringed as one piece: no line of the gold outline runs between two of them.
		local ringed = {}
		for _, line in reals[mapRoot:FindFirstChild("OwnProvinces", true)]:GetChildren() do
			local points = controlPoints[wrap(line)] or {}
			for index = 1, #points - 1 do
				local a, b = points[index].Position, points[index + 1].Position
				local key = `{math.round((a.X.Scale + b.X.Scale) * 5000)},{math.round((a.Y.Scale + b.Y.Scale) * 9500)}`
				ringed[key] = (ringed[key] or 0) + 1
			end
		end
		local doubled = 0
		for _, times in ringed do
			if times > 1 then
				doubled += 1
			end
		end
		check(next(ringed) ~= nil and doubled == 0, `your lands are outlined as one piece ({doubled} inner edges)`)

		-- Conquest: the colour follows who holds the land.
		local function setOwner(houseId: string)
			host.sim.state.provinces.riverrun.ownerHouseId = houseId
			host.sim.journal:markProvince("riverrun")
			pump()
		end
		local tully = colourOf(fills, "riverrun")
		setOwner("lannister")
		check(colourOf(fills, "riverrun") == colourOf(fills, "casterly_rock") and colourOf(fills, "riverrun") ~= tully,
			"a conquered province takes the conqueror's colour")
		setOwner("tully")
		check(colourOf(fills, "riverrun") == tully, "and gets its own back")

		-- Zoomed in: the same realm falls into duchies of its own shades.
		check(flyToProvince("winterfell", atlasZoom), "a flight down to the duchies")
		local winterfellShade, wolfswoodShade = colourOf(detailFills, "winterfell"), colourOf(detailFills, "wolfswood")
		check(winterfellShade ~= nil and wolfswoodShade ~= nil and winterfellShade ~= wolfswoodShade, "neighbouring duchies of one realm differ in shade")
		check(findByText("WINTERFELL", "TextLabel") ~= nil and findByText("THE NORTH", "TextLabel") == nil and paintedDashes() > 0,
			"the duchies are named and bordered, the realm names are gone")
		click(findByText("[ ]", "TextButton"))
		settle()
	end
	realmLevelChecks()
	-- The colours are drawn by 3D cameras, which Roblox redraws late. A camera that moved with the
	-- view would leave them trailing behind the borders, so no camera may ever move.
	local cameras = {}
	for _, layer in { fills, detailFills } do
		for _, node in reals[layer]:GetDescendants() do
			if node.ClassName == "Camera" then
				table.insert(cameras, { node, node.CFrame })
			end
		end
	end
	local function camerasUnmoved(): boolean
		for _, entry in cameras do
			if entry[1].CFrame ~= entry[2] then
				return false
			end
		end
		return #cameras > 0
	end
	-- Each tile's camera frames exactly its own rectangle of the map.
	local framed, covered = true, 0
	for _, layer in { fills, detailFills } do
		for _, tile in tiles(layer) do
			local camera = tile:FindFirstChild("Camera") -- (Lune cannot read CurrentCamera back)
			local x, y = tile.Position.X.Scale * MapData.width, tile.Position.Y.Scale * MapData.height
			local w, h = tile.Size.X.Scale * MapData.width, tile.Size.Y.Scale * MapData.height
			local at = camera.CFrame.Position
			local half = at.Y * math.tan(math.rad(camera.FieldOfView) / 2)
			framed = framed and near(at.X, x + w / 2, 0.01) and near(at.Z, y + h / 2, 0.01) and near(half, h / 2, 0.01)
			if layer == fills then
				covered += w * h
			end
		end
	end
	local grid = MapConfig.Tiles
	check(#tiles(fills) == grid.columns * grid.rows and framed and covered >= MapData.width * MapData.height,
		`the land is drawn in {#tiles(fills)} tiles, each framed by its own fixed camera`)
	local fitPosition, fitSize = canvasNode.Position, canvasNode.Size
	wheel(400, 300, -1)
	settle()
	check(canvasNode.Size == fitSize and canvasNode.Position == fitPosition, "the wheel does not zoom out past the whole-map view")
	-- The frame is narrower than the map area here: it slides sideways, never up or down, and
	-- never off the screen.
	local fitLeft = left
	dragMap(200, 80)
	left, top, right, bottom = frameEdges()
	check(near(left, fitLeft + 200, 1) and near(top, 0, 1) and near(bottom, AREA.Y, 1), "dragging the whole-map view slides Westeros sideways only")
	dragMap(5000, -300)
	left, top, right, bottom = frameEdges()
	check(near(right, AREA.X, 1) and near(top, 0, 1), "a huge drag stops with the frame at the right edge (no panning into empty sea)")
	dragMap(-5000, 300)
	left, top = frameEdges()
	check(near(left, 0, 1) and near(top, 0, 1), "and the other way at the left edge")
	click(findByText("[ ]", "TextButton"))
	settle()
	click(findByText("[ ]", "TextButton"))
	settle()
	left, top, right = frameEdges()
	check(near((left + right) / 2, AREA.X / 2, 1) and near(canvasZoom(), fitZoom, ZOOM_EPS), "[ ] and [ ] again centres all of Westeros")

	-- Zoomed in, the view stops at the frame's edges.
	check(flyToProvince("harrenhal", 2), "a flight to Harrenhal at zoom 2 ends there")
	dragMap(5000, 5000)
	left, top = frameEdges()
	check(near(left, 0, 1) and near(top, 0, 1), "a huge drag stops at the frame's north-west corner")
	dragMap(-20000, -20000)
	_, _, right, bottom = frameEdges()
	check(near(right, AREA.X, 1) and near(bottom, AREA.Y, 1), "and the other way at its south-east corner")

	-- Smooth wheel zoom towards the pointer, the + / - buttons, a pinch.
	check(flyToProvince("harrenhal", 1.5), "a flight to Harrenhal at zoom 1.5 ends there")
	local pointBefore = mapPointUnder(520, 300)
	wheel(520, 300, 1)
	check(renderStepped:connectedCount() == 1 and canvasZoom() < 1.5 * MapConfig.Camera.WheelStep, "a wheel notch starts a glide on RenderStepped")
	check(settle(), "the glide ends and lets go of RenderStepped")
	check(near(canvasZoom(), 1.5 * MapConfig.Camera.WheelStep, ZOOM_EPS) and stillUnder(pointBefore, 520, 300),
		"it zoomed by one WheelStep, keeping the map point under the pointer")
	local beforeButtons = canvasZoom()
	local buttonStep = MapConfig.Camera.ButtonStep
	click(findByText("+", "TextButton"))
	renderStepped:Fire(1 / 60)
	local stepped = canvasZoom()
	check(renderStepped:connectedCount() == 1 and stepped > beforeButtons + 1e-4 and stepped < beforeButtons * buttonStep - 1e-4, "+ glides")
	check(settle() and near(canvasZoom(), beforeButtons * buttonStep, ZOOM_EPS), "+ zooms in by ButtonStep")
	click(findByText("-", "TextButton"))
	check(settle() and near(canvasZoom(), beforeButtons, ZOOM_EPS), "- zooms back out")
	click(findByText("+", "TextButton"))
	click(findByText("+", "TextButton"))
	check(settle() and near(canvasZoom(), beforeButtons * buttonStep ^ 2, ZOOM_EPS), "two quick clicks on + add up")
	local Pinch = roblox.Enum.UserInputState
	local fingerA, fingerB = roblox.Vector2.new(500, 300), roblox.Vector2.new(700, 300)

	-- A press on the map or a pinch stops a flight where it is.
	MapController.focusProvince("harrenhal", 1.5)
	renderStepped:Fire(1 / 60)
	local hold = { UserInputType = MouseButton1, Position = roblox.Vector3.new(640, 360, 0) }
	dragCatcher.InputBegan:Fire(hold)
	local frozen = canvasZoom()
	check(renderStepped:connectedCount() == 0 and frozen < beforeButtons * buttonStep ^ 2 - 1e-3 and frozen > 1.5 + 1e-3, "a press on the map stops a flight where it is")
	UserInputService.InputChanged:Fire({ UserInputType = MouseMovement, Position = roblox.Vector3.new(660, 360, 0) })
	UserInputService.InputEnded:Fire(hold)
	pump()
	MapController.focusProvince("harrenhal", 1.5)
	renderStepped:Fire(1 / 60)
	UserInputService.TouchPinch:Fire({ fingerA, fingerB }, 1, 0, Pinch.Begin)
	check(renderStepped:connectedCount() == 0, "and so does a pinch")
	UserInputService.TouchPinch:Fire({ fingerA, fingerB }, 1, 0, Pinch.End)

	check(flyToProvince("harrenhal", 1.5), "back at zoom 1.5")
	local pinchPoint = mapPointUnder(600, 300)
	UserInputService.TouchPinch:Fire({ fingerA, fingerB }, 1, 0, Pinch.Begin)
	UserInputService.TouchPinch:Fire({ roblox.Vector2.new(510, 330), roblox.Vector2.new(750, 330) }, 1.2, 0, Pinch.Change)
	UserInputService.TouchPinch:Fire({ roblox.Vector2.new(510, 330), roblox.Vector2.new(750, 330) }, 1.2, 0, Pinch.End)
	check(near(canvasZoom(), 1.8, ZOOM_EPS) and stillUnder(pinchPoint, 630, 330), "a pinch zooms about the fingers' midpoint and the map follows the midpoint")

	-- Dragging during a wheel glide carries the glide along with the pointer.
	check(flyToProvince("harrenhal", 2), "zoom 2")
	local grabbed = mapPointUnder(640, 360)
	dragCatcher.InputBegan:Fire(hold)
	wheel(640, 360, 1)
	renderStepped:Fire(1 / 60)
	UserInputService.InputChanged:Fire({ UserInputType = MouseMovement, Position = roblox.Vector3.new(740, 360, 0) })
	settle()
	check(near(canvasZoom(), 2 * MapConfig.Camera.WheelStep, ZOOM_EPS) and stillUnder(grabbed, 740, 360), "a wheel notch while dragging zooms and keeps the grabbed point under the pointer")
	UserInputService.InputEnded:Fire(hold)
	pump()

	-- A glide arrives even when the map area changes size under it.
	check(flyToProvince("harrenhal", fitZoom * 1.2), "close to the whole-map view")
	wheel(640, 360, -1)
	renderStepped:Fire(1 / 60)
	sizeOverrides[mapRoot] = roblox.Vector2.new(1280, 900)
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	check(settle() and near(canvasZoom(), 900 / (bounds.maxY - bounds.minY) * MapConfig.View.FitMargin, ZOOM_EPS), "a wheel glide still ends when the map area grows taller under it")
	sizeOverrides[mapRoot] = nil
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()

	-- Touch: after a pinch the finger still down pans on, whichever finger lifts first, and the
	-- highlight of the touched region goes away; the gesture selects nothing.
	local Touch = roblox.Enum.UserInputType.Touch
	local selectionLayer = mapRoot:FindFirstChild("Selection", true)
	local function clearSelection(): boolean
		local seaTap = { UserInputType = MouseButton1, Position = screenAt(990, 20) }
		dragCatcher.InputBegan:Fire(seaTap)
		UserInputService.InputEnded:Fire(seaTap)
		pump()
		return #reals[selectionLayer]:GetChildren() == 0
	end
	check(flyToProvince("harrenhal", atlasZoom) and clearSelection(), "a click on the sea clears the selection")
	local tapAt = { UserInputType = Touch, Position = screenAt(harrenhal.x, harrenhal.y) }
	mapRoot.InputBegan:Fire(tapAt)
	dragCatcher.InputBegan:Fire(tapAt)
	local litWhileDown = mapRoot:FindFirstChild("Glow_riverlands", true).Visible
	UserInputService.InputEnded:Fire(tapAt)
	pump()
	check(litWhileDown and not mapRoot:FindFirstChild("Glow_riverlands", true).Visible and #reals[selectionLayer]:GetChildren() > 0,
		"a tap highlights the region only while the finger is down, and selects the province")
	check(clearSelection(), "the sea clears it again")
	local function pinchThenPan(firstLifts: boolean): boolean
		local atHarrenhal = screenAt(harrenhal.x, harrenhal.y)
		local first = { UserInputType = Touch, Position = atHarrenhal }
		local second = { UserInputType = Touch, Position = atHarrenhal + roblox.Vector3.new(150, 0, 0) }
		mapRoot.InputBegan:Fire(first)
		dragCatcher.InputBegan:Fire(first)
		local highlighted = mapRoot:FindFirstChild("Glow_riverlands", true).Visible
		dragCatcher.InputBegan:Fire(second)
		local function at(input): Vector2
			return roblox.Vector2.new(input.Position.X, input.Position.Y)
		end
		UserInputService.TouchPinch:Fire({ at(first), at(second) }, 1, 0, Pinch.Begin)
		second.Position += roblox.Vector3.new(30, 0, 0)
		UserInputService.TouchPinch:Fire({ at(first), at(second) }, 1.1, 0, Pinch.Change)
		local lifted, staying = if firstLifts then first else second, if firstLifts then second else first
		if firstLifts then
			UserInputService.InputEnded:Fire(lifted)
			UserInputService.TouchPinch:Fire({ at(staying) }, 1.1, 0, Pinch.End)
		else
			UserInputService.TouchPinch:Fire({ at(staying) }, 1.1, 0, Pinch.End)
			UserInputService.InputEnded:Fire(lifted)
		end
		local from = canvasNode.Position
		staying.Position += roblox.Vector3.new(5, 0, 0)
		UserInputService.InputChanged:Fire(staying)
		staying.Position += roblox.Vector3.new(60, 40, 0)
		UserInputService.InputChanged:Fire(staying)
		local moved = canvasNode.Position.X.Offset - from.X.Offset == 60 and canvasNode.Position.Y.Offset - from.Y.Offset == 40
		UserInputService.InputEnded:Fire(staying)
		pump()
		return highlighted and moved and not mapRoot:FindFirstChild("Glow_riverlands", true).Visible and #reals[selectionLayer]:GetChildren() == 0
	end
	check(flyToProvince("harrenhal", atlasZoom) and pinchThenPan(false), "after a pinch the first finger, still down, pans the map; lifting it clears the highlight and selects nothing")
	check(flyToProvince("harrenhal", atlasZoom) and pinchThenPan(true), "and when the first finger lifts first, the second one pans on")
	-- Two fingers that lift without moving afterwards are no tap either, pinched or not, also when
	-- the second finger lands off the map's land (on the map mode box, say).
	local function twoFingersInPlace(pinched: boolean, secondOnMap: boolean): boolean
		local atHarrenhal = screenAt(harrenhal.x, harrenhal.y)
		local first = { UserInputType = Touch, Position = atHarrenhal }
		local second = { UserInputType = Touch, Position = atHarrenhal + roblox.Vector3.new(150, 0, 0) }
		dragCatcher.InputBegan:Fire(first)
		if secondOnMap then
			dragCatcher.InputBegan:Fire(second)
		end
		if pinched then
			local positions = { roblox.Vector2.new(first.Position.X, first.Position.Y), roblox.Vector2.new(second.Position.X, second.Position.Y) }
			UserInputService.TouchPinch:Fire(positions, 1, 0, Pinch.Begin)
			UserInputService.TouchPinch:Fire(positions, 1.1, 0, Pinch.Change)
			UserInputService.TouchPinch:Fire(positions, 1.1, 0, Pinch.End)
		end
		UserInputService.InputEnded:Fire(second)
		UserInputService.InputEnded:Fire(first)
		pump()
		return #reals[selectionLayer]:GetChildren() == 0
	end
	check(twoFingersInPlace(true, true) and twoFingersInPlace(false, true) and twoFingersInPlace(true, false),
		"a pinch, or a two-finger tap, then lifting the fingers without moving them selects nothing")

	-- The map area changes size (the side panel hidden or shown).
	check(flyToProvince("harrenhal", 2), "zoom 2 again")
	local middle = mapPointUnder(640, 360)
	sizeOverrides[mapRoot] = roblox.Vector2.new(1000, 720)
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	check(near(canvasZoom(), 2, ZOOM_EPS) and stillUnder(middle, 500, 360), "when the map area narrows, the map point in the middle stays there at the same zoom")
	click(findByText("[ ]", "TextButton"))
	settle()
	sizeOverrides[mapRoot] = roblox.Vector2.new(1000, 900)
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	check(near(canvasZoom(), 900 / (bounds.maxY - bounds.minY) * MapConfig.View.FitMargin, ZOOM_EPS), "all of Westeros stays whole when the map area grows taller")
	click(findByText("[ ]", "TextButton"))
	settle()
	sizeOverrides[mapRoot] = roblox.Vector2.new(1188, 662)
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	check(near(canvasZoom(), wideZoomAt(1188), ZOOM_EPS), "and the wide view stays wide when it widens (the panel hidden)")
	-- A map area as tall as Westeros is narrow: the two views are one, and [ ] does no harm.
	sizeOverrides[mapRoot] = roblox.Vector2.new(300, 900)
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	click(findByText("[ ]", "TextButton"))
	settle()
	local tall = canvasZoom()
	click(findByText("[ ]", "TextButton"))
	settle()
	check(near(canvasZoom(), tall, ZOOM_EPS) and near(tall, 900 / (bounds.maxY - bounds.minY), ZOOM_EPS), "on a very tall map area both views are all of Westeros")

	-- On the real layout (a map area of 816 x 662) the wheel and a pinch zoom towards the pointer
	-- from the whole-map view on, in the political look; at Westeros's edges the view shifts just
	-- enough to keep the frame on screen.
	local REAL = roblox.Vector2.new(816, 662)
	sizeOverrides[mapRoot] = REAL
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	local realFit = REAL.Y / (bounds.maxY - bounds.minY) * MapConfig.View.FitMargin
	local function fromWholeMap(provinceId: string)
		if canvasZoom() > realFit + ZOOM_EPS then
			click(findByText("[ ]", "TextButton"))
			settle()
		end
		local position = Content.provinces[provinceId].position
		return roblox.Vector2.new(position.x, position.y), screenAt(position.x, position.y)
	end
	local kingsLanding, pointer = fromWholeMap("kings_landing")
	for _ = 1, 4 do
		wheel(pointer.X, pointer.Y, 1)
	end
	settle()
	check(near(canvasZoom(), realFit * MapConfig.Camera.WheelStep ^ 4, ZOOM_EPS) and stillUnder(kingsLanding, pointer.X, pointer.Y),
		"on the real layout, four wheel notches from the whole map zoom in on King's Landing, kept under the pointer")
	kingsLanding, pointer = fromWholeMap("kings_landing")
	local around = { roblox.Vector2.new(pointer.X - 60, pointer.Y), roblox.Vector2.new(pointer.X + 60, pointer.Y) }
	UserInputService.TouchPinch:Fire(around, 1, 0, Pinch.Begin)
	UserInputService.TouchPinch:Fire(around, 1.8, 0, Pinch.Change)
	UserInputService.TouchPinch:Fire(around, 1.8, 0, Pinch.End)
	check(near(canvasZoom(), realFit * 1.8, ZOOM_EPS) and stillUnder(kingsLanding, pointer.X, pointer.Y), "and a pinch from the whole map keeps King's Landing between the fingers")
	local pyke, pykePointer = fromWholeMap("pyke")
	for _ = 1, 5 do
		wheel(pykePointer.X, pykePointer.Y, 1)
	end
	settle()
	left, _, right = frameEdges()
	local pykeNow = screenAt(pyke.X, pyke.Y)
	check(left >= -1 and right <= REAL.X + 1 and math.abs(pykeNow.X - pykePointer.X) < 60 and near(pykeNow.Y, pykePointer.Y, 1),
		`zooming in at Pyke, on Westeros's west coast, keeps the whole frame on screen and Pyke near the pointer ({string.format("%.0f", pykeNow.X - pykePointer.X)} px off)`)

	MapController.focusProvince("harrenhal", 1000)
	settle()
	check(MapController.zoomLevel() == "close", "zoomed in fully the map reaches the Close level")
	sizeOverrides[mapRoot] = nil
	mapRoot:GetPropertyChangedSignal("AbsoluteSize"):Fire()

	-- The blend zone: the realm colours fade out over the duchies.
	check(countWedges(detailFills) == wedgeCount, "the duchy view is drawn with the same triangles")
	check(flyToProvince("harrenhal", blendZoom), `a flight to zoom {string.format("%.2f", blendZoom)} (the blend zone) ends there`)
	local blend = MapController.blend()
	check(MapController.zoomLevel() == "blend" and blend > 0.05 and blend < MapConfig.Zoom.BorderSwitch, `that zoom is in the blend zone (blend {string.format("%.2f", blend)})`)
	local function politicalFade(): number?
		local fade = nil
		for _, tile in tiles(fills) do
			if fade ~= nil and tile.ImageTransparency ~= fade then
				return nil
			end
			fade = tile.ImageTransparency
		end
		return fade
	end
	local function seaIs(expected): boolean
		local sea = mapRoot.BackgroundColor3
		return near(sea.R, expected.R, 1e-3) and near(sea.G, expected.G, 1e-3) and near(sea.B, expected.B, 1e-3)
	end
	-- Tiles overlap to hide their seams: a half-transparent one would show the overlap as a grid.
	check(fills.Visible and politicalFade() == 0 and seaIs(MapConfig.Sea), "the realm colours stay solid while their names fade, on the same sea")
	local northLabel = mapRoot:FindFirstChild("RealmLabel_north", true)
	check(northLabel.Visible and northLabel.TextTransparency > 0, "the realm names are fading")

	-- Zoomed in: duchies, and hovering lights up the one under the pointer.
	check(flyToProvince("harrenhal", atlasZoom), `a flight to zoom {string.format("%.2f", atlasZoom)} ends there`)
	check(MapController.zoomLevel() == "atlas" and MapController.blend() == 1, "that zoom is fully zoomed in")
	local function placeName(provinceId: string)
		return mapRoot:FindFirstChild(`Province_{provinceId}`, true):FindFirstChild("Label")
	end
	check(placeName("barrowlands").Visible and not placeName("winterfell").Visible,
		"a castle is named under its icon, unless its duchy name already says so")
	check(detailFills.Visible and not fills.Visible and not northLabel.Visible, "the realm colours and names are gone")
	local kingdomBorders = mapRoot:FindFirstChild("KingdomBorders", true)
	check(not mapRoot:FindFirstChild("RegionBorders", true).Visible and not kingdomBorders.Visible and paintedDashes() > 0, "the painted land's borders are drawn")
	local atlasLand = detailFills
	local function atlasColours()
		local colours = {}
		for index, part in reals[atlasLand]:GetDescendants() do
			if part.ClassName == "WedgePart" then
				colours[index] = part.Color
			end
		end
		return colours
	end
	local harrenhalShade, riverrunShade = colourOf(detailFills, "harrenhal"), colourOf(detailFills, "riverrun")
	UserInputService.InputChanged:Fire({ UserInputType = MouseMovement, Position = screenAt(harrenhal.x, harrenhal.y) })
	check(colourOf(detailFills, "harrenhal") ~= harrenhalShade and colourOf(detailFills, "riverrun") == riverrunShade, "hovering lights up only that duchy")
	UserInputService.InputChanged:Fire({ UserInputType = MouseMovement, Position = screenAt(990, 20) })
	check(colourOf(detailFills, "harrenhal") == harrenhalShade, "leaving it restores it")

	-- Terrain mode keeps the atlas: kingdom borders in the house colours, a faint fill on hover.
	click(guiRoot():FindFirstChild("Mode_terrain", true))
	check(mapRoot:FindFirstChild("PaintedLand").Visible and not kingdomBorders.Visible and not mapRoot:FindFirstChild("RegionBorders", true).Visible and seaIs(MapConfig.Atlas.Sea),
		"the Terrain mode zoomed in is painted too, over the atlas and its pale sea")
	local borderColours = {}
	for _, line in reals[kingdomBorders]:GetChildren() do
		borderColours[line.Color3:ToHex()] = true
	end
	local colourCount = 0
	for _ in borderColours do
		colourCount += 1
	end
	check(colourCount >= 8, `kingdom borders are shown in the house colours ({colourCount} colours)`)
	local plain = atlasColours()
	UserInputService.InputChanged:Fire({ UserInputType = MouseMovement, Position = screenAt(harrenhal.x, harrenhal.y) })
	check(mapRoot:FindFirstChild("KingdomHover_riverlands", true).Visible and not mapRoot:FindFirstChild("Glow_riverlands", true).Visible,
		"hovering the Riverlands outlines them in their house colour (not the political glow)")
	local tinted = 0
	for index, colour in atlasColours() do
		if colour ~= plain[index] then
			tinted += 1
		end
	end
	check(tinted > 0, `and gives them a faint fill ({tinted} triangles)`)
	UserInputService.InputChanged:Fire({ UserInputType = MouseMovement, Position = screenAt(990, 20) })
	local restored = true
	for index, colour in atlasColours() do
		if colour ~= plain[index] then
			restored = false
		end
	end
	check(restored and not mapRoot:FindFirstChild("KingdomHover_riverlands", true).Visible, "leaving the region restores it")
	click(guiRoot():FindFirstChild("Mode_houses", true))

	-- Army tokens stay on their army's point at every zoom, and stay clickable.
	local ArmyLayer = requirePath("StarterPlayer.StarterPlayerScripts.UI.ArmyLayer")
	local function tokenPlaced(armyId: string): boolean
		local armyToken = mapRoot:FindFirstChild(`Army_{armyId}`, true)
		local point = ArmyLayer.pointOf(armyId)
		if not armyToken or not point then
			return false
		end
		local x = canvasNode.Position.X.Offset + armyToken.Position.X.Scale * canvasNode.Size.X.Offset + armyToken.Position.X.Offset
		local y = canvasNode.Position.Y.Offset + armyToken.Position.Y.Scale * canvasNode.Size.Y.Offset + armyToken.Position.Y.Offset
		local expected = screenAt(point.X, point.Y)
		-- The flag's pole (4 px in from its left edge) stands on the army's point.
		return armyToken.Visible and armyToken.Parent.Visible and near(x + 4, expected.X, 1.5) and y < expected.Y and y > expected.Y - 40
	end
	local armyAt = store:army("army_3").locationId
	local placed = {}
	for _, zoom in { fitZoom, blendZoom, atlasZoom, closeZoom } do
		local ok = flyToProvince(armyAt, zoom) and tokenPlaced("army_3")
		table.insert(placed, `{MapController.zoomLevel()} {if ok then "ok" else "WRONG"}`)
	end
	check(table.concat(placed, ", ") == "political ok, blend ok, atlas ok, close ok", `army tokens stand on their army's point at every zoom level ({table.concat(placed, ", ")})`)
	check(canvasOnFills(), "the canvas still sits on the fills, close in")
	check(camerasUnmoved(), "no camera has moved through all that zooming and flying")
	dragMap(-90, 40)
	check(canvasOnFills() and camerasUnmoved(), "nor when the map is dragged, and the colours move with the borders")
	local hidden, wrong, sharp = 0, 0, true
	local view = mapRoot.AbsoluteSize
	for _, layer in { fills, detailFills } do
		for _, tile in tiles(layer) do
			local x = canvasNode.Position.X.Offset + tile.Position.X.Scale * canvasNode.Size.X.Offset
			local y = canvasNode.Position.Y.Offset + tile.Position.Y.Scale * canvasNode.Size.Y.Offset
			local w, h = tile.Size.X.Scale * canvasNode.Size.X.Offset, tile.Size.Y.Scale * canvasNode.Size.Y.Offset
			local onScreen = x < view.X and x + w > 0 and y < view.Y and y + h > 0
			sharp = sharp and w <= 1024 and h <= 1024
			if not tile.Visible then
				hidden += 1
				wrong += if onScreen then 1 else 0
			end
		end
	end
	check(hidden > 0 and wrong == 0, `close in, tiles off the screen are not drawn ({hidden} hidden, none of them in view)`)
	check(sharp, "and every tile is at most 1024 pixels, Roblox's limit for a sharp 3D view")
	tap(mapRoot:FindFirstChild("Army_army_3", true))
	check(armyPanel.Visible and edge(mapRoot:FindFirstChild("Army_army_3", true)) > 2, "and a click on a token selects its army in the atlas too")
	MapController.focusArmy("army_3")
	local armyPoint = ArmyLayer.pointOf("army_3")
	local arrived = settle()
	local armyScreen = screenAt(armyPoint.X, armyPoint.Y)
	check(arrived and near(armyScreen.X, 640, 1) and near(armyScreen.Y, 360, 1), "focusArmy flies to the army")

	-- The data modes stay political when zoomed in; the terrain mode shares the atlas palette.
	check(flyToProvince("harrenhal", atlasZoom), "the atlas zoom again")
	click(guiRoot():FindFirstChild("Mode_realm", true))
	check(MapController.blend() == 0 and fills.Visible and politicalFade() == 0 and not detailFills.Visible, "the Realm mode keeps its data colours when zoomed in (no atlas)")
	check(mapRoot:FindFirstChild("RegionBorders", true).Visible and not kingdomBorders.Visible and duchyBorders.Visible, "with its black borders and the duchy borders")
	click(guiRoot():FindFirstChild("Mode_terrain", true))
	check(MapController.blend() == 1 and detailFills.Visible, "the Terrain mode turns into the atlas when zoomed in")
	click(findByText("[ ]", "TextButton"))
	settle()
	local function isSandy(c): boolean
		return c.R > c.G and c.G > c.B and c.R - c.B > 0.15 and c.R > 0.6
	end
	-- A sub-territory's or feature's triangles, across every tile they reach.
	local function partColours(layer, id: string)
		local colours = {}
		for _, part in reals[layer]:GetDescendants() do
			if part.ClassName == "WedgePart" and part.Parent.Name == id then
				table.insert(colours, part.Color)
			end
		end
		return colours
	end
	local function provinceColours(model, provinceId: string)
		local colours = {}
		for _, sub in MapData.subTerritories do
			if sub.provinceId == provinceId then
				for _, colour in partColours(model, sub.id) do
					table.insert(colours, colour)
				end
			end
		end
		return colours
	end
	local function all(colours, test): boolean
		for _, colour in colours do
			if not test(colour) then
				return false
			end
		end
		return #colours > 0
	end
	check(all(provinceColours(fills, "sunspear"), isSandy) and all(provinceColours(fills, "the_greenblood"), isSandy), "the Terrain mode paints Dorne's desert sandy")
	check(all(provinceColours(atlasLand, "sunspear"), isSandy) and all(provinceColours(atlasLand, "the_greenblood"), isSandy), "and so does the atlas")
	check(all(provinceColours(fills, "kingsgrave"), function(c)
		return c.R > c.G + 0.08 and c.R > c.B + 0.1
	end), "Dorne's mountains lean reddish brown (the Red Mountains)")
	check(all(partColours(fills, "beyond_the_wall"), function(c)
		return c.R > 0.85 and c.G > 0.85 and c.B > 0.85
	end), "Beyond the Wall is near-white")
	check(findByText("The Red Mountains", "TextLabel") ~= nil and findByText("Desert", "TextLabel") ~= nil, "the Terrain legend shows the terrain types and the regional looks")
	click(guiRoot():FindFirstChild("Mode_houses", true))
	local ownColour
	for _, feature in MapData.specialFeatures do
		if feature.id == "beyond_the_wall" then
			ownColour = roblox.Color3.fromHex(feature.color)
		end
	end
	check(all(partColours(fills, "beyond_the_wall"), function(c)
		return c == ownColour
	end), "back in the Houses mode the features have their own colours again")

	-- MapConfig itself: zoom levels in order (the whole-map view political), colours for all the
	-- land, a frame around it.
	local camera = MapConfig.Camera
	check(1 < levels.BlendStart and levels.BlendStart < levels.BlendEnd and levels.BlendEnd <= levels.Atlas and levels.Atlas < levels.Notable
		and levels.Notable < levels.Close and levels.BlendSteps >= 1 and levels.BorderSwitch >= 0 and levels.BorderSwitch <= 1
		and camera.StartZoom <= levels.BlendStart and camera.FocusZoom >= levels.BlendEnd, "the zoom thresholds are in order: the start shows the realms, a focus the duchies")
	local rank = { political = 1, blend = 2, atlas = 3, close = 4 }
	local previousBlend, previousRank, ordered = -1, 0, true
	for step = 0, 1000 do
		local zoom = step / 100
		local value, levelRank = MapConfig.blend(zoom), rank[MapConfig.level(zoom)]
		if value < previousBlend or value < 0 or value > 1 or levelRank == nil or levelRank < previousRank then
			ordered = false
		end
		previousBlend, previousRank = value, levelRank
	end
	check(ordered and MapConfig.blend(levels.BlendStart) == 0 and MapConfig.blend(levels.BlendEnd) == 1 and MapConfig.level(levels.BlendStart) == "political"
		and MapConfig.level((levels.BlendStart + levels.BlendEnd) / 2) == "blend" and MapConfig.level(levels.Atlas) == "atlas" and MapConfig.level(levels.Close) == "close",
		"the blend rises from 0 to 1 across the blend zone and the levels follow the zoom in order")
	local uncoloured = {}
	for _, provinceId in Content.provinceIds do
		local province = Content.provinces[provinceId]
		if MapConfig.ProvinceLook[provinceId] == nil and MapConfig.RegionLook[province.regionId] == nil then
			table.insert(uncoloured, provinceId)
		end
	end
	for _, feature in MapData.specialFeatures do
		if MapConfig.FeatureLook[feature.id] == nil then
			table.insert(uncoloured, feature.id)
		end
	end
	check(#uncoloured == 0, `every province and special feature has a lore colour ({table.concat(uncoloured, ", ")})`)
	local loud = {}
	for name, colour in MapConfig.Palette do
		local _, saturation = colour:ToHSV()
		if saturation > 0.5 then
			table.insert(loud, name)
		end
	end
	check(#loud == 0, `the palette is muted: no colour above half saturation ({table.concat(loud, ", ")})`)
	local landBox = { minX = math.huge, minY = math.huge, maxX = -math.huge, maxY = -math.huge }
	local function enclose(paths)
		for _, path in paths do
			for i = 1, #path - 1, 2 do
				landBox.minX = math.min(landBox.minX, path[i])
				landBox.maxX = math.max(landBox.maxX, path[i])
				landBox.minY = math.min(landBox.minY, path[i + 1])
				landBox.maxY = math.max(landBox.maxY, path[i + 1])
			end
		end
	end
	for _, region in MapData.regions do
		enclose(region.paths)
	end
	for _, feature in MapData.specialFeatures do
		enclose(feature.paths)
	end
	-- At least 20 units of sea on every side, except where the frame reaches the end of the map.
	local function sea(gap: number, atMapEdge: boolean): boolean
		return gap >= (if atMapEdge then 0 else 20)
	end
	check(bounds.minX >= 0 and bounds.minY >= 0 and bounds.maxX <= MapData.width and bounds.maxY <= MapData.height
		and sea(landBox.minX - bounds.minX, bounds.minX <= 0) and sea(bounds.maxX - landBox.maxX, bounds.maxX >= MapData.width)
		and sea(landBox.minY - bounds.minY, bounds.minY <= 0) and sea(bounds.maxY - landBox.maxY, bounds.maxY >= MapData.height),
		`the frame holds all the land with a margin of sea (land x {landBox.minX}..{landBox.maxX}, y {landBox.minY}..{landBox.maxY})`)
	check(renderStepped:connectedCount() == 0, "the camera is at rest: nothing is connected to RenderStepped")
end
mapCameraChecks()

-- Every region reads as its look in the lore palette: the average of its provinces' lore colours
-- weighted by their area on the map (a large province decides much of a region's look).
local function regionLookChecks()
	local function area(path): number
		local sum, count = 0, #path // 2
		for i = 1, count do
			local j = i % count + 1
			sum += path[2 * i - 1] * path[2 * j] - path[2 * j - 1] * path[2 * i]
		end
		return math.abs(sum) / 2
	end
	local sums = {}
	for _, sub in MapData.subTerritories do
		local size = 0
		for _, path in sub.paths do
			size += area(path)
		end
		local colour = MapConfig.terrainColor(sub.provinceId)
		local sum = sums[sub.regionId] or { r = 0, g = 0, b = 0, area = 0 }
		sums[sub.regionId] = sum
		sum.r += colour.R * size
		sum.g += colour.G * size
		sum.b += colour.B * size
		sum.area += size
	end
	local function greenest(c): boolean
		return c.G > c.R and c.G > c.B
	end
	-- Each look as a test of the average colour c, its hue h (degrees), saturation s and value v.
	local looks: { { regionId: string, look: string, test: (any, number, number, number) -> boolean } } = {
		{ regionId = "north", look = "cold grey-green", test = function(c, _h, s)
			return greenest(c) and s <= 0.25
		end },
		{ regionId = "iron_islands", look = "grey rock", test = function(_c, _h, s)
			return s <= 0.08
		end },
		{ regionId = "riverlands", look = "lush green", test = function(c, _h, s)
			return greenest(c) and s >= 0.25
		end },
		{ regionId = "vale", look = "green valleys", test = function(c, _h, s)
			return greenest(c) and s >= 0.12
		end },
		{ regionId = "westerlands", look = "green-brown hills", test = function(_c, h, s)
			return h >= 45 and h <= 75 and s >= 0.15
		end },
		{ regionId = "reach", look = "rich green with gold", test = function(c, h, s)
			return greenest(c) and h <= 85 and s >= 0.3
		end },
		{ regionId = "crownlands", look = "soft green", test = function(c, _h, _s, v)
			return greenest(c) and v >= 0.65
		end },
		{ regionId = "stormlands", look = "dark green", test = function(c, _h, _s, v)
			return greenest(c) and v <= 0.6
		end },
		{ regionId = "dorne", look = "sand and ochre", test = function(c, h, _s, v)
			return c.R > c.G and c.G > c.B and h >= 30 and h <= 50 and v >= 0.65
		end },
	}
	local wrong = {}
	for _, entry in looks do
		local sum = sums[entry.regionId]
		local average = roblox.Color3.new(sum.r / sum.area, sum.g / sum.area, sum.b / sum.area)
		local h, s, v = average:ToHSV()
		if not entry.test(average, h * 360, s, v) then
			table.insert(wrong, `{entry.regionId} #{average:ToHex()} is not {entry.look}`)
		end
	end
	check(#wrong == 0, `every region reads as its look, weighted by area ({if #wrong > 0 then table.concat(wrong, "; ") else "nine regions"})`)
	local neck = MapConfig.terrainColor("moat_cailin")
	local neckHue, _, neckValue = neck:ToHSV()
	check(neckValue <= 0.5 and neckHue * 360 >= 50 and neckHue * 360 <= 90, "the Neck (Moat Cailin) is a dark green-brown marsh")
end
regionLookChecks()

-- Back to the lobby, and lead another house ------------------------------------------------------
clock.now += 30
local function lobbySays(fragment: string): boolean
	for _, node in reals[lobby]:GetDescendants() do
		if (node.ClassName == "TextLabel" or node.ClassName == "TextButton") and string.find(node.Text, fragment, 1, true) then
			return true
		end
	end
	return false
end
if findByText("Change house", "TextButton") then
	click(findByText("Close", "TextButton"))
end
-- The menu reads the save slot as it opens, so the lobby's own read, a moment later, is too soon.
click(findByText("Campaign", "TextButton") or findByText("Not saved!", "TextButton"))
local change = findByText("Change house", "TextButton")
check(change ~= nil, "the campaign menu offers changing house")
if change then
	click(change)
	check(lobby.Visible and not guiRoot().Root.Game.Visible and store:myHouseId() == nil, "it returns to the lobby")
	-- The server's clock and the client's wait both pass the cooldown.
	clock.now += GameConfig.Network.SaveInfoCooldownSeconds + 1
	task.wait(GameConfig.Network.SaveInfoCooldownSeconds + 0.3)
	pump()
	local load = findByText("Load saved campaign", "TextButton")
	check(load ~= nil and load:GetAttribute("Enabled") == true and lobbySays("Last save:"), "the home screen still offers the save when its first read of the slot came too soon")
	check(not lobbySays("leaves that save untouched") and lobbySays("carries on the running campaign"), "back from a game, it says the campaign carries on and keeps saving")
	click(lobby:FindFirstChild("Crest_lannister", true))
	click(findByText("Lead this house", "TextButton"))
	check(store:myHouseId() == "lannister" and guiRoot().Root.Game.Visible, "another house can then be led")
end

-- No speck of sea between the land's triangles ----------------------------------------------------
local function landCoverChecks()
	local FlatTriangles = requirePath("StarterPlayer.StarterPlayerScripts.UI.FlatTriangles")
	local Polygon = requirePath("ReplicatedStorage.Shared.Util.Polygon")
	-- Inside a wedge: within its box, on the solid side of its slanted face.
	local function inside(wedge, point): boolean
		local at = wedge.CFrame:PointToObjectSpace(point)
		local height, depth = wedge.Size.Y, wedge.Size.Z
		local slack = 1e-3 -- units: float rounding; under 0.004 px at the closest zoom
		return math.abs(at.Y) <= height / 2 + slack and math.abs(at.Z) <= depth / 2 + slack
			and (at.Y * depth - at.Z * height) / math.sqrt(height * height + depth * depth) <= slack
	end
	local triangles, bare = 0, 0
	for _, sub in MapData.subTerritories do
		for _, path in sub.paths do
			local list = Polygon.triangulate(path)
			for i = 1, #list - 5, 6 do
				local wedges = {}
				FlatTriangles.add(wedges, list[i], list[i + 1], list[i + 2], list[i + 3], list[i + 4], list[i + 5], 0, roblox.Color3.new(1, 1, 1))
				triangles += 1
				for edge = 0, 2 do
					local a, b = i + 2 * edge, i + 2 * ((edge + 1) % 3)
					for step = 1, 19 do
						local t = step / 20
						local point = roblox.Vector3.new(list[a] + (list[b] - list[a]) * t, 0, list[a + 1] + (list[b + 1] - list[a + 1]) * t)
						local covered = false
						for _, wedge in wedges do
							covered = covered or inside(wedge, point)
						end
						if not covered then
							bare += 1
						end
					end
				end
			end
		end
	end
	check(triangles > 3000 and bare == 0, `every edge of the land's {triangles} triangles is covered, so no sea shows through ({bare} bare points)`)
end
landCoverChecks()

-- The real avatars --------------------------------------------------------------------------------
local function avatarChecks()
	local CharacterAvatars = requirePath("ReplicatedStorage.Shared.Data.Characters.CharacterAvatars")
	local CharacterFigure = requirePath("StarterPlayer.StarterPlayerScripts.UI.CharacterFigure")
	local now = store.campaign.clock.date
	local folder = wrap(place:GetService("ReplicatedStorage")):FindFirstChild("CharacterAvatars")
	local rulers = 0
	for _, house in Content0.getBookmark(store.campaign.bookmarkId or "long_summer_297").houses do
		rulers += if avatarsAtStart[house.rulerId] then 1 else 0
	end
	check(rulers == 10 and not avatarsAtStart.cersei_lannister, `the server builds the ten rulers at the start, and no one else ({rulers})`)

	-- What the description behind a built model wore.
	local function dressedIn(characterId: string)
		local model = folder:FindFirstChild(characterId)
		local ids = {}
		for _, child in model:GetChildren() do
			if child:IsA("Accessory") then
				table.insert(ids, tonumber(child.Name))
			end
		end
		table.sort(ids)
		return table.concat(ids, ",")
	end
	local function listed(items): string
		local ids = {}
		for _, item in items do
			if not CharacterAvatars.BodyParts[item.kind] and not brokenAssets[item.id] then
				table.insert(ids, item.id)
			end
		end
		table.sort(ids)
		return table.concat(ids, ",")
	end
	local asDesigned = 0
	for _, characterId in { "eddard_stark", "robert_baratheon", "doran_martell", "jon_arryn", "hoster_tully", "walder_frey" } do
		asDesigned += if dressedIn(characterId) == listed(CharacterAvatars.Characters[characterId].items) then 1 else 0
	end
	check(asDesigned == 6, `each wears exactly the listed items, brows or no brows ({asDesigned} of 6)`)
	check(avatarWarnings > 0 and dressedIn("tywin_lannister") == listed(CharacterAvatars.wardrobes("tywin_lannister")[2]),
		"a lord whose coat fails to load is built in plain Roblox clothes")
	check(dressedIn("mace_tyrell") == listed(CharacterAvatars.wardrobes("mace_tyrell")[2]),
		"so is one whose coat is silently left off")
	check(dressedIn("balon_greyjoy") == listed(CharacterAvatars.wardrobes("balon_greyjoy")[3]),
		"and one whose face fails gets Roblox's own")
	check(dressedIn("roose_bolton") == listed(CharacterAvatars.wardrobes("roose_bolton")[3]),
		"one short of a piece that no outfit can load is shown without it")

	-- Cersei is built when first opened; while nothing of hers loads, the crest stands in.
	local builds = #describedAvatars
	brokenAssets[86499666] = "error" -- the woman's torso, in every outfit
	local none = CharacterFigure.view(store:character("cersei_lannister"), now, {})
	letBuildsFinish()
	check(#describedAvatars > builds and folder:FindFirstChild("cersei_lannister") == nil and none:FindFirstChild("Sigil_lannister") ~= nil,
		"opening someone else asks the server to build them; if even Roblox's own will not load, the crest stays")
	brokenAssets[86499666] = nil
	for i = #handlerErrors, 1, -1 do
		if string.find(handlerErrors[i], "[IronThrone][Avatars]", 1, true) then
			table.remove(handlerErrors, i)
		end
	end
	brokenAssets[85123839746505] = "missing" -- her gown, while her brows load
	brokenAssets[10725634831] = nil
	local first = CharacterFigure.view(store:character("cersei_lannister"), now, {})
	letBuildsFinish()
	check(folder:FindFirstChild("cersei_lannister") ~= nil and first:FindFirstChild("cersei_lannister", true) ~= nil and first:FindFirstChild("Sigil_lannister") == nil,
		"and a later visit builds and shows them")
	check(dressedIn("cersei_lannister") == table.concat({ listed(CharacterAvatars.wardrobes("cersei_lannister")[2]) }, ""),
		"in plain clothes when the gown is left off, brows notwithstanding")
	brokenAssets[85123839746505] = nil
	for i = #handlerErrors, 1, -1 do
		if string.find(handlerErrors[i], "[IronThrone][Avatars]", 1, true) then
			table.remove(handlerErrors, i)
		end
	end
	builds = #describedAvatars
	for _, asked in { "cersei_lannister", "eddard_stark", "__index", "nobody", 42, true } do
		AvatarService.request(asked)
	end
	AvatarService.request(nil)
	check(#describedAvatars == builds, "a request for someone built, or not an avatar, or nonsense builds nothing")

	-- One that has not arrived yet.
	local eddard = folder:FindFirstChild("eddard_stark")
	eddard.Parent = nil
	local early = CharacterFigure.view(store:character("eddard_stark"), now, {})
	local scene = early:FindFirstChild("Scene", true)
	check(early.Name == "Figure_eddard_stark" and early:FindFirstChild("Sigil_stark") ~= nil and scene ~= nil,
		"while an avatar is on its way the house crest is shown")
	eddard.Parent = folder
	local avatarModel = scene:FindFirstChildOfClass("WorldModel"):FindFirstChild("eddard_stark")
	check(avatarModel ~= nil and early:FindFirstChild("Sigil_stark") == nil, "and when it arrives it takes the crest's place")
	if avatarModel then
		local root = avatarModel:FindFirstChild("HumanoidRootPart")
		local head = avatarModel:FindFirstChild("Head")
		check(root.Anchored and math.abs(root.CFrame.Position.Y - 3) < 1e-3 and math.abs(root.CFrame.Position.X) < 1e-3,
			"standing with its feet on the origin")
		check(math.abs(head.CFrame.Position.Y - 4.5) < 1e-3, "in one piece")
		local animator = avatarModel:FindFirstChildOfClass("Humanoid"):FindFirstChildOfClass("Animator")
		check(animator ~= nil and playing[animator] == CharacterAvatars.IdleAnimation, "looping the natural standing animation")
	end
	-- Family members wait until someone opens them.
	check(folder:FindFirstChild("catelyn_tully") == nil and folder:FindFirstChild("rickon_stark") == nil, "family members are not built until someone opens them")
	CharacterFigure.view(store:character("catelyn_tully"), now, {})
	CharacterFigure.view(store:character("rickon_stark"), now, {})
	letBuildsFinish()
	check(dressedIn("catelyn_tully") == listed(CharacterAvatars.Characters.catelyn_tully.items), "opening a wife builds her in the listed items")
	local outfit = listed(CharacterAvatars.HouseOutfits.stark.child)
	local rickon, small = dressedIn("rickon_stark"), 0
	for id in string.gmatch(outfit, "%d+") do
		small += if string.find(rickon, id, 1, true) then 1 else 0
	end
	local scaled = false
	for _, description in describedAvatars do
		scaled = scaled or (math.abs(description.HeightScale - CharacterAvatars.Characters.rickon_stark.scales.height) < 1e-4
			and description.HeadScale > description.HeightScale)
	end
	check(small == #CharacterAvatars.HouseOutfits.stark.child and scaled, "a small child is built small, with a child's head, in the house's child clothes")

	-- Downloads. The rulers' are asked for as soon as the server has built them.
	local asked = 0
	for _, house in Content0.getBookmark("long_summer_297").houses do
		asked += if downloads.asked[house.rulerId] then 1 else 0
	end
	check(asked == 10, `every ruler's meshes and textures are downloaded ahead ({asked})`)
	local function loading(view): boolean
		return view:FindFirstChild("Loading") ~= nil
	end
	local function standing(view, characterId: string): boolean
		return view:FindFirstChild("Scene", true):FindFirstChildOfClass("WorldModel"):FindFirstChild(characterId) ~= nil
	end
	local parts = 0
	for _, piece in folder:FindFirstChild("catelyn_tully"):GetDescendants() do
		parts += if piece:IsA("BasePart") then 1 else 0
	end
	check(parts > 0 and folder:FindFirstChild("catelyn_tully"):GetAttribute("Parts") == parts, "the server says how many parts each avatar has")

	downloads.held = true
	local sansa = CharacterFigure.view(store:character("sansa_stark"), now, {})
	letBuildsFinish()
	check(not standing(sansa, "sansa_stark") and loading(sansa) and sansa:FindFirstChild("Sigil_stark") ~= nil,
		"while an avatar downloads, the crest and a loading note stay up")
	downloads.held = false
	letBuildsFinish()
	check(standing(sansa, "sansa_stark") and not loading(sansa) and sansa:FindFirstChild("Sigil_stark") == nil, "and then she takes their place")

	-- A model that reaches the player a piece at a time.
	local partial = folder:FindFirstChild("eddard_stark"):Clone()
	partial.Name = "bran_stark"
	partial:SetAttribute("Parts", 2)
	local head = partial:FindFirstChild("Head")
	head.Parent = nil
	partial.Parent = folder
	local bran = CharacterFigure.view(store:character("bran_stark"), now, {})
	letBuildsFinish()
	check(not standing(bran, "bran_stark") and loading(bran), "a model that has only partly arrived is not shown")
	head.Parent = partial
	letBuildsFinish()
	check(standing(bran, "bran_stark") and not loading(bran) and bran:FindFirstChild("Scene", true):FindFirstChildOfClass("WorldModel"):FindFirstChild("bran_stark"):FindFirstChild("Head") ~= nil,
		"it is shown once whole")

	-- Someone with no avatar (none today) would still get the block figure.
	local kept = CharacterAvatars.Characters.kevan_lannister
	CharacterAvatars.Characters.kevan_lannister = nil
	local block = CharacterFigure.view(store:character("kevan_lannister"), now, {})
	CharacterAvatars.Characters.kevan_lannister = kept
	check(block:FindFirstChild("Torso", true) ~= nil and block:FindFirstChild("Sigil_lannister") == nil, "someone with no avatar keeps the block figure")

	-- The camera leaves room under the boots and over the tallest head.
	local camera = block:FindFirstChild("Scene", true):FindFirstChildOfClass("Camera")
	local position, look = camera.CFrame.Position, camera.CFrame.LookVector
	local pitch = math.atan2(look.Y, math.sqrt(look.X ^ 2 + look.Z ^ 2))
	local half = math.rad(camera.FieldOfView / 2)
	local bottom = position.Y + math.tan(pitch - half) * math.abs(position.Z)
	local top = position.Y + math.tan(pitch + half) * math.abs(position.Z)
	check(bottom <= -1 and top >= 6.2, `the boots are clear of the picture's edge (it shows {string.format("%.2f", bottom)} to {string.format("%.2f", top)} studs)`)
	-- The character page's picture is tall and narrow: the arms must stay inside it too.
	local narrow = block:FindFirstChild("Scene", true)
	sizeOverrides[narrow] = roblox.Vector2.new(316, 636)
	narrow:GetPropertyChangedSignal("AbsoluteSize"):Fire()
	position, look = camera.CFrame.Position, camera.CFrame.LookVector
	pitch = math.atan2(look.Y, math.sqrt(look.X ^ 2 + look.Z ^ 2))
	local side = math.tan(half) * math.abs(position.Z) * 316 / 636
	bottom = position.Y + math.tan(pitch - half) * math.abs(position.Z)
	check(side >= 2.4 and bottom <= -1, `a narrow picture still holds the broadest lord ({string.format("%.2f", side)} studs each side)`)

	table.clear(brokenAssets) -- the later checks open everyone, with a whole catalogue
end
avatarChecks()

-- The lords' 3D figures ---------------------------------------------------------------------------
local function figureChecks()
	local CharacterFigure = requirePath("StarterPlayer.StarterPlayerScripts.UI.CharacterFigure")
	local now = store.campaign.clock.date
	local PARTS = { "Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg" }
	local built, broken = 0, {}
	for characterId, character in store.campaign.characters do
		local model = CharacterFigure.model(character, now)
		local whole = true
		for _, name in PARTS do
			whole = whole and model:FindFirstChild(name) ~= nil
		end
		local view = CharacterFigure.view(character, now, {})
		local shows = view:FindFirstChildOfClass("ViewportFrame") ~= nil
		if whole and shows and view.Name == `Figure_{characterId}` then
			built += 1
		else
			table.insert(broken, characterId)
		end
	end
	check(built == 52 and #broken == 0, `every character has a 3D figure ({built}; broken: {table.concat(broken, ", ")})`)
	local function headHeight(characterId: string): number
		return CharacterFigure.model(store:character(characterId), now):FindFirstChild("Head").CFrame.Position.Y
	end
	check(headHeight("rickon_stark") < headHeight("eddard_stark") - 1, "a small child stands much shorter than a grown man")
	local tywin = CharacterFigure.model(store:character("tywin_lannister"), now)
	local head = tywin:FindFirstChild("Head")
	local hair, chin, cheeks = 0, 0, {}
	for _, part in tywin:GetChildren() do
		if string.sub(part.Name, 1, 4) == "Hair" then
			hair += 1
		elseif part.Name == "Beard" or part.Name == "Moustache" then
			chin += 1
		elseif part.Name == "Whisker" then
			table.insert(cheeks, part.CFrame.Position - head.CFrame.Position)
		end
	end
	check(hair == 0 and chin == 0, "Tywin has no hair on his head and a bare chin and lip")
	check(#cheeks == 2 and cheeks[1].X * cheeks[2].X < 0 and math.abs(cheeks[1].X) > 0.3 and cheeks[1].Y < 0.05 and cheeks[1].Y > -0.5,
		"only side-whiskers, one on each cheek")
	local errorsBefore = #handlerErrors
	local fallback = CharacterFigure.view({ id = "nobody", houseId = "stark" }, now, {})
	check(fallback:FindFirstChild("Sigil_stark") ~= nil, "a figure that cannot be built shows the house crest instead")
	check(#handlerErrors == errorsBefore + 1, "and says so in the output")
	table.remove(handlerErrors)
end
figureChecks()

-- Milestone 3: mountains drawn, and land that changes hands changes colour ------------------------
local function mapTruthChecks()
	local MapConfig = requirePath("StarterPlayer.StarterPlayerScripts.UI.MapConfig")
	local heavy, closed = 0, 0
	for _, line in mapRoot:FindFirstChild("DuchyBorders", true):GetChildren() do
		if line.ClassName == "Path2D" and math.abs(line.Thickness - MapConfig.Barrier.thickness) < 1e-4 then
			heavy += 1
			closed += if line.Closed then 1 else 0
		end
	end
	check(heavy >= #MapData.barriers and closed == 0, `the mountain borders are drawn heavily, as open lines ({heavy})`)
	click(guiRoot():FindFirstChild("Province_the_eyrie", true))
	check(findContaining("The Twins · mountains, no way across") ~= nil, "the Eyrie's panel says which borders are mountains")

	local function fillOf(provinceId: string)
		for _, piece in MapData.subTerritories do
			if piece.provinceId == provinceId then
				return mapRoot:FindFirstChild("Fills"):FindFirstChild(piece.id, true):FindFirstChildOfClass("WedgePart").Color
			end
		end
		return nil
	end
	local function is(color, rgb): boolean
		return math.abs(color.R * 255 - rgb[1]) < 0.5 and math.abs(color.G * 255 - rgb[2]) < 0.5 and math.abs(color.B * 255 - rgb[3]) < 0.5
	end
	local asWas = networkCopy(host:syncPayload(1))
	local taken = networkCopy(host:syncPayload(1))
	taken.campaign.provinces.winterfell.ownerHouseId = "lannister"
	store:applyFull(taken)
	check(is(fillOf("winterfell"), Content.houses.lannister.mapColor), "a province taken by another house is painted in its colour")
	store:applyFull(asWas)
	check(is(fillOf("winterfell"), { 203, 210, 212 }), "and back again, in the pale colour of the North")
end
mapTruthChecks()

-- Painted land zoomed in (UI/PaintedLand and UI/PaintedBorders) ------------------------------------
local function paintedChecks()
	local MapController = requirePath("StarterPlayer.StarterPlayerScripts.Controllers.MapController")
	local MapConfig = requirePath("StarterPlayer.StarterPlayerScripts.UI.MapConfig")
	local PaintedLand = requirePath("StarterPlayer.StarterPlayerScripts.UI.PaintedLand")
	local Polygon = requirePath("ReplicatedStorage.Shared.Util.Polygon")
	local paint = mapRoot:FindFirstChild("PaintedLand")
	local canvas = mapRoot:FindFirstChild("Canvas")
	local function layer(name: string)
		return mapRoot:FindFirstChild(name, true)
	end
	local function mode(name: string)
		click(guiRoot():FindFirstChild(`Mode_{name}`, true))
	end
	local function zoom(): number
		return canvas.Size.Y.Offset / MapData.height
	end
	local function focus(provinceId: string, at: number)
		MapController.focusProvince(provinceId, at)
		settle()
		task.wait(0.05) -- let the loads finish
	end
	local function pictures(set: string): { any }
		local found = {}
		for _, node in reals[paint:FindFirstChild(set)]:GetChildren() do
			table.insert(found, wrap(node))
		end
		return found
	end
	-- The map rectangle a picture covers, and the one on screen (1280 x 720).
	local function rectOf(label)
		local x, y = label.Position.X.Scale * MapData.width, label.Position.Y.Scale * MapData.height
		local side = label.Size.X.Scale * MapData.width
		return x, y, side, label.Size.Y.Scale * MapData.height
	end
	local function onScreen()
		local z = zoom()
		local minX, minY = -canvas.Position.X.Offset / z, -canvas.Position.Y.Offset / z
		return minX, minY, minX + 1280 / z, minY + 720 / z
	end
	local function covered(): boolean
		local minX, minY, maxX, maxY = onScreen()
		for i = 0, 10 do
			for j = 0, 10 do
				local x, y = minX + (maxX - minX) * i / 10, minY + (maxY - minY) * j / 10
				local under = false
				for _, label in pictures("ClosePictures") do
					local px, py, side = rectOf(label)
					under = under or (label.Visible and x >= px and x <= px + side and y >= py and y <= py + side)
				end
				if not under then
					return false
				end
			end
		end
		return true
	end

	mode("houses")
	MapController.showWide(nil)
	settle()
	check(paint ~= nil and not paint.Visible and layer("RegionBorders").Visible, "the wide view keeps the flat realms, no painting")
	local far = pictures("FarPictures")
	local farLoaded = 0
	for _, label in far do
		farLoaded += if label.Visible then 1 else 0
	end
	check(#far == 8 and farLoaded == 8 and far[1].Image:match("^rbxassetid://%d+$") ~= nil, `the eight far pictures are loaded from the start ({farLoaded})`)

	downloads.held = true
	focus("harrenhal", 4)
	local close = pictures("ClosePictures")
	local hidden = 0
	for _, label in close do
		hidden += if label.Visible then 0 else 1
	end
	-- Every close picture on screen and one around is asked for, none beyond one and a half.
	local minX, minY, maxX, maxY = onScreen()
	local missing, stray = 0, 0
	for row = 1, 12 do
		for column = 1, 6 do
			local x, y = 56.25 + (column - 1) * 158.75, -3.125 + (row - 1) * 158.75
			local function within(margin: number): boolean
				local side = 160 * margin
				return x < maxX + side and x + 160 > minX - side and y < maxY + side and y + 160 > minY - side
			end
			local there = layer(string.format("land_summer_r%02d_c%d", row, column)) ~= nil
			missing += if within(0.99) and not there then 1 else 0
			stray += if there and not within(1.51) then 1 else 0
		end
	end
	check(paint.Visible and #close > 0 and missing == 0 and stray == 0, `zoomed in, the close pictures on screen and one around are asked for ({#close}: {missing} missing, {stray} far off)`)
	check(hidden == #close, "none shows until it has loaded: today's land stays under it")
	downloads.held = false
	task.wait(0.05)
	check(covered(), "once loaded the close pictures cover the whole screen")
	local sample
	for _, label in pictures("ClosePictures") do
		if label.Name == "land_summer_r08_c4" then
			sample = label
		end
	end
	local x, y, w, h = 0, 0, 0, 0
	if sample then
		x, y, w, h = rectOf(sample)
	end
	-- (UDim2 scales are single floats: a thousandth of a map unit is exact enough.)
	check(sample ~= nil and math.abs(x - 532.5) < 1e-3 and math.abs(y - 1108.125) < 1e-3 and math.abs(w - 160) < 1e-3 and math.abs(h - 160) < 1e-3
		and sample.Image == "rbxassetid://93549897626062", "a picture lies where pictures.csv puts it, square, with its id")
	check(paint.Position == canvas.Position and paint.Size == canvas.Size and paint.ZIndex < canvas.ZIndex, "the painting moves with the map, under the borders")

	-- A picture with no id leaves today's land there.
	local kept = PaintedLand.Ids.summer.land_summer_r11_c2
	PaintedLand.Ids.summer.land_summer_r11_c2 = nil
	focus("the_arbor", 4)
	check(#pictures("ClosePictures") > 0 and layer("land_summer_r11_c2") == nil and layer("land_summer_r11_c3") ~= nil, "a missing id draws nothing there")
	check(layer("land_summer_r08_c4") == nil, "pictures far from the screen are let go")
	PaintedLand.Ids.summer.land_summer_r11_c2 = kept

	-- Borders: nothing along the sea, duchies dashed, realms in their two colours.
	focus("harrenhal", 2.5)
	local borders = layer("PaintedBorders")
	check(borders.Visible and not layer("DuchyBorders").Visible and not layer("RegionBorders").Visible and not layer("FeatureBorders").Visible, "painted land has its own borders")
	local outlines = {}
	for _, id in Content.provinceIds do
		local paths = {}
		for _, sub in MapData.subTerritories do
			if sub.provinceId == id then
				for _, path in sub.paths do
					table.insert(paths, path)
				end
			end
		end
		outlines[id] = Polygon.unionOutline(paths)
	end
	for _, feature in MapData.specialFeatures do
		outlines[feature.id] = feature.paths
	end
	-- How many duchies and features a point lies on: one alone is coast.
	local function touching(px: number, py: number): number
		local found = 0
		for _, paths in outlines do
			if #Polygon.sharedRuns({ px, py, px, py }, paths, 0.6) > 0 then
				found += 1
			end
		end
		return found
	end
	local PaintedBorders = requirePath("StarterPlayer.StarterPlayerScripts.UI.PaintedBorders")
	PaintedBorders.cull(-1e4, -1e4, 1e4, 1e4) -- make every line of the map
	local coast, sampled, dashes, colours = 0, 0, 0, {}
	local white = MapConfig.Painted.Duchy.color
	local count = 0
	for _, line in reals[borders]:GetDescendants() do
		if line.ClassName == "Path2D" then
			local points = controlPoints[wrap(line)]
			if line.Color3 == white then
				dashes += 1
			elseif line.Color3 ~= MapConfig.Painted.Rim.color and line.Color3 ~= MapConfig.Barrier.color then
				colours[line.Color3:ToHex()] = true
			end
			for _, point in points do
				count += 1
				if count % 7 == 0 then -- every seventh point is plenty
					sampled += 1
					coast += if touching(point.Position.X.Scale * MapData.width, point.Position.Y.Scale * MapData.height) < 2 then 1 else 0
				end
			end
		end
	end
	check(sampled > 200 and coast == 0, `no painted border runs along the sea ({coast} of {sampled} sampled points)`)
	local realmColours = 0
	for _ in colours do
		realmColours += 1
	end
	check(dashes > 300 and realmColours >= 8, `duchies are dashed ({dashes} dashes) and realms lined in their colours ({realmColours})`)
	-- Each colour lies on its own side: the middle of its longest piece, as drawn at this zoom, is in
	-- a duchy the flat map paints in that colour.
	local function flatColour(id: string)
		local regionId = Content.provinces[id].regionId
		local houseId = store:province(id).ownerHouseId
		local realm = Content.houses[houseId].liege or houseId
		for _, region in MapData.regions do
			if region.id == regionId and region.houseId == realm then
				return MapConfig.RealmColors[regionId] or roblox.Color3.fromRGB(table.unpack(Content.houses[realm].mapColor))
			end
		end
		return roblox.Color3.fromRGB(table.unpack(Content.houses[realm].mapColor))
	end
	local function duchyAt(px: number, py: number): string?
		for _, id in Content.provinceIds do
			for _, loop in outlines[id] do
				if Polygon.contains(loop, px, py) then
					return id
				end
			end
		end
		return nil
	end
	local sides, wrongSide = 0, 0
	local z = zoom()
	local offsets: { [any]: { [string]: { any } } } = {} -- per border, each colour's pixel offsets
	for _, line in reals[borders]:GetDescendants() do
		if line.ClassName == "Path2D" and string.find(line.Parent.Name, "_lined", 1, true)
			and line.Color3 ~= MapConfig.Painted.Rim.color and line.Color3 ~= MapConfig.Barrier.color then
			local byColour = offsets[line.Parent] or {}
			offsets[line.Parent] = byColour
			local list = byColour[line.Color3:ToHex()] or {}
			byColour[line.Color3:ToHex()] = list
			for _, point in controlPoints[wrap(line)] do
				table.insert(list, roblox.Vector2.new(point.Position.X.Offset, point.Position.Y.Offset))
			end
			local drawn = {}
			for _, point in controlPoints[wrap(line)] do
				local p = point.Position
				table.insert(drawn, roblox.Vector2.new(p.X.Scale * MapData.width + p.X.Offset / z, p.Y.Scale * MapData.height + p.Y.Offset / z))
			end
			local middle, longest = nil, -1
			for i = 1, #drawn - 1 do
				if (drawn[i + 1] - drawn[i]).Magnitude > longest then
					middle, longest = (drawn[i] + drawn[i + 1]) / 2, (drawn[i + 1] - drawn[i]).Magnitude
				end
			end
			local duchy = duchyAt(middle.X, middle.Y)
			sides += 1
			wrongSide += if duchy and flatColour(duchy) == line.Color3 then 0 else 1
		end
	end
	check(sides > 20 and wrongSide == 0, `each realm colour runs along its own side of the border ({wrongSide} of {sides} wrong)`)
	local vertices, stacked = 0, 0
	for _, byColour in offsets do
		local both = {}
		for _, list in byColour do
			table.insert(both, list)
		end
		if #both == 2 and #both[1] == #both[2] then
			for i, offsetA in both[1] do
				vertices += 1
				stacked += if (offsetA - both[2][i]).Magnitude < 1.5 then 1 else 0
			end
		end
	end
	check(vertices > 100 and stacked == 0, `and the two colours stay side by side, in whole pixels ({stacked} of {vertices} points on top of each other)`)
	local function linesAlong(a: string, b: string): (number, { [string]: boolean })
		local dashed, found = 0, {}
		for _, line in reals[borders]:GetDescendants() do
			if line.ClassName == "Path2D" and line.Parent.Visible and string.find(line.Parent.Name, `{a}_{b}_`, 1, true) then
				if line.Color3 == white then
					dashed += 1
				else
					found[line.Color3:ToHex()] = true
				end
			end
		end
		return dashed, found
	end
	local function ordered(a: string, b: string): (string, string)
		local ia, ib = table.find(Content.provinceIds, a) :: number, table.find(Content.provinceIds, b) :: number
		return if ia < ib then a else b, if ia < ib then b else a
	end
	focus("the_twins", 2.5)
	local a, b = ordered("moat_cailin", "the_twins")
	local dashed, found = linesAlong(a, b)
	check(dashed == 0 and found[MapConfig.RealmColors.north:ToHex()] ~= nil, "the North meets the Riverlands in two house colours")
	local asWas = networkCopy(host:syncPayload(1))
	local taken = networkCopy(host:syncPayload(1))
	taken.campaign.provinces.the_twins.ownerHouseId = "stark"
	store:applyFull(taken)
	check(select(1, linesAlong(a, b)) > 0, "a duchy taken by the North is divided from it by a dashed line only")
	store:applyFull(asWas)
	check(select(1, linesAlong(a, b)) == 0, "and back again")
	focus("kings_landing", 2.5)
	local c, d = ordered("kings_landing", "storms_end")
	dashed, found = linesAlong(c, d)
	check(dashed == 0 and found[MapConfig.RealmColors.crownlands:ToHex()] ~= nil and found[roblox.Color3.fromRGB(table.unpack(Content.houses.baratheon.mapColor)):ToHex()] ~= nil,
		"the Crownlands and the Stormlands, one house's two realms, keep their two colours")
	local toggle = findByText("Duchy borders: on", "TextButton")
	click(toggle)
	local shownDashes = 0
	for _, line in reals[borders]:GetDescendants() do
		if line.ClassName == "Path2D" and line.Color3 == white and line.Parent.Visible then
			shownDashes += 1
		end
	end
	check(shownDashes == 0, "the duchy border switch hides the dashed lines")
	click(findByText("Duchy borders: off", "TextButton"))

	-- Names, hover and selection.
	local duchy = layer("DuchyLabel_harrenhal")
	local function halo(label)
		return label:FindFirstChildOfClass("UIStroke")
	end
	check(duchy.TextColor3 == MapConfig.Paper and halo(duchy).Color == MapConfig.Ink, "names are light with a dark outline on the painting")
	local function strokes(name: string): { [string]: number }
		local found = {}
		for _, line in reals[layer(name)]:GetDescendants() do
			if line.ClassName == "Path2D" and line.Parent.Visible then
				found[line.Color3:ToHex()] = (found[line.Color3:ToHex()] or 0) + 1
			end
		end
		return found
	end
	local harrenhal = Content.provinces.harrenhal.position
	local z = zoom()
	UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Position = roblox.Vector3.new(canvas.Position.X.Offset + harrenhal.x * z, canvas.Position.Y.Offset + harrenhal.y * z, 0) })
	local hover = strokes("PaintedHover")
	check(hover[MapConfig.Painted.Hover.color:ToHex()] ~= nil and hover[MapConfig.Painted.Rim.color:ToHex()] ~= nil, "the duchy under the pointer is ringed, on a dark rim")
	UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Position = roblox.Vector3.new(canvas.Position.X.Offset + 990 * z, canvas.Position.Y.Offset + 20 * z, 0) })
	check(next(strokes("PaintedHover")) == nil, "and not once it leaves")
	MapController.select("harrenhal")
	local selected = strokes("Selection")
	check(selected[MapConfig.Selection.color:ToHex()] ~= nil and selected[MapConfig.Painted.Rim.color:ToHex()] ~= nil, "the selection keeps its gold line, on a dark rim")

	-- Closer in on the painted maps.
	focus("harrenhal", 1000)
	check(math.abs(zoom() - MapConfig.Paint.MaxZoom) < 1e-3, `the Houses map zooms in to {MapConfig.Paint.MaxZoom}`)
	mode("terrain")
	check(paint.Visible and borders.Visible and not layer("KingdomBorders").Visible and math.abs(zoom() - MapConfig.Paint.MaxZoom) < 1e-3, "and so does the Terrain map, painted too")
	for _, name in { "realm", "relations", "wealth", "military" } do
		mode(name)
		check(not paint.Visible and not borders.Visible and layer("RegionBorders").Visible and layer("DuchyBorders").Visible
			and zoom() <= MapConfig.View.MaxZoom + 1e-3 and duchy.TextColor3 == MapConfig.Ink,
			`the {name} map is not painted, and stops at {MapConfig.View.MaxZoom}`)
	end
	mode("houses")
	check(paint.Visible and duchy.TextColor3 == MapConfig.Paper, "the Houses map shows the painting again")
	MapController.select(nil)
	MapController.showWide(nil)
	settle()
	check(not paint.Visible and layer("RegionBorders").Visible and duchy.TextColor3 == MapConfig.Ink, "zoomed out it is as before")
end
paintedChecks()

-- The 3D scene ------------------------------------------------------------------------------------
local function sceneChecks()
	local scenes = wrap(place:GetService("ReplicatedStorage")):FindFirstChild("Scenes")
	local kept = scenes:FindFirstChild("winterfell-full-size")
	local loose = 0
	for _, part in kept and kept:GetDescendants() or {} do
		loose += if part:IsA("BasePart") and not part.Anchored then 1 else 0
	end
	check(kept ~= nil and loose == 0 and place:GetService("Workspace"):FindFirstChild("winterfell-full-size") == nil,
		"the server keeps an imported castle out of the game world, anchored")

	click(guiRoot():FindFirstChild("Province_white_harbor", true))
	check(findContaining(" in 3D") == nil, "a province without a model offers no 3D view")
	click(guiRoot():FindFirstChild("Province_winterfell", true))
	local open = findByText("See Winterfell in 3D", "TextButton")
	check(open ~= nil, "Winterfell's panel offers to show it in 3D")
	if not open then
		return
	end
	local lighting = place:GetService("Lighting")
	settle() -- the map's own flight to Winterfell
	local clockBefore, zoomBefore = lighting.ClockTime, canvasZoom()
	local before = camera.CFrame
	click(open)
	local world = services.Workspace:FindFirstChild("IronThroneScene")
	local main = playerGui:FindFirstChild("IronThroneMain")
	local backdrop = playerGui:FindFirstChild("IronThroneBackdrop")
	check(world ~= nil and world:FindFirstChild("winterfell-full-size", true) ~= nil and main.Enabled == false and backdrop.Enabled == false,
		"it puts the castle in the world and takes the game's screens out of the way")
	local centre = roblox.Vector3.new(0, 0, 0)
	local function distance(): number
		return (camera.CFrame.Position - centre).Magnitude
	end
	local function lookingAtTheCastle(): boolean
		-- Dead ahead of the camera: a quarter of the way up the walls, above their middle.
		local seen = camera.CFrame:PointToObjectSpace(roblox.Vector3.new(0, 2 + (43 - 2) * 0.25, 0))
		return math.abs(seen.X) < 0.5 and math.abs(seen.Y) < 0.5 and seen.Z < 0
	end
	check(camera.CameraType == roblox.Enum.CameraType.Scriptable and camera.CFrame.Position.Y > 60 and lookingAtTheCastle() and distance() < 600,
		`seen from above, framed on its walls, not the far forest ({string.format("%.0f", distance())} studs)`)
	local snowTop, falling = nil, false
	for _, thing in world:GetDescendants() do
		if thing:IsA("BasePart") and thing.Material == roblox.Enum.Material.Snow then
			snowTop = thing.CFrame.Position.Y + thing.Size.Y / 2
		elseif thing:IsA("ParticleEmitter") then
			falling = true
		end
	end
	check(snowTop ~= nil and math.abs(snowTop - 2) < 0.1 and falling, "on snow at the level of its paths, with snow falling")

	local Input = services.UserInputService
	local press = { UserInputType = roblox.Enum.UserInputType.MouseButton1 }
	local start, away = camera.CFrame.Position, distance()
	Input.InputBegan:Fire(press, false)
	Input.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Delta = roblox.Vector3.new(150, 0, 0), Position = roblox.Vector3.new(700, 360, 0) }, false)
	Input.InputEnded:Fire(press, false)
	local turned = camera.CFrame.Position
	check((turned - start).Magnitude > 50 and math.abs(turned.Y - start.Y) < 1 and math.abs(distance() - away) < 30, "dragging turns around it")
	Input.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Delta = roblox.Vector3.new(150, 0, 0), Position = roblox.Vector3.new(700, 360, 0) }, false)
	check((camera.CFrame.Position - turned).Magnitude < 0.01, "only while the button is down")
	settle()
	Input.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseWheel, Position = roblox.Vector3.new(0, 0, 1) }, false)
	check(distance() < away - 20 and canvasZoom() == zoomBefore, "the wheel moves closer, and the map behind does not zoom")

	click(findByText("Back", "TextButton"))
	check(services.Workspace:FindFirstChild("IronThroneScene") == nil and camera.CameraType == roblox.Enum.CameraType.Custom
		and (camera.CFrame.Position - before.Position).Magnitude < 0.01 and camera.FieldOfView == 70
		and main.Enabled and backdrop.Enabled and lighting.ClockTime == clockBefore and scenes:FindFirstChild("winterfell-full-size") ~= nil,
		"Back returns to the game as it was")
	local away2 = camera.CFrame.Position
	Input.InputBegan:Fire(press, false)
	Input.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseMovement, Delta = roblox.Vector3.new(150, 0, 0), Position = roblox.Vector3.new(700, 360, 0) }, false)
	Input.InputEnded:Fire(press, false)
	check((camera.CFrame.Position - away2).Magnitude < 0.01, "and stops listening")
end
sceneChecks()

-- Character pages --------------------------------------------------------------------------------
local function characterPageChecks()
	click(findByText("Realm", "TextButton"))
	local page = guiRoot():FindFirstChild("CharacterPage", true)
	local function follow(characterId: string, within)
		local link = within:FindFirstChild(`Relative_{characterId}`, true)
		check(link ~= nil, `there is a link to {characterId}`)
		if link then
			click(link)
		end
	end
	local function shows(name: string): boolean
		return page.Visible and page:FindFirstChild("CharacterName", true).Text == name
	end
	follow("tywin_lannister", guiRoot():FindFirstChild("RealmPanel", true))
	check(shows("Tywin Lannister"), "the Realm tab opens its ruler's page")
	mapRoot.MouseEnter:Fire()
	settle()
	local zoomBefore = canvasZoom()
	services.UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseWheel, Position = roblox.Vector3.new(640, 360, 1) })
	settle()
	check(canvasZoom() == zoomBefore, "while a page is open the wheel does not zoom the map behind it")
	follow("cersei_lannister", page)
	check(shows("Cersei Lannister"), "a child's name opens the child's page")
	for _, relativeId in { "tywin_lannister", "joanna_lannister", "robert_baratheon", "joffrey_baratheon", "myrcella_baratheon", "tommen_baratheon" } do
		check(page:FindFirstChild(`Relative_{relativeId}`, true) ~= nil, `parents, spouse and children are listed ({relativeId})`)
	end
	follow("joanna_lannister", page)
	check(shows("Joanna Lannister") and findContaining("Died 273 AC") ~= nil, "the dead have a page marked with the year they died")
	click(findByText("Close", "TextButton"))
	mapRoot.MouseEnter:Fire()
	services.UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseWheel, Position = roblox.Vector3.new(640, 360, 1) })
	settle()
	check(canvasZoom() ~= zoomBefore, "and with the page closed it zooms again")

	-- Every character has a page.
	local CharacterPage = requirePath("StarterPlayer.StarterPlayerScripts.UI.CharacterPage")
	local CharacterRules = requirePath("ReplicatedStorage.Shared.Rules.CharacterRules")
	local holder = wrap(roblox.Instance.new("Frame"))
	local pages = CharacterPage.mount(holder, { store = store, isCompact = function()
		return false
	end })
	local shown, incomplete = 0, {}
	for characterId, character in store.campaign.characters do
		pages.open(characterId)
		local whole = holder:FindFirstChild("CharacterName", true).Text == CharacterRules.displayName(character)
		for _, skill in { "diplomacy", "martial", "stewardship", "intrigue", "learning", "prowess" } do
			whole = whole and holder:FindFirstChild(`Skill_{skill}`, true) ~= nil
		end
		for _, relativeId in { character.fatherId, character.motherId, character.spouseId } do
			whole = whole and holder:FindFirstChild(`Relative_{relativeId}`, true) ~= nil
		end
		if whole then
			shown += 1
		else
			table.insert(incomplete, characterId)
		end
	end
	check(shown == 52, `every character has a page ({shown}; incomplete: {table.concat(incomplete, ", ")})`)

	-- And every page can be reached by clicking, from a ruler's.
	local reached, queue = {}, {}
	for _, house in Content0.getBookmark("long_summer_297").houses do
		reached[house.rulerId] = true
		table.insert(queue, house.rulerId)
	end
	local count = #queue
	while #queue > 0 do
		pages.open(table.remove(queue))
		for _, descendant in holder:GetDescendants() do
			local linked = string.match(descendant.Name, "^Relative_(.+)$")
			if linked and not reached[linked] then
				reached[linked] = true
				count += 1
				table.insert(queue, linked)
			end
		end
	end
	local cut = {}
	for characterId in store.campaign.characters do
		if not reached[characterId] then
			table.insert(cut, characterId)
		end
	end
	table.sort(cut)
	check(count == 52, `every page is reachable from a ruler's ({count}; cut off: {table.concat(cut, ", ")})`)
end
characterPageChecks()

-- The home screen ---------------------------------------------------------------------------------
local function homeScreenChecks()
	host:playerJoined(2, "Ser Guest")
	host:handleRequest(2, Commands.SelectHouse, { houseId = "tyrell" })
	pump()
	clock.now += 30
	click(findByText("Campaign", "TextButton") or findByText("Not saved!", "TextButton"))
	click(findByText("Change house", "TextButton"))
	settle()
	local map = lobby:FindFirstChild("Map", true)
	local function clickLand(provinceId: string)
		local position = Content.provinces[provinceId].position
		local press = { UserInputType = roblox.Enum.UserInputType.MouseButton1, Position = screenAt(position.x, position.y) }
		map:FindFirstChild("DragCatcher").InputBegan:Fire(press)
		services.UserInputService.InputEnded:Fire(press)
		pump()
		settle()
	end
	local function leadButton()
		return findByText("Lead this house", "TextButton")
	end
	-- The home map's camera: two thirds of Westeros, in the part the panel and crests leave clear.
	local zooms = MapConfig.Zoom
	local function homeZoom(): number
		local covered = lobby:FindFirstChild("Crests", true).Size.Y.Offset + 16
		return (720 - covered) / (MapConfig.View.Bounds.maxY - MapConfig.View.Bounds.minY) * MapConfig.View.FitMargin / MapConfig.View.HomeShare
	end
	local function landColour(provinceId: string)
		for _, sub in MapData.subTerritories do
			if sub.provinceId == provinceId then
				return map:FindFirstChild("Fills"):FindFirstChild(sub.id, true):FindFirstChildOfClass("WedgePart").Color
			end
		end
		return nil
	end
	check(math.abs(canvasZoom() - homeZoom()) < ZOOM_EPS and MapConfig.View.HomeShare > 0.6 and MapConfig.View.HomeShare < 0.7,
		"the home map opens on about two thirds of Westeros, top to bottom")
	local clashes = realmClashes()
	check(#clashes == 0, `with no realm name over another ({table.concat(clashes, ", ")})`)
	check(lobby:FindFirstChild("Crests", true).Size.Y.Offset <= 70, "the crest strip is short")
	local north, riverlands = landColour("winterfell"), landColour("riverrun")
	click(lobby:FindFirstChild("Crest_stark", true))
	settle()
	check(math.abs(canvasZoom() - homeZoom()) < ZOOM_EPS, "picking a house keeps that zoom")
	local outline = map:FindFirstChild("OwnProvinces", true):FindFirstChildOfClass("Path2D")
	check(landColour("winterfell") == north and landColour("riverrun") ~= riverlands, "the other realms fade when a house is picked")
	check(outline ~= nil and outline.Thickness >= 3 and outline.Thickness > MapConfig.OwnProvinces.thickness, "and its lands get a thicker gold outline")
	clickLand("harrenhal")
	check(landColour("riverrun") == riverlands and landColour("winterfell") ~= north, "picking another house moves the fade")
	-- Zoom levels count from the uncovered width, not the width under the panel.
	local uncovered = (1280 - lobby:FindFirstChild("Panel", true).Size.X.Offset - 16) / (MapConfig.View.Bounds.maxX - MapConfig.View.Bounds.minX)
	local switch = uncovered * (zooms.BlendStart + (zooms.BlendEnd - zooms.BlendStart) * zooms.BorderSwitch)
	MapController.focusProvince("winterfell", switch * 1.02)
	settle()
	check(findByText("WINTERFELL", "TextLabel") ~= nil, "on the home map the duchies appear at a zoom of the uncovered width")
	MapController.focusProvince("winterfell", switch * 0.95)
	settle()
	check(findByText("WINTERFELL", "TextLabel") == nil, "and not before it")
	MapController.showWide(nil)
	settle()
	click(lobby:FindFirstChild("Crest_tyrell", true))
	settle()
	check(findContaining("Ser Guest") ~= nil and leadButton():GetAttribute("Enabled") == false, "a house another player leads names them and cannot be led")
	clickLand("dreadfort")
	check(findByText("House Bolton", "TextLabel") ~= nil and findByText("Hard", "TextLabel") ~= nil and leadButton():GetAttribute("Enabled") == true,
		"clicking the Dreadfort's land picks Bolton, marked hard")
	local dreadfort = Content.provinces.dreadfort.position
	local panel = lobby:FindFirstChild("Panel", true)
	check(screenAt(dreadfort.x, dreadfort.y).X < 1280 - panel.Size.X.Offset, "the map glides to the seat, clear of the panel")
	clickLand("the_twins")
	check(findByText("House Frey", "TextLabel") ~= nil, "and the Twins picks Frey")
	local bolton = store:house("frey")
	local shown = true
	for _, text in { "Gold", "Income", "Men", "Lands" } do
		shown = shown and findByText(text, "TextLabel") ~= nil
	end
	check(shown and findByText(EventText.troops(bolton.military.total), "TextLabel") ~= nil and lobby:FindFirstChild("Figure_walder_frey", true) ~= nil
		and lobby:FindFirstChild("Relative_stevron_frey", true) ~= nil, "the panel shows the lord, family, lands, gold, income and men")
	click(lobby:FindFirstChild("Relative_stevron_frey", true))
	check(guiRoot():FindFirstChild("CharacterPage", true).Visible, "a relative's name opens their page from the home screen")
	click(findByText("Close", "TextButton"))
	map.MouseEnter:Fire()
	local zoomBefore = canvasZoom()
	services.UserInputService.InputChanged:Fire({ UserInputType = roblox.Enum.UserInputType.MouseWheel, Position = roblox.Vector3.new(1180, 360, 1) })
	settle()
	check(canvasZoom() == zoomBefore, "the wheel over the panel scrolls it, not the map")

	click(findByText("[ ]", "TextButton"))
	settle()
	local clashes = realmClashes()
	check(#clashes == 0, `all of Westeros beside the panels: no realm name lies over another ({table.concat(clashes, ", ")})`)

	-- Nothing is cut off: padding inside a scrolling frame pushes its content past the edge.
	local cut = 0
	for _, node in reals[lobby]:GetDescendants() do
		if node.ClassName == "UIPadding" and node.Parent.ClassName == "ScrollingFrame" then
			cut += 1
		end
	end
	check(cut == 0 and panel.Position.X.Scale == 1 and panel.Position.X.Offset + panel.Size.X.Offset <= 0, "the panel stays inside the right edge")
	camera.ViewportSize = roblox.Vector2.new(667, 375)
	viewportChanged:Fire()
	click(lobby:FindFirstChild("Crest_stark", true))
	check(panel.Size.X.Scale == 1 and panel.Position.X.Offset == 0 and panel.Position.Y.Scale > 0.3 and math.abs(panel.Position.Y.Scale + panel.Size.Y.Scale - 1) < 1e-3,
		"on a phone the house panel sits along the bottom")
	camera.ViewportSize = VIEWPORT
	viewportChanged:Fire()

	local crest = lobby:FindFirstChild("Crest_martell", true)
	host.sim.state.houses.martell.treasury += 1
	host.sim.journal:markHouse("martell")
	pump()
	check(lobby:FindFirstChild("Crest_martell", true) == crest, "a change the home screen does not show leaves its crests alone")
	host.sim.state.houses.stark.treasury += 1000
	host.sim.journal:markHouse("stark")
	pump()
	check(findContaining(requirePath("StarterPlayer.StarterPlayerScripts.UI.Format").gold(host.sim.state.houses.stark.treasury)) ~= nil, "and one it shows is drawn")

	-- With others in the game, New game asks first.
	clock.now += 30
	click(findByText("New game", "TextButton"))
	local confirm = findByText("Start new game", "TextButton")
	check(confirm ~= nil and findContaining("1 other player") ~= nil and host.sessions:houseOf(2) == "tyrell", "with others in, New game asks first")
	click(findByText("Cancel", "TextButton"))
	check(findByText("Start new game", "TextButton") == nil and host.sessions:houseOf(2) == "tyrell", "and can be called off")
	clock.now += 30
	click(findByText("New game", "TextButton"))
	click(findByText("Start new game", "TextButton"))
	check(host.sessions:houseOf(2) == nil, "confirmed, everyone is back at the map table")

	-- Guests, and hosts with nothing saved, go straight to the map table.
	local LobbyScreen = requirePath("StarterPlayer.StarterPlayerScripts.UI.LobbyScreen")
	for _, case in { { name = "a guest", isHost = false }, { name = "a host with no save", isHost = true } } do
		local session = networkCopy(host:syncPayload(1)).session
		session.isHost = case.isHost
		local holder = wrap(roblox.Instance.new("Frame"))
		local screen = LobbyScreen.mount(holder, {
			store = setmetatable({ session = session }, { __index = store }),
			run = function(_commandName, _payload, _key, onDone)
				onDone({ ok = true, code = "Ok", message = "", data = { exists = false } })
			end,
			isCompact = function()
				return false
			end,
			isPhone = function()
				return false
			end,
			screenSize = function()
				return VIEWPORT
			end,
			showCharacter = function() end,
		}, { picked = function() end, layout = function() end })
		screen.setVisible(true)
		check(holder:FindFirstChild("Opening", true).Visible == false and holder:FindFirstChild("Panel", true).Visible == true, `{case.name} goes straight to the map table`)
	end
end
homeScreenChecks()

-- War (milestone M4) on the screens ---------------------------------------------------------------
local function warChecks()
	clock.now += 30
	click(lobby:FindFirstChild("Crest_stark", true))
	click(findByText("Lead this house", "TextButton"))
	check(store:myHouseId() == "stark", "a new game, led as House Stark")
	local map = guiRoot().Root.Game:FindFirstChild("Map", true)
	local MapData = requirePath("ReplicatedStorage.Shared.Data.World.MapData")
	local Content = requirePath("ReplicatedStorage.Shared.Data.Content")
	local state = function()
		return host.sim.state
	end
	local function enabled(button): boolean
		return button ~= nil and button:GetAttribute("Enabled") ~= false
	end
	local function colourOf(provinceId: string)
		for _, piece in MapData.subTerritories do
			if piece.provinceId == provinceId then
				return map:FindFirstChild("Fills"):FindFirstChild(piece.id, true):FindFirstChildOfClass("WedgePart").Color
			end
		end
		return nil
	end
	local function passDays(count: number)
		for _ = 1, count do
			host.sim:advanceDay()
		end
		pump()
	end
	local function place(id: string, houseId: string, provinceId: string, units)
		local x, y = requirePath("ReplicatedStorage.Shared.Rules.MovementRules").castle(provinceId)
		state().armies[id] = {
			id = id, houseId = houseId, originId = provinceId, locationId = provinceId, units = units,
			x = x, y = y, fleeing = false, morale = 70, supply = 100, gather = false, starving = false,
		}
		state().nextArmySerial = math.max(state().nextArmySerial, tonumber(string.match(id, "%d+$")) + 1)
		host.sim.journal:markArmy(id)
		pump()
	end

	-- A war declared on us is put in front of us: who, why and what they want.
	host.sim:setSpeed(3)
	host.sim:setPaused(false)
	pump()
	host.sim:submit({ kind = "ai", houseId = "lannister" }, Protocol.Commands.DeclareWar, { provinceId = "barrowlands" })
	pump()
	check(findByText("House Lannister declares war on you", "TextLabel") ~= nil, "a declaration of war is put in front of the player")
	check(findContaining("Eddard Stark condemned the Kingslayer") ~= nil and findContaining("They want The Barrowlands") ~= nil, "with why and what they want")
	local expected = if #host.sessions:list() == 1 then "The game is paused." else "The game has slowed to its slowest speed."
	check(findByText(expected, "TextLabel") ~= nil, `and what became of the clock ({expected})`)
	click(findByText("Close", "TextButton"))
	check(findByText("House Lannister declares war on you", "TextLabel") == nil, "Close puts it away")
	state().wars = {}
	host.sim.journal:markWar()
	host.sim:setPaused(true)
	pump()

	click(findByText("Diplomacy", "TextButton"))
	click(guiRoot():FindFirstChild("Province_riverrun", true))
	local friend = findByText("Declare war for Riverrun", "TextButton")
	check(friend ~= nil and not enabled(friend), "no war can be declared on a friend's province")
	click(guiRoot():FindFirstChild("Province_golden_tooth", true))
	local declare = findByText("Declare war for The Golden Tooth", "TextButton")
	check(enabled(declare), "a rival's province offers a declaration of war")
	click(declare)
	check(next(state().wars) == nil, "which asks to be confirmed")
	click(findByText("Confirm war", "TextButton"))
	check(state().wars["lannister|stark"] ~= nil, "and then the houses are at war")
	check(findContaining("At war with House Lannister") ~= nil, "the province says so")
	check(findContaining("War: your house against House Lannister") ~= nil, "and the chronicle records it")

	click(findByText("Peace terms", "TextButton"))
	local demand = findContaining("Demand The Golden Tooth")
	check(findContaining("War score") ~= nil and findByText("Offer white peace", "TextButton") ~= nil and findByText("Give in", "TextButton") ~= nil,
		"Diplomacy shows the war score and the ways to end it")
	check(demand ~= nil and not enabled(demand), "terms cannot be dictated before you are winning")

	place("army_90", "stark", "golden_tooth", { levy_spearmen = 20000 })
	place("army_91", "lannister", "golden_tooth", { levy_spearmen = 3000 })
	passDays(1)
	local marker = map:FindFirstChild("Battle_golden_tooth", true)
	check(marker ~= nil, "a battle is marked on the map")
	click(findByText("Military", "TextButton"))
	click(map:FindFirstChild("Army_army_90", true))
	check(findContaining("In battle at The Golden Tooth") ~= nil, "the army panel says it is fighting")
	local move = findByText("Move…", "TextButton")
	check(move ~= nil and not enabled(move), "and offers no march out of it")
	passDays(12)
	check(map:FindFirstChild("Battle_golden_tooth", true) == nil, "the marker goes when the battle ends")

	local siege = map:FindFirstChild("Siege_golden_tooth", true)
	check(siege ~= nil and string.find(siege.Text, "%%") ~= nil, "then the siege is marked with its progress")
	local before = colourOf("golden_tooth")
	state().provinces.golden_tooth.occupierHouseId = "stark"
	state().provinces.golden_tooth.garrisonTroops = 0
	state().sieges.golden_tooth = nil
	host.sim.journal:markProvince("golden_tooth")
	host.sim.journal:markWar()
	pump()
	check(colourOf("golden_tooth") ~= before, "occupied land shows it on the map")
	local conquests = map:FindFirstChild("Conquests", true)
	check(conquests ~= nil and #conquests:GetChildren() > 0, "with the occupier's outline")

	click(findByText("Diplomacy", "TextButton"))
	demand = findContaining("Demand The Golden Tooth")
	check(enabled(demand), "holding the goal, terms can be dictated")
	click(demand)
	click(findByText("Confirm", "TextButton"))
	check(next(state().wars) == nil and state().provinces.golden_tooth.ownerHouseId == "stark", "and the province changes hands")
	local c, stark = colourOf("golden_tooth"), Content.houses.stark.mapColor
	check(math.abs(c.R * 255 - stark[1]) < 1 and math.abs(c.G * 255 - stark[2]) < 1, "it takes its new lord's colour")
	check(#map:FindFirstChild("Conquests", true):GetChildren() > 0, "and keeps a realm border of its own")
	check(findByText("Offer white peace", "TextButton") == nil, "the war is gone from Diplomacy")

	-- The march bar: a voyage is its own choice, and an enemy gate castle is named.
	local function today(): number
		return requirePath("ServerScriptService.Simulation.CampaignState").todayNumber(state())
	end
	local function choose(armyId: string, provinceId: string)
		click(findByText("Military", "TextButton"))
		click(map:FindFirstChild(`Army_{armyId}`, true))
		click(findByText("Move…", "TextButton"))
		click(map:FindFirstChild(`Province_{provinceId}`, true))
	end
	clock.now += 3
	place("army_92", "stark", "riverrun", { levy_spearmen = 2000 })
	choose("army_92", "dragonstone")
	local sea = findByText("Go by sea", "TextButton")
	check(findContaining("no way overland") ~= nil and not enabled(findByText("March", "TextButton")) and enabled(sea),
		"an island cannot be marched to, but can be sailed to")
	check(findContaining("gold, 4 ships") ~= nil and state().armies.army_92.trip == nil, "with the fare and ships shown before anything is ordered")
	local sailings = countRequests(Commands.SailArmy)
	click(sea)
	check(countRequests(Commands.SailArmy) == sailings + 1 and state().armies.army_92.trip ~= nil, "Go by sea sends the army to sea")
	local sailRoute = map:FindFirstChild("Route_army_92", true)
	check(sailRoute ~= nil and sailRoute:FindFirstChild("Dash") ~= nil, "and its voyage is drawn in dashes")
	local MovementRules = requirePath("ReplicatedStorage.Shared.Rules.MovementRules")
	for _ = 1, 80 do
		if MovementRules.activity(state().armies.army_92, today()) == "sail" then
			break
		end
		passDays(1)
	end
	click(findByText("Military", "TextButton"))
	click(map:FindFirstChild("Army_army_92", true))
	local atSeaMove = findByText("Move…", "TextButton")
	check(MovementRules.activity(state().armies.army_92, today()) == "sail" and atSeaMove ~= nil and not enabled(atSeaMove), "a fleet at sea takes no new destination")

	local WarRules = requirePath("ReplicatedStorage.Shared.Rules.WarRules")
	state().wars[WarRules.key("stark", "arryn")] = {
		key = WarRules.key("stark", "arryn"), attacker = "stark", defender = "arryn", goalProvinceId = "the_eyrie",
		startDay = today(), battleScore = 0, offers = {},
	}
	host.sim.journal:markWar()
	pump()
	clock.now += 3
	place("army_93", "stark", "riverrun", { levy_spearmen = 3000 })
	choose("army_93", "the_eyrie")
	check(findByText("In the way", "TextLabel") ~= nil and findByText("The Bloody Gate", "TextLabel") ~= nil and not enabled(findByText("March", "TextButton")),
		"an enemy gate castle in the way is named and blocks the march")
	place("army_94", "stark", "gulltown", { levy_spearmen = 2000 })
	place("army_95", "arryn", "gulltown", { levy_spearmen = 2000 })
	passDays(1)
	check(next(state().battles) ~= nil and map.Parent:FindFirstChild("MarchBar") ~= nil, "a battle elsewhere leaves the march bar up")
	click(findByText("Cancel", "TextButton"))
	check(map.Parent:FindFirstChild("MarchBar") == nil and findByText("Move…", "TextButton") ~= nil, "Cancel puts the bar away")
end
warChecks()

-- Wrap up -----------------------------------------------------------------------------------------
task.wait(0) -- let spawned threads settle
for _, line in serverLog do
	if string.find(line, "error:", 1, true) then
		table.insert(handlerErrors, `server {line}`)
	end
end
check(#handlerErrors == 0, `no errors in client handlers or the server ({#handlerErrors})`)
for _, message in handlerErrors do
	print(`    {message}`)
end
print(if failures == 0 then "UI smoke test passed" else `UI smoke test: {failures} failure(s)`)
process.exit(if failures == 0 then 0 else 1)
