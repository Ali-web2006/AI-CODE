--!strict
--[[
	CampaignHost — the application layer between Roblox adapters and the simulation.

	Responsibilities:
	  * owns the running Simulation and the SessionRegistry
	  * routes every client request: type checks -> rate limit -> session authorization ->
	    session command or CommandProcessor (game commands)
	  * enforces the clock permission policy (GameConfig.Sessions)
	  * save / load / autosave through a CampaignRepository, writing only into slots the running
	    campaign has a claim to (see writeSlot)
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
local TableUtil = require(ReplicatedStorage.Shared.Util.TableUtil)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)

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
local CampaignSerializer = require(script.Parent.CampaignSerializer)
local SessionRegistry = require(script.Parent.SessionRegistry)

local Codes = Protocol.ResultCodes
local Commands = Protocol.Commands

type Config = SimContext.Config
type Result = GameTypes.CommandResult

export type PersistenceStatus = {
	available: boolean,
	backendName: string,
	persistent: boolean,
	reason: string?,
}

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
	[Commands.SetSpeed] = { speed = "speed" },
	[Commands.SetPaused] = { paused = "boolean" },
	[Commands.GetSaveInfo] = {},
	[Commands.SaveCampaign] = {},
	[Commands.OverwriteSave] = {},
	[Commands.LoadCampaign] = {},
	[Commands.DebugAdvanceMonth] = {},
}

-- A save slot and the house its player led, for the save's summary.
type SaveTarget = { userId: number, houseId: string? }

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

	local state = CampaignState.createFromBookmark(bookmark, {
		seed = options.seed,
		campaignId = options.campaignId,
		schemaVersion = config.SchemaVersion,
		clockConfig = config.Clock,
		aiConfig = config.AI,
		militaryConfig = config.Military,
	})
	local violations = StateInvariants.check(state, config)
	if #violations > 0 then
		for _, violation in violations do
			options.diagnostics:error("Campaign", violation)
		end
		error("[IronThrone][Campaign] the initial campaign state is inconsistent; see the log above.")
	end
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
	self.sim.journal:markResync()
	self.flushRequested = true
end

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
	local departing = if self.sessions:isHost(userId) then { userId = userId, houseId = houseId } else nil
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

local function persistenceGuard(self: CampaignHost, userId: number, requireHost: boolean, skipCooldown: boolean?): Result?
	if not self.repository or not self.persistence.available then
		return reject(Codes.StorageUnavailable, `Saving is unavailable: {self.persistence.reason or "no storage backend"}.`)
	end
	if requireHost and not self.sessions:isHost(userId) then
		return reject(Codes.NotAuthorized, "Only the host may save or load the campaign.")
	end
	if self.saving then
		return reject(Codes.SaveInProgress, "A save or load is already in progress.")
	end
	if skipCooldown then
		return nil
	end
	local ready, remaining = self.rateLimiter:tryCooldown(`p:{userId}`, self.config.Network.PersistenceCooldownSeconds)
	if not ready then
		return reject(Codes.RateLimited, `Please wait {math.ceil(remaining)} s before using storage again.`)
	end
	return nil
end

function CampaignHost.handleGetSaveInfo(self: CampaignHost, userId: number): Result
	if not self.repository or not self.persistence.available then
		return reject(Codes.StorageUnavailable, `Saving is unavailable: {self.persistence.reason or "no storage backend"}.`)
	end
	local ready, remaining = self.rateLimiter:tryCooldown(`i:{userId}`, self.config.Network.SaveInfoCooldownSeconds)
	if not ready then
		return reject(Codes.RateLimited, `Please wait {math.ceil(remaining)} s before checking the save again.`)
	end
	local repository = self.repository :: CampaignRepository.CampaignRepository
	local read = repository:read(userId)
	if not read.ok then
		return reject(read.code, read.message)
	end
	local record = read.record
	if not record then
		return ok("No saved campaign.", { exists = false, claimed = false })
	end
	return ok("", {
		exists = true,
		claimed = self.slotRevisions[userId] ~= nil, -- the running campaign writes to this save
		summary = record.summary,
		savedAt = record.savedAt,
		revision = record.revision,
		schemaVersion = record.schemaVersion,
	})
end

-- The slot the campaign is saved to: the host's, or the last host's once nobody is connected.
function CampaignHost.saveTarget(self: CampaignHost): SaveTarget?
	local userId = self.sessions:hostUserId()
	if userId then
		return { userId = userId, houseId = self.sessions:houseOf(userId) }
	end
	return self.departedHost
end

