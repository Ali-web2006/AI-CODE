--!strict
--[[
	CampaignHost — the application layer between Roblox adapters and the simulation.

	Responsibilities:
	  * owns the running Simulation and the SessionRegistry
	  * routes every client request: type checks -> rate limit -> session authorization ->
	    session command or CommandProcessor (game commands)
	  * enforces the clock permission policy (GameConfig.Sessions)
	  * save / load / autosave: CampaignStorage, whose functions are methods of the host
	  * builds per-player, sequenced replication payloads from the ChangeJournal

	It never touches Instances, RemoteEvents or DataStoreService; the Services folder adapts it to
	Roblox. That makes the complete request pipeline testable headlessly (tests/specs).

	The acting house of a game command is ALWAYS taken from the server-side session, never from
	the payload, so a client cannot act for a house it does not control.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CalendarDate = require(ReplicatedStorage.Shared.Util.CalendarDate)
local Content = require(ReplicatedStorage.Shared.Data.Content)
local GameTypes = require(ReplicatedStorage.Shared.Types.GameTypes)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)

local SimulationFolder = script.Parent.Parent.Simulation
local CampaignState = require(SimulationFolder.CampaignState)
local CommandProcessor = require(SimulationFolder.CommandProcessor)
local ContentValidator = require(SimulationFolder.ContentValidator)
local Diagnostics = require(SimulationFolder.Diagnostics)
local PayloadSchema = require(SimulationFolder.PayloadSchema)
local RateLimiter = require(SimulationFolder.RateLimiter)
local SimContext = require(SimulationFolder.SimContext)
local Simulation = require(SimulationFolder.Simulation)
local Snapshot = require(SimulationFolder.Snapshot)
local StateInvariants = require(SimulationFolder.StateInvariants)

local CampaignRepository = require(script.Parent.CampaignRepository)
local CampaignStorage = require(script.Parent.CampaignStorage)
local SessionRegistry = require(script.Parent.SessionRegistry)

local Codes = Protocol.ResultCodes
local Commands = Protocol.Commands

type Config = SimContext.Config
type Result = GameTypes.CommandResult

export type PersistenceStatus = CampaignStorage.PersistenceStatus

export type Options = {
	config: Config,
	environment: "development" | "production",
	seed: number,
	campaignId: string,
	bookmarkId: string?,
	now: () -> number, -- monotonic seconds (os.clock)
	wallClock: () -> number, -- unix seconds for save timestamps (os.time)
	diagnostics: Diagnostics.Diagnostics,
	repository: CampaignRepository.CampaignRepository?,
	persistence: PersistenceStatus,
}

export type ReplicationMessage = {
	userId: number,
	payload: { [string]: any },
}

-- Payload schemas for session commands (game command schemas live with their commands).
local SESSION_SCHEMAS: { [string]: PayloadSchema.Schema } = {
	[Commands.SelectHouse] = { houseId = "id" },
	[Commands.LeaveHouse] = {},
	[Commands.NewGame] = { confirm = "boolean" },
	[Commands.SetSpeed] = { speed = "speed" },
	[Commands.SetPaused] = { paused = "boolean" },
	[Commands.GetSaveInfo] = {},
	[Commands.SaveCampaign] = {},
	[Commands.OverwriteSave] = {},
	[Commands.LoadCampaign] = {},
	[Commands.DebugAdvanceMonth] = {},
}

type SaveTarget = CampaignStorage.SaveTarget

local CampaignHost = {}
CampaignHost.__index = CampaignHost

type CampaignHostData = {
	config: Config,
	environment: "development" | "production",
	now: () -> number,
	wallClock: () -> number,
	diagnostics: Diagnostics.Diagnostics,
	repository: CampaignRepository.CampaignRepository?,
	persistence: PersistenceStatus,
	sessions: SessionRegistry.SessionRegistry,
	rateLimiter: RateLimiter.RateLimiter,
	sim: Simulation.Simulation,
	playerSeq: { [number]: number },
	seed: number, -- the first campaign's, reused by new games in development
	campaignId: string,
	bookmark: GameTypes.BookmarkDefinition,
	newGames: number,
	lastHouse: { [number]: string }, -- the house each user last led, for the save's summary
	lastReplicationAt: number,
	flushRequested: boolean,
	saving: boolean,
	dirtySinceSave: boolean,
	slotRevisions: { [number]: number }, -- slots this campaign may write, at these revisions
	overwriteOffer: { userId: number, revision: number }?, -- awaiting the host's confirmation
	departedHost: SaveTarget?, -- where to save once nobody is connected
	owedSaves: { [number]: SaveTarget }, -- departed hosts whose slot is still behind
	saveFailing: boolean, -- the last unasked save failed; shown to every player
	reportedSaveFailure: string?, -- so a repeating autosave failure is announced once
}

export type CampaignHost = typeof(setmetatable({} :: CampaignHostData, CampaignHost))

local function ok(message: string, data: { [string]: any }?): Result
	return { ok = true, code = Codes.Ok, message = message, data = data }
end

local function reject(code: string, message: string): Result
	return { ok = false, code = code, message = message }
end

local function validateContent(config: Config, bookmark: GameTypes.BookmarkDefinition, diagnostics: Diagnostics.Diagnostics)
	local raw = Content.raw
	local report = ContentValidator.validate({
		terrains = raw.terrains,
		holdingKinds = raw.holdingKinds,
		regions = raw.regions,
		provinces = raw.provinces,
		houses = raw.houses,
		traits = raw.traits,
		cultures = raw.cultures,
		faiths = raw.faiths,
		military = raw.military,
		map = Content.map,
	}, bookmark, config)
	for _, warning in report.warnings do
		diagnostics:warn("Content", warning)
	end
	if #report.errors > 0 then
		for _, problem in report.errors do
			diagnostics:error("Content", problem)
		end
		error(`[IronThrone][Content] {#report.errors} content error(s) in bookmark '{bookmark.id}'; the campaign cannot start. See the log above.`)
	end
end

-- A campaign at the start of the bookmark, checked against its invariants.
local function freshState(self: CampaignHost, seed: number, campaignId: string): GameTypes.CampaignState
	local config = self.config
	local state = CampaignState.createFromBookmark(self.bookmark, {
		seed = seed,
		campaignId = campaignId,
		schemaVersion = config.SchemaVersion,
		clockConfig = config.Clock,
		aiConfig = config.AI,
		militaryConfig = config.Military,
	})
	local violations = StateInvariants.check(state, config)
	if #violations > 0 then
		for _, violation in violations do
			self.diagnostics:error("Campaign", violation)
		end
		error("[IronThrone][Campaign] the initial campaign state is inconsistent; see the log above.")
	end
	return state
end

function CampaignHost.new(options: Options): CampaignHost
	local config = options.config
	local bookmarkId = options.bookmarkId or config.DefaultBookmarkId
	local bookmark = Content.getBookmark(bookmarkId)
	if not bookmark then
		error(`[IronThrone][Campaign] unknown bookmark '{bookmarkId}'`)
	end
	validateContent(config, bookmark, options.diagnostics)

	local self = setmetatable({
		config = config,
		environment = options.environment,
		now = options.now,
		wallClock = options.wallClock,
		diagnostics = options.diagnostics,
		repository = options.repository,
		persistence = options.persistence,
		sessions = SessionRegistry.new(config.Sessions, options.now),
		rateLimiter = RateLimiter.new(config.Network.RateLimit.Capacity, config.Network.RateLimit.RefillPerSecond, options.now),
		sim = nil :: any,
		playerSeq = {},
		seed = options.seed,
		campaignId = options.campaignId,
		bookmark = bookmark,
		newGames = 0,
		lastHouse = {},
		lastReplicationAt = -math.huge,
		flushRequested = false,
		saving = false,
		dirtySinceSave = false,
		slotRevisions = {},
		overwriteOffer = nil :: { userId: number, revision: number }?,
		departedHost = nil :: SaveTarget?,
		owedSaves = {},
		saveFailing = false,
		reportedSaveFailure = nil :: string?,
	}, CampaignHost)

	local state = freshState(self, options.seed, options.campaignId)
	self:installState(state)
	options.diagnostics:info(
		"Campaign",
		`started '{bookmark.name}' ({bookmark.id}) at {CalendarDate.format(state.clock.date)} with seed {options.seed} [{options.environment}]`
	)
	return self
end

-- Replaces the running simulation (new campaign or loaded save).
function CampaignHost.installState(self: CampaignHost, state: GameTypes.CampaignState)
	local sessions = self.sessions
	self.sim = Simulation.new({
		state = state,
		config = self.config,
		diagnostics = self.diagnostics,
		isHumanControlled = function(houseId: string)
			return sessions:isHumanControlled(houseId)
		end,
	})
	local sim = self.sim
	sim.warDeclared = function(_attacker: string, defender: string)
		self:warOnPlayer(defender)
	end
	self.sim.journal:markResync()
	self.flushRequested = true
end

-- War declared on a player's realm: a lone player gets the game paused, several get it slowed to
-- its slowest, so nobody loses land before they have read why.
function CampaignHost.warOnPlayer(self: CampaignHost, defender: string)
	local players = self.sessions:list()
	local targeted = false
	for _, session in players do
		if session.houseId and WarRules.realmOf(session.houseId) == defender then
			targeted = true
		end
	end
	if not targeted then
		return
	end
	if #players == 1 then
		self.sim:setPaused(true)
	else
		self.sim:setSpeed(1)
	end
	self.sim.interrupted = true
	self.flushRequested = true
end

-- Saving and loading (CampaignStorage), as methods of the host --------------------------------

-- The casts restate each signature for the host: the type checker cannot match the host's own type
-- against CampaignStorage.Host.
CampaignHost.handleGetSaveInfo = CampaignStorage.handleGetSaveInfo :: (self: any, userId: number) -> Result
CampaignHost.handleSave = CampaignStorage.handleSave :: (self: any, userId: number) -> Result
CampaignHost.handleOverwriteSave = CampaignStorage.handleOverwriteSave :: (self: any, userId: number) -> Result
CampaignHost.handleLoad = CampaignStorage.handleLoad :: (self: any, userId: number) -> Result
CampaignHost.saveTarget = CampaignStorage.saveTarget :: (self: any) -> SaveTarget?
CampaignHost.saveForHost = CampaignStorage.saveForHost :: (self: any, reason: string, target: SaveTarget?, confirmedRevision: number?) -> Result
CampaignHost.setSaveFailing = CampaignStorage.setSaveFailing :: (self: any, failing: boolean) -> ()
CampaignHost.writeOwedSaves = CampaignStorage.writeOwedSaves :: (self: any) -> ()
CampaignHost.saveUnsaved = CampaignStorage.saveUnsaved :: (self: any, reason: string) -> Result?
CampaignHost.shouldAutosave = CampaignStorage.shouldAutosave :: (self: any) -> boolean

-- Sessions ------------------------------------------------------------------------------------

function CampaignHost.isHouseClaimable(self: CampaignHost, houseId: string): (boolean, string?)
	local house = self.sim.state.houses[houseId]
	local definition = Content.houses[houseId]
	if not house or not definition then
		return false, "That house does not exist in this campaign."
	end
	if not definition.playable then
		return false, `{definition.name} cannot be played.`
	end
	if house.extinct then
		return false, `{definition.name} is extinct.`
	end
	return true, nil
end

function CampaignHost.playerJoined(self: CampaignHost, userId: number, name: string)
	self.sessions:join(userId, name)
	self.playerSeq[userId] = 0
	local reserved = self.sessions:reservedHouseFor(userId)
	if reserved then
		local claim = self.sessions:claimHouse(userId, reserved, function(houseId)
			return self:isHouseClaimable(houseId)
		end)
		if claim.ok then
			self.lastHouse[userId] = reserved
			self.diagnostics:info("Session", `{name} ({userId}) reclaimed reserved house '{reserved}'`)
		end
	end
	self.sim.journal:markSession()
	self.flushRequested = true
end

function CampaignHost.playerLeft(self: CampaignHost, userId: number)
	local session = self.sessions:session(userId)
	if not session then
		return
	end
	local houseId = session.houseId
	local departing: SaveTarget? = if self.sessions:isHost(userId) then { userId = userId, houseId = houseId or self.lastHouse[userId] } else nil
	self.sessions:leave(userId)
	self.playerSeq[userId] = nil
	self.rateLimiter:forget(`u:{userId}`)
	self.rateLimiter:forget(`p:{userId}`)
	self.rateLimiter:forget(`i:{userId}`)
	if houseId then
		SimContext.emitEvent(self.sim:context(), "PlayerLeft", "normal", nil, { houseId = houseId, playerName = session.name })
	end
	if self.sessions:claimedCount() == 0 and not self.sim.state.clock.paused then
		self.sim:setPaused(true)
		self.diagnostics:info("Clock", "paused automatically: no connected player leads a house")
	end
	self.sim.journal:markSession()
	self.flushRequested = true
	-- The host's progress goes into their slot as they leave. If it cannot be written now (a write
	-- is under way, or storage fails) it stays owed: autosave and shutdown try again.
	if departing then
		self.departedHost = departing
		self.reportedSaveFailure = nil -- the next host has not heard of it yet
		if (self.dirtySinceSave or self.saving) and self.repository and self.persistence.available then
			self.owedSaves[userId] = departing
			self:writeOwedSaves()
		end
	end
