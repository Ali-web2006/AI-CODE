--!strict
--[[
	CampaignStorage — saving and loading the running campaign: which slot may be written, the saves
	owed to departed hosts, and when the host is told that saving fails. A campaign writes only into
	slots it has a claim to (see writeSlot), through a CampaignRepository.

	CampaignHost adopts these functions as its own methods, so `self` is the host; Host names what
	they use of it.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CalendarDate = require(ReplicatedStorage.Shared.Util.CalendarDate)
local GameTypes = require(ReplicatedStorage.Shared.Types.GameTypes)
local TableUtil = require(ReplicatedStorage.Shared.Util.TableUtil)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)

local SimulationFolder = script.Parent.Parent.Simulation
local Diagnostics = require(SimulationFolder.Diagnostics)
local RateLimiter = require(SimulationFolder.RateLimiter)
local SimContext = require(SimulationFolder.SimContext)
local Simulation = require(SimulationFolder.Simulation)

local CampaignRepository = require(script.Parent.CampaignRepository)
local CampaignSerializer = require(script.Parent.CampaignSerializer)
local SessionRegistry = require(script.Parent.SessionRegistry)

local Codes = Protocol.ResultCodes

type Config = SimContext.Config
type Result = GameTypes.CommandResult

export type PersistenceStatus = {
	available: boolean,
	backendName: string,
	persistent: boolean,
	reason: string?,
}

-- A save slot and the house its player led, for the save's summary.
export type SaveTarget = { userId: number, houseId: string? }

export type Host = {
	config: Config,
	diagnostics: Diagnostics.Diagnostics,
	wallClock: () -> number,
	repository: CampaignRepository.CampaignRepository?,
	persistence: PersistenceStatus,
	sessions: SessionRegistry.SessionRegistry,
	rateLimiter: RateLimiter.RateLimiter,
	sim: Simulation.Simulation,
	flushRequested: boolean,
	saving: boolean,
	dirtySinceSave: boolean,
	slotRevisions: { [number]: number }, -- slots this campaign may write, at these revisions
	overwriteOffer: { userId: number, revision: number }?, -- awaiting the host's confirmation
	departedHost: SaveTarget?, -- where to save once nobody is connected
	owedSaves: { [number]: SaveTarget }, -- departed hosts whose slot is still behind
	saveFailing: boolean, -- the last unasked save failed; shown to the host
	reportedSaveFailure: string?, -- so a repeating autosave failure is announced once
	lastHouse: { [number]: string }, -- the house each user last led
	installState: (self: Host, state: GameTypes.CampaignState) -> (),
	isHouseClaimable: (self: Host, houseId: string) -> (boolean, string?),
	saveTarget: (self: Host) -> SaveTarget?,
	saveForHost: (self: Host, reason: string, target: SaveTarget?, confirmedRevision: number?) -> Result,
	setSaveFailing: (self: Host, failing: boolean) -> (),
	writeOwedSaves: (self: Host) -> (),
	shouldAutosave: (self: Host) -> boolean,
}

local CampaignStorage = {}

local function ok(message: string, data: { [string]: any }?): Result
	return { ok = true, code = Codes.Ok, message = message, data = data }
end

local function reject(code: string, message: string): Result
	return { ok = false, code = code, message = message }
end

local function persistenceGuard(self: Host, userId: number, requireHost: boolean, skipCooldown: boolean?): Result?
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

function CampaignStorage.handleGetSaveInfo(self: Host, userId: number): Result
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
function CampaignStorage.saveTarget(self: Host): SaveTarget?
	local userId = self.sessions:hostUserId()
	if userId then
		-- A host saving from the map table keeps the lord they last led.
		return { userId = userId, houseId = self.sessions:houseOf(userId) or self.lastHouse[userId] }
	end
	return self.departedHost
end

--[[
	Writes the campaign into a slot. A campaign may write only where it has a claim: a slot it
	loaded or saved before (at the revision it last saw there), an empty slot, or the revision the
	host agreed to replace. Anything else is refused, so a save is never lost without asking.
	May yield.
]]
local function writeSlot(self: Host, target: SaveTarget, confirmedRevision: number?): Result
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
function CampaignStorage.saveForHost(self: Host, reason: string, target: SaveTarget?, confirmedRevision: number?): Result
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

function CampaignStorage.setSaveFailing(self: Host, failing: boolean)
	if self.saveFailing ~= failing then
		self.saveFailing = failing
		self.sim.journal:markSession()
		self.flushRequested = true
	end
end

-- Writes the slots of departed hosts that are still behind: each once, including any that fall
-- due while another is being written.
function CampaignStorage.writeOwedSaves(self: Host)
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
function CampaignStorage.saveUnsaved(self: Host, reason: string): Result?
	self:writeOwedSaves()
	local result = if self:shouldAutosave() then self:saveForHost(reason) else nil
	self:writeOwedSaves() -- a host may have left while that was written
	return result
end

function CampaignStorage.handleSave(self: Host, userId: number): Result
	local blocked = persistenceGuard(self, userId, true)
	if blocked then
		return blocked
	end
	return self:saveForHost("manual")
end

-- The host's "yes" to the OverwriteRequired answer of a save. It skips the storage cooldown,
-- which that save has just been through.
function CampaignStorage.handleOverwriteSave(self: Host, userId: number): Result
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

function CampaignStorage.handleLoad(self: Host, userId: number): Result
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
	self.lastHouse = {}
	if hostHouseId then
		self.lastHouse[userId] = hostHouseId
	end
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

function CampaignStorage.shouldAutosave(self: Host): boolean
	return self.dirtySinceSave
		and not self.saving
		and self.repository ~= nil
		and self.persistence.available
		and self:saveTarget() ~= nil
end

return CampaignStorage