--[[
	Writes the campaign into a slot. A campaign may write only where it has a claim: a slot it
	loaded or saved before (at the revision it last saw there), an empty slot, or the revision the
	host agreed to replace. Anything else is refused, so a save is never lost without asking.
	May yield.
]]
local function writeSlot(self: CampaignHost, target: SaveTarget, confirmedRevision: number?): Result
	local repository = self.repository :: CampaignRepository.CampaignRepository
	local expected = self.slotRevisions[target.userId]
	if expected == nil then
		local read = repository:read(target.userId)
		-- InvalidSave: something is stored there that is not a save; replacing it needs consent too.
		if not read.ok and read.code ~= Codes.InvalidSave then
			return reject(read.code, read.message)
		end
		local record = read.record
		if read.ok and not record then
			expected = 0
		else
			local found = if record and type(record.revision) == "number" then record.revision else read.revision or 0
			if confirmedRevision ~= found then
				local date = record and record.summary and record.summary.date
				local from = if date and CalendarDate.isValid(date) then ` from {CalendarDate.format(date)}` else ""
				local asked = reject(Codes.OverwriteRequired, `You already have a saved campaign{from}. Replacing it cannot be undone.`)
				asked.data = { revision = found }
				return asked
			end
			expected = found
		end
	end
	-- The claim, or the host's consent, holds even if this write fails.
	self.slotRevisions[target.userId] = expected :: number
	-- Serialize synchronously so the snapshot is consistent even though the write may yield.
	local record = CampaignSerializer.serialize(self.sim.state, self.wallClock(), target.houseId)
	-- Clean as of this snapshot: changes made while the write yields mark it dirty again. A departed
	-- host's slot says nothing about the present host's, which stays unsaved.
	local current = self:saveTarget()
	if current and current.userId == target.userId then
		self.dirtySinceSave = false
	end
	local write = repository:write(target.userId, record, expected :: number)
	if not write.ok then
		self.dirtySinceSave = true
		if write.code == Codes.SaveConflict then
			self.slotRevisions[target.userId] = nil -- the next save asks before replacing
		end
		return reject(write.code, write.message)
	end
	self.slotRevisions[target.userId] = write.revision :: number
	return ok(`Campaign saved ({self.persistence.backendName}).`, { revision = write.revision, date = record.summary.date })
end

-- Saves the campaign. Used by the Save commands, autosave, the host leaving and shutdown.
function CampaignHost.saveForHost(self: CampaignHost, reason: string, target: SaveTarget?, confirmedRevision: number?): Result
	local slot = target or self:saveTarget()
	if not slot then
		return reject(Codes.CampaignNotRunning, "No host is connected.")
	end
	if not self.repository or not self.persistence.available then
		return reject(Codes.StorageUnavailable, "No storage backend.")
	end
	-- This write takes over what the slot is owed; a host leaving during it records a new debt.
	local owed = self.owedSaves[slot.userId]
	self.owedSaves[slot.userId] = nil
	self.saving = true
	local writeOk, written = pcall(writeSlot, self, slot, confirmedRevision)
	self.saving = false
	local result: Result
	if writeOk then
		result = written :: Result
	else
		self.dirtySinceSave = true
		self.diagnostics:error("Persistence", `{reason} save crashed: {tostring(written)}`)
		result = reject(Codes.InternalError, "The save failed unexpectedly.")
	end

	-- Only a save the host asked for can be confirmed, and only for what they were asked about.
	if reason == "manual" then
		self.overwriteOffer = if result.code == Codes.OverwriteRequired
			then { userId = slot.userId, revision = (result.data :: { [string]: any }).revision }
			else nil
	end

	-- Storage trouble passes, so the slot is still owed. Other refusals would only repeat, or need
	-- a consent the departed player cannot give.
	if result.code == Codes.StorageUnavailable then
		self.owedSaves[slot.userId] = self.owedSaves[slot.userId] or owed
	end
	local present = self:saveTarget()
	local isPresent = present ~= nil and present.userId == slot.userId

	if result.ok then
		local data = result.data :: { [string]: any }
		self.reportedSaveFailure = nil
		self:setSaveFailing(false)
		self.diagnostics:info("Persistence", `{reason} save written (revision {data.revision}) at {CalendarDate.format(data.date)}`)
		SimContext.emitEvent(self.sim:context(), "CampaignSaved", "low", nil, {
			date = CalendarDate.clone(data.date),
			revision = data.revision,
			backend = self.persistence.backendName,
		})
	else
		self.diagnostics:warn("Persistence", `{reason} save failed ({result.code}): {result.message}`)
		-- Someone who pressed Save sees the result. Other failures to save the running campaign
		-- are marked, and announced once per kind.
		if reason ~= "manual" and isPresent then
			self:setSaveFailing(true)
			if self.reportedSaveFailure ~= result.code then
				self.reportedSaveFailure = result.code
				SimContext.emitEvent(self.sim:context(), "SaveFailed", "high", nil, { code = result.code, message = result.message })
				self.flushRequested = true
			end
		end
	end
	return result
end

function CampaignHost.setSaveFailing(self: CampaignHost, failing: boolean)
	if self.saveFailing ~= failing then
		self.saveFailing = failing
		self.sim.journal:markSession()
		self.flushRequested = true
	end
end