end

function CampaignHost.sessionView(self: CampaignHost, userId: number): { [string]: any }
	local hostUserId = self.sessions:hostUserId()
	local players = {}
	for _, session in self.sessions:list() do
		table.insert(players, {
			userId = session.userId,
			name = session.name,
			houseId = session.houseId,
			isHost = session.userId == hostUserId,
		})
	end
	local reserved = {}
	for _, houseId in Content.houseIds do
		if self.sessions:isReserved(houseId) then
			table.insert(reserved, houseId)
		end
	end
	return {
		userId = userId,
		houseId = self.sessions:houseOf(userId),
		isHost = hostUserId == userId,
		hostUserId = hostUserId,
		players = players,
		reservedHouseIds = reserved,
		environment = self.environment,
		saveFailing = self.saveFailing and hostUserId == userId,
		anyPlayerMayPause = self.config.Sessions.AnyPlayerMayPause,
		persistence = {
			available = self.persistence.available,
			backendName = self.persistence.backendName,
			persistent = self.persistence.persistent,
			reason = self.persistence.reason,
		},
	}
end

-- Entry point for the Sync remote: a rate-limited full snapshot. Returns nil (and logs) when the
-- user is unknown or rate limited; the client retries after a delay.
function CampaignHost.requestSync(self: CampaignHost, userId: number): { [string]: any }?
	if not self.sessions:session(userId) then
		return nil
	end
	if not self.rateLimiter:tryConsume(`u:{userId}`) then
		self.diagnostics:throttled(`syncratelimit:{userId}`, "warn", "Remote", `user {userId} is requesting snapshots too often`)
		return nil
	end
	return self:syncPayload(userId)
end

function CampaignHost.syncPayload(self: CampaignHost, userId: number): { [string]: any }
	local houseId = self.sessions:houseOf(userId)
	return {
		seq = self.playerSeq[userId] or 0,
		campaign = Snapshot.campaignFull(self.sim:context(), houseId),
		session = self:sessionView(userId),
	}
end

-- Request routing ----------------------------------------------------------------------------

local function payloadLimits(config: Config): PayloadSchema.Limits
	return {
		maxIdLength = config.Network.MaxIdLength,
		maxPayloadKeys = config.Network.MaxPayloadKeys,
		speedCount = #config.Clock.SecondsPerDay,
	}
end

function CampaignHost.handleSelectHouse(self: CampaignHost, userId: number, payload: any): Result
	local claim = self.sessions:claimHouse(userId, payload.houseId, function(houseId)
		return self:isHouseClaimable(houseId)
	end)
	if not claim.ok then
		return reject(claim.code, claim.message)
	end
	self.lastHouse[userId] = payload.houseId
	local session = self.sessions:session(userId) :: SessionRegistry.Session
	local houseName = Content.houses[payload.houseId].name
	self.diagnostics:info("Session", `{session.name} ({userId}) now leads {houseName}`)
	SimContext.emitEvent(self.sim:context(), "HouseClaimed", "normal", nil, { houseId = payload.houseId, playerName = session.name })
	self.sim.journal:markSession()
	return ok(`You now lead {houseName}.`, { houseId = payload.houseId })