-- Writes the slots of departed hosts that are still behind: each once, including any that fall
-- due while another is being written.
function CampaignHost.writeOwedSaves(self: CampaignHost)
	local tried: { [number]: boolean } = {}
	local found = true
	while found and not self.saving do
		found = false
		for _, userId in TableUtil.sortedKeys(self.owedSaves) do
			if not tried[userId] then
				tried[userId] = true
				found = true
				self:saveForHost("leave", self.owedSaves[userId])
				break
			end
		end
	end
end

-- What the autosave loop and shutdown do. Returns the present host's save result, if one was due.
function CampaignHost.saveUnsaved(self: CampaignHost, reason: string): Result?
	self:writeOwedSaves()
	local result = if self:shouldAutosave() then self:saveForHost(reason) else nil
	self:writeOwedSaves() -- a host may have left while that was written
	return result
end

function CampaignHost.handleSave(self: CampaignHost, userId: number): Result
	local blocked = persistenceGuard(self, userId, true)
	if blocked then
		return blocked
	end
	return self:saveForHost("manual")
end

-- The host's "yes" to the OverwriteRequired answer of a save. It skips the storage cooldown,
-- which that save has just been through.
function CampaignHost.handleOverwriteSave(self: CampaignHost, userId: number): Result
	local blocked = persistenceGuard(self, userId, true, true)
	if blocked then
		return blocked
	end
	local offer = self.overwriteOffer
	if not offer or offer.userId ~= userId then
		return reject(Codes.InvalidTarget, "There is nothing to replace. Press Save first.")
	end
	self.overwriteOffer = nil
	return self:saveForHost("manual", nil, offer.revision)
end

function CampaignHost.handleLoad(self: CampaignHost, userId: number): Result
	local blocked = persistenceGuard(self, userId, true)
	if blocked then
		return blocked
	end
	-- The loader asks for what is stored, so their own slot is not written first. Anyone else
	-- still owed this campaign is paid before it is replaced.
	self.owedSaves[userId] = nil
	self:writeOwedSaves()
	if next(self.owedSaves) then
		return reject(Codes.StorageUnavailable, "A departed player's progress could not be saved yet. Try loading again shortly.")
	end
	local repository = self.repository :: CampaignRepository.CampaignRepository
	self.saving = true
	local readOk, readResult = pcall(function()
		return repository:read(userId)
	end)
	self.saving = false
	if not readOk then
		self.diagnostics:error("Persistence", `load crashed: {tostring(readResult)}`)
		return reject(Codes.InternalError, "The load failed unexpectedly.")
	end
	local read = readResult :: CampaignRepository.ReadResult
	if not self.sessions:isHost(userId) then
		return reject(Codes.NotAuthorized, "Only the host may save or load the campaign.")
	end
	if not read.ok then
		return reject(read.code, read.message)
	end
	if not read.record then
		return reject(Codes.NoSave, "You have no saved campaign.")
	end
	local result = CampaignSerializer.deserialize(read.record, self.config)
	for _, warning in result.warnings do
		self.diagnostics:warn("Persistence", warning)
	end
	if not result.ok or not result.state then
		for _, problem in result.errors do
			self.diagnostics:error("Persistence", `load rejected: {problem}`)
		end
		-- The live campaign is untouched.
		return reject(Codes.InvalidSave, `The save could not be loaded: {result.errors[1] or "unknown error"}.`)
	end

	local state = result.state :: GameTypes.CampaignState
	self:installState(state)
	self.dirtySinceSave = false
	-- The campaign is now this save: it may replace it, and has no claim on any other slot.
	self.slotRevisions = { [userId] = if type(read.record.revision) == "number" then read.record.revision else 0 }
	self.overwriteOffer = nil
	self.reportedSaveFailure = nil
	self:setSaveFailing(false)

	-- Restore the host to the house they led when saving, if nobody else holds it.
	local summary = read.record.summary
	local hostHouseId = summary and summary.hostHouseId
	if hostHouseId and self.sessions:houseOf(userId) ~= hostHouseId then
		self.sessions:release(userId)
		self.sessions:claimHouse(userId, hostHouseId, function(houseId)
			return self:isHouseClaimable(houseId)
		end)
	end
	self.sim.journal:markSession()
	SimContext.emitEvent(self.sim:context(), "CampaignLoaded", "high", nil, {
		date = CalendarDate.clone(state.clock.date),
		revision = read.record.revision,
	})
	self.diagnostics:info("Persistence", `campaign loaded at {CalendarDate.format(state.clock.date)} (revision {tostring(read.record.revision)})`)
	return ok(`Campaign loaded: {CalendarDate.format(state.clock.date)}.`, { date = state.clock.date })
end

function CampaignHost.dispatch(self: CampaignHost, userId: number, commandName: string, payload: any): Result
	if commandName == Commands.SelectHouse then
		return self:handleSelectHouse(userId, payload)
	elseif commandName == Commands.LeaveHouse then
		return self:handleLeaveHouse(userId)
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

function CampaignHost.shouldAutosave(self: CampaignHost): boolean
	return self.dirtySinceSave
		and not self.saving
		and self.repository ~= nil
		and self.persistence.available
		and self:saveTarget() ~= nil
end

return CampaignHost