end

-- Gives the player's house up and returns them to the lobby; the AI governs it from then on.
function CampaignHost.handleLeaveHouse(self: CampaignHost, userId: number): Result
	local houseId = self.sessions:houseOf(userId)
	if not houseId then
		return reject(Codes.NoHouse, "You do not lead a house.")
	end
	local session = self.sessions:session(userId) :: SessionRegistry.Session
	self.sessions:release(userId)
	SimContext.emitEvent(self.sim:context(), "HouseReleased", "normal", nil, { houseId = houseId, playerName = session.name })
	if self.sessions:claimedCount() == 0 then
		self.sim:setPaused(true)
	end
	self.sim.journal:markSession()
	return ok(`You no longer lead {Content.houses[houseId].name}.`)
end

-- Starts the campaign again from the bookmark. No save is touched: the new campaign has no claim on
-- any slot, so nothing is written over one until the host says so.
function CampaignHost.handleNewGame(self: CampaignHost, userId: number, payload: any): Result
	local refused = "Only the host may start a new game."
	if not self.sessions:isHost(userId) then
		return reject(Codes.NotAuthorized, refused)
	end
	if self.saving then
		return reject(Codes.SaveInProgress, "A save or load is already in progress.")
	end
	local others = #self.sessions:list() - 1
	-- Asked first when it would take others out of their game, or lose what no save holds.
	if (others > 0 or self.dirtySinceSave) and not payload.confirm then
		local who = if others == 0
			then ""
			else `{if others == 1 then "1 other player is" else `{others} other players are`} in this game and will be sent back to the map. `
		local asked = reject(Codes.ConfirmRequired, `{who}Progress since the last save is lost.`)
		asked.data = { others = others }
		return asked
	end
	-- Anyone else owed this campaign is paid before it goes. The host's own debt goes with it: their
	-- slot is not to be touched.
	self.owedSaves[userId] = nil
	self:writeOwedSaves()
	if next(self.owedSaves) then
		return reject(Codes.StorageUnavailable, "A departed player's progress could not be saved yet. Try again shortly.")
	end
	if not self.sessions:isHost(userId) then -- left while that was written
		return reject(Codes.NotAuthorized, refused)
	end

	self.newGames += 1
	local seed = if self.environment == "development" then self.seed else (math.floor(self.wallClock()) % 2147483647) + 1
	local state = freshState(self, seed, `{self.campaignId}-{self.newGames + 1}`)
	self.sessions:releaseAll()
	self:installState(state)
	self.dirtySinceSave = false
	self.slotRevisions = {}
	self.overwriteOffer = nil
	self.departedHost = nil
	self.lastHouse = {}
	self.reportedSaveFailure = nil
	self:setSaveFailing(false)
	SimContext.emitEvent(self.sim:context(), "NewGame", "high", nil, { date = CalendarDate.clone(state.clock.date) })
	self.sim.journal:markSession()
	self.diagnostics:info("Campaign", `new game started by user {userId}`)
	return ok(`A new game begins: {CalendarDate.format(state.clock.date)}.`)
end

function CampaignHost.handleSetPaused(self: CampaignHost, userId: number, payload: any): Result
	local isHost = self.sessions:isHost(userId)
	local leadsHouse = self.sessions:houseOf(userId) ~= nil
	if payload.paused then
		if not (isHost or (self.config.Sessions.AnyPlayerMayPause and leadsHouse)) then
			return reject(Codes.NotAuthorized, "Only the host may pause the campaign.")
		end
	else
		if not isHost then
			return reject(Codes.NotAuthorized, "Only the host may resume the campaign.")
		end
		if self.sessions:claimedCount() == 0 then
			return reject(Codes.CampaignNotRunning, "Choose a house before starting the clock.")
		end
	end
	self.sim:setPaused(payload.paused)
	return ok(if payload.paused then "Campaign paused." else "Campaign resumed.", { paused = payload.paused })
end

function CampaignHost.handleSetSpeed(self: CampaignHost, userId: number, payload: any): Result
	if not self.sessions:isHost(userId) then
		return reject(Codes.NotAuthorized, "Only the host may change the campaign speed.")
	end
	self.sim:setSpeed(payload.speed)
	return ok(`Speed set to {payload.speed}.`, { speed = payload.speed })
end

function CampaignHost.handleDebugAdvanceMonth(self: CampaignHost, userId: number): Result
	if self.environment ~= "development" then
		return reject(Codes.NotAuthorized, "Debug commands are disabled on live servers.")
	end
	if not self.sessions:isHost(userId) then
		return reject(Codes.NotAuthorized, "Only the host may use debug commands.")
	end
	if self.sessions:claimedCount() == 0 then
		return reject(Codes.CampaignNotRunning, "Choose a house first.")
	end
	local days = self.sim:advanceToNextMonth()
	self.dirtySinceSave = true
	return ok(`Advanced {days} days to {CalendarDate.format(self.sim.state.clock.date)}.`, { days = days })
end

function CampaignHost.dispatch(self: CampaignHost, userId: number, commandName: string, payload: any): Result
	if commandName == Commands.SelectHouse then
		return self:handleSelectHouse(userId, payload)
	elseif commandName == Commands.LeaveHouse then
		return self:handleLeaveHouse(userId)
	elseif commandName == Commands.NewGame then
		return self:handleNewGame(userId, payload)
	elseif commandName == Commands.SetPaused then
		return self:handleSetPaused(userId, payload)
	elseif commandName == Commands.SetSpeed then
		return self:handleSetSpeed(userId, payload)
	elseif commandName == Commands.GetSaveInfo then
		return self:handleGetSaveInfo(userId)
	elseif commandName == Commands.SaveCampaign then
		return self:handleSave(userId)
	elseif commandName == Commands.OverwriteSave then
		return self:handleOverwriteSave(userId)
	elseif commandName == Commands.LoadCampaign then
		return self:handleLoad(userId)
	elseif commandName == Commands.DebugAdvanceMonth then
		return self:handleDebugAdvanceMonth(userId)
	end

	-- Game command: the acting house comes from the session, never from the payload.
	local houseId = self.sessions:houseOf(userId)
	if not houseId then
		return reject(Codes.NoHouse, "Choose a house first.")
	end
	local result = self.sim:submit({ kind = "player", userId = userId, houseId = houseId }, commandName, payload)
	if result.ok then
		self.dirtySinceSave = true
	end
	return result
end

-- Entry point for every client request. Never throws.
function CampaignHost.handleRequest(self: CampaignHost, userId: number, commandName: any, payload: any): Result
	if type(commandName) ~= "string" or #commandName == 0 or #commandName > self.config.Network.MaxCommandNameLength then
		self.diagnostics:throttled(`badname:{userId}`, "warn", "Remote", `user {userId} sent an invalid command name`)
		return reject(Codes.InvalidPayload, "The request was malformed.")
	end
	if not self.sessions:session(userId) then
		return reject(Codes.NotAuthorized, "You are not connected to this campaign.")
	end
	if not self.rateLimiter:tryConsume(`u:{userId}`) then
		self.diagnostics:throttled(`ratelimit:{userId}`, "warn", "Remote", `user {userId} is rate limited ({commandName})`)
		return reject(Codes.RateLimited, "Too many requests. Slow down.")
	end

	local sessionSchema = SESSION_SCHEMAS[commandName]
	if sessionSchema then
		local valid, reason = PayloadSchema.validate(sessionSchema, payload, payloadLimits(self.config))
		if not valid then
			self.diagnostics:throttled(`payload:{userId}:{commandName}`, "warn", "Remote", `{commandName} from user {userId} rejected: {reason}`)
			return reject(Codes.InvalidPayload, "The request was malformed.")
		end
	elseif not CommandProcessor.isGameCommand(commandName) then
		self.diagnostics:throttled(`unknown:{userId}`, "warn", "Remote", `user {userId} sent unknown command '{string.sub(commandName, 1, 48)}'`)
		return reject(Codes.UnknownCommand, "Unknown action.")
	end

	local succeeded, result = pcall(self.dispatch, self, userId, commandName, payload)
	if not succeeded then
		self.diagnostics:error("Remote", `{commandName} from user {userId} crashed: {tostring(result)}`)
		return reject(Codes.InternalError, "The server failed to process the request. It has been logged.")
	end
	self.flushRequested = true
	return result :: Result
end

-- Simulation & replication -------------------------------------------------------------------

function CampaignHost.update(self: CampaignHost, elapsedSeconds: number)
	local days = self.sim:update(elapsedSeconds)
	if days > 0 then
		self.dirtySinceSave = true
	end
end

-- Builds the replication messages due now. Pass force = true to flush regardless of the interval.
function CampaignHost.collectReplication(self: CampaignHost, force: boolean?): { ReplicationMessage }
	local now = self.now()
	local due = force or self.flushRequested or (now - self.lastReplicationAt >= self.config.Network.ReplicationInterval)
	if not due or not self.sim.journal:hasChanges() then
		return {}
	end
	self.lastReplicationAt = now
	self.flushRequested = false

	local sim = self.sim:context()
	local changes = sim.journal:flush()
	local messages: { ReplicationMessage } = {}
	for _, session in self.sessions:list() do
		local payload: { [string]: any } = {}
		local hasContent = false
		if changes.resync then
			payload.resync = true
			hasContent = true
		else
			local campaign = Snapshot.campaignDelta(sim, changes, session.houseId)
			if campaign then
				payload.campaign = campaign
				hasContent = true
			end
		end
		local events = Snapshot.filterEvents(changes.events, session.houseId)
		if session.userId ~= self.sessions:hostUserId() then
			for index = #events, 1, -1 do
				if events[index].kind == "SaveFailed" then
					table.remove(events, index) -- saving is the host's business
				end
			end
		end
		if #events > 0 then
			payload.events = events
			hasContent = true
		end
		if changes.session or changes.resync then
			payload.session = self:sessionView(session.userId)
			hasContent = true
		end
		if hasContent then
			local seq = (self.playerSeq[session.userId] or 0) + 1
			self.playerSeq[session.userId] = seq
			payload.seq = seq
			table.insert(messages, { userId = session.userId, payload = payload })
		end
	end
	return messages
end

return CampaignHost
