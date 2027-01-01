--!strict
--[[
	UIController — builds the interface and owns presentation state.

	Screen structure:
	  Backdrop  ScreenGui (no insets)       solid backdrop behind everything
	  Main      ScreenGui (core-UI insets)  lobby or game screen, scaled by one UIScale
	  Overlay   ScreenGui (no insets)       tooltips, scaled by the same factor

	Responsive layout: the whole interface is designed at 1280x720 virtual pixels and scaled to the
	viewport (clamped). When the virtual width is narrow (phones, small windows) the compact layout
	narrows the side panel and the navigation rail.

	Presentation state kept here: selected province, selected army, a pending move order, active
	tab, panel visibility. Game state is read from the ReplicaStore and changed only by server
	commands.

	Army orders: the army panel's Move button starts move mode for one of the player's armies.
	While it is on, a click on land (or a holding icon) sends MoveArmy to that province instead of
	selecting it, a click on another army's token sends it where that army stands, and a
	right-click, Esc (or the Roblox menu opening, which Esc also does) or a click on the army's
	own token cancels. Move mode lives only while the Military tab shows it: switching to another
	tab, selecting a province from a panel or hiding the panel cancels it too. Outside move mode a
	right-click on land marches the selected army there, if it is the player's, and so does a
	right-click on another army's token: to the province that army stands in, as a click on it
	in move mode would (never to the land drawn under the raised banner). A left click on the map
	selects the province (or clears it, on the sea) and lets go of the army, so no army stays
	selected out of sight. Selecting provinces from the panels keeps the army selected.

	A full snapshot (a campaign load, or a resync after a missed delta) lets go of the selected
	army and any pending order: a loaded campaign reuses army ids for different armies.
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Content = require(ReplicatedStorage.Shared.Data.Content)
local EventText = require(ReplicatedStorage.Shared.Text.EventText)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local MovementRules = require(ReplicatedStorage.Shared.Rules.MovementRules)
local WarRules = require(ReplicatedStorage.Shared.Rules.WarRules)
local ActionController = require(script.Parent.ActionController)
local MapController = require(script.Parent.MapController)
local NetClient = require(script.Parent.NetClient)
local StateController = require(script.Parent.StateController)
local UIFolder = script.Parent.Parent.UI
local ArmyInfo = require(UIFolder.ArmyInfo)
local ArmyPanel = require(UIFolder.ArmyPanel)
local CharacterFigure = require(UIFolder.CharacterFigure)
local CampaignMenu = require(UIFolder.CampaignMenu)
local CharacterPage = require(UIFolder.CharacterPage)
local ChroniclePanel = require(UIFolder.ChroniclePanel)
local DiplomacyPanel = require(UIFolder.DiplomacyPanel)
local WarNotice = require(UIFolder.WarNotice)
local MarchBar = require(UIFolder.MarchBar)
local LobbyScreen = require(UIFolder.LobbyScreen)
local Notifications = require(UIFolder.Notifications)
local ProvincePanel = require(UIFolder.ProvincePanel)
local RealmPanel = require(UIFolder.RealmPanel)
local SceneViewer = require(UIFolder.SceneViewer)
local Theme = require(UIFolder.Theme)
local Tooltip = require(UIFolder.Tooltip)
local TopBar = require(UIFolder.TopBar)
local UI = require(UIFolder.UIComponents)
local UIContext = require(UIFolder.UIContext)

local Colors = Theme.Colors
local Layout = Theme.Layout

local UIController = {}

local store = StateController.store
local scale = 1
local compact = false
local phone = false
local screen = Vector2.new(1280, 720) -- virtual px
local inGame = false -- the game screen is up (else the home screen)
local selectedProvinceId: string? = nil
local selectedArmyId: string? = nil
local pendingMoveArmyId: string? = nil -- move mode: this army marches to the next province clicked
local activeTab: UIContext.Tab = "map"
local panelHidden = false

-- Where a click sends an army: the point clicked, or the province's castle for its icon.
local function destinationAt(provinceId: string, point: Vector2?): (number, number)
	local x, y = MovementRules.castle(provinceId)
	if point and MovementRules.onLand(point.X, point.Y) and (point.X - x) ^ 2 + (point.Y - y) ^ 2 > 14 ^ 2 then
		return point.X, point.Y
	end
	return x, y
end

local function scaledRoot(screenGui: ScreenGui, name: string): (Frame, UIScale)
	local root = UI.create("Frame", {
		Name = name,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = screenGui,
	})
	local uiScale = UI.create("UIScale", { Scale = 1, Parent = root })
	return root, uiScale
end

local function hideDefaultCoreGui()
	for _, coreType in { Enum.CoreGuiType.PlayerList, Enum.CoreGuiType.Backpack, Enum.CoreGuiType.Health, Enum.CoreGuiType.EmotesMenu } do
		pcall(function()
			StarterGui:SetCoreGuiEnabled(coreType, false)
		end)
	end
end

function UIController.start()
	CharacterFigure.requestAvatar = NetClient.requestAvatar
	CharacterFigure.preload()
	hideDefaultCoreGui()
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")

	local backdropGui = UI.create("ScreenGui", {
		Name = "IronThroneBackdrop",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 0,
		Parent = playerGui,
	})
	UI.create("Frame", { BackgroundColor3 = Colors.Backdrop, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), Parent = backdropGui })

	local mainGui = UI.create("ScreenGui", {
		Name = "IronThroneMain",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
		DisplayOrder = 1,
		Parent = playerGui,
	})
	local overlayGui = UI.create("ScreenGui", {
		Name = "IronThroneOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 10,
		Parent = playerGui,
	})

	local sceneViewer = SceneViewer.mount(playerGui, { backdropGui :: ScreenGui, mainGui :: ScreenGui, overlayGui :: ScreenGui })
	local mainRoot, mainScale = scaledRoot(mainGui, "Root")
	local overlayRoot, overlayScale = scaledRoot(overlayGui, "Root")
	Tooltip.mount(overlayRoot, Theme)

	-- Context shared with every screen --------------------------------------------------------
	local notifications: Notifications.Notifications
	local selectProvince: (string?, boolean?) -> ()
	local selectArmy: (string?, boolean?) -> ()
	local beginMoveOrder: (string) -> ()
	local cancelMoveOrder: (boolean) -> ()
	local order: (string, string, { [string]: any }) -> ()
	local marchNow: (string, number, number) -> ()
	local marchBar: MarchBar.MarchBar
	local showTab: (UIContext.Tab) -> ()
	local focusHouse: (string) -> ()
	local characterPage: CharacterPage.CharacterPage

	local ctx: UIContext.Context = {
		store = store,
		run = function(commandName, payload, key, onDone)
			ActionController.run(commandName, payload, key, onDone)
		end,
		isBusy = ActionController.isBusy,
		selectProvince = function(provinceId: string?, focus: boolean?)
			selectProvince(provinceId, focus)
		end,
		selectedProvince = function()
			return selectedProvinceId
		end,
		selectArmy = function(armyId: string?, focus: boolean?)
			selectArmy(armyId, focus)
		end,
		selectedArmy = function()
			return selectedArmyId
		end,
		beginMoveOrder = function(armyId: string)
			beginMoveOrder(armyId)
		end,
		cancelMoveOrder = function()
			cancelMoveOrder(true)
		end,
		pendingMoveOrder = function()
			return pendingMoveArmyId
		end,
		showTab = function(tab: UIContext.Tab)
			panelHidden = false
			showTab(tab)
		end,
		focusHouse = function(houseId: string)
			focusHouse(houseId)
		end,
		showCharacter = function(characterId: string)
			characterPage.open(characterId)
		end,
		view3D = sceneViewer.opener,
		notify = function(text, tone)
			notifications.toast(text, tone)
		end,
		isCompact = function()
			return compact
		end,
		isPhone = function()
			return phone
		end,
		screenSize = function()
			return screen
		end,
	}

	-- The province holding the house seat (e.g. Winterfell for House Stark), else the first one.
	local function seatProvince(houseId: string): string?
		local house = store:house(houseId)
		if not house then
			return nil
		end
		local seatName = Content.houses[houseId].seatName
		for _, provinceId in house.provinceIds do
			if Content.provinces[provinceId].holding.name == seatName then
				return provinceId
			end
		end
		return house.provinceIds[1]
	end

	-- Home screen ------------------------------------------------------------------------------
	local lobby = LobbyScreen.mount(mainRoot, ctx, {
		picked = function(houseId: string?)
			if inGame then
				return
			end
			MapController.highlight(houseId)
			local seat = if houseId then seatProvince(houseId) else nil
			MapController.select(seat)
			if seat then
				MapController.focusStart(seat)
			end
		end,
		layout = function(left, top, right, bottom)
			if not inGame then
				MapController.setInsets(left, top, right, bottom)
			end
		end,
	})

	-- Game screen ------------------------------------------------------------------------------
	local gameScreen = UI.create("Frame", { Name = "Game", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Visible = false, Parent = mainRoot })
	local campaignMenu: CampaignMenu.CampaignMenu
	local topBar = TopBar.mount(gameScreen, ctx, function(anchor)
		campaignMenu.toggle(anchor)
	end)

	local bodyArea = UI.create("Frame", {
		Name = "Body",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, Layout.TopBarHeight),
		Size = UDim2.new(1, 0, 1, -Layout.TopBarHeight),
		ZIndex = 1,
		Parent = gameScreen,
	})
	-- Explicit z-order: the map (which may draw rotated route segments that Roblox does not clip)
	-- sits below the navigation rail and the side panel; the top bar sits above the body.
	local nav = UI.create("Frame", { Name = "Nav", BackgroundColor3 = Colors.Chrome, BorderSizePixel = 0, ZIndex = 3, Parent = bodyArea })
	UI.padding(nav, 8, 6)
	UI.list(nav, "vertical", 6, Enum.HorizontalAlignment.Center)
	local mapArea = UI.create("Frame", { Name = "MapArea", BackgroundTransparency = 1, ZIndex = 1, Parent = bodyArea })
	local panelArea = UI.create("Frame", {
		Name = "Panel",
		BackgroundColor3 = Colors.Parchment,
		BorderSizePixel = 0,
		ZIndex = 3,
		Parent = bodyArea,
	})
	UI.create("Frame", { Name = "Edge", BackgroundColor3 = Colors.Gold, BorderSizePixel = 0, Size = UDim2.new(0, 2, 1, 0), Parent = panelArea })
	local panelContent = UI.create("Frame", { BackgroundTransparency = 1, Position = UDim2.fromOffset(14, 12), Size = UDim2.new(1, -24, 1, -20), Parent = panelArea })

	notifications = Notifications.mount(mainRoot) -- seen on the home screen too
	campaignMenu = CampaignMenu.mount(mainRoot, ctx, function()
		return scale
	end)

	characterPage = CharacterPage.mount(mainRoot, ctx)

	MapController.mount(mapArea, {
		store = store,
		getScale = function()
			return scale
		end,
		isBlocked = function()
			return characterPage.isOpen() or lobby.coversMap() or sceneViewer.isOpen()
		end,
		onSelect = function(provinceId, point)
			if not inGame then
				lobby.pickProvince(provinceId)
				return
			end
			local armyId = pendingMoveArmyId
			if armyId then
				-- Move mode: the click picks the destination, and the bar shows the ways there.
				if provinceId then
					local x, y = destinationAt(provinceId, point)
					marchBar.show(armyId, x, y)
				else
					notifications.toast("Armies go to places on land: click the land, or press Esc to cancel.", "info")
				end
				return
			end
			selectProvince(provinceId, false)
			-- A plain click on the map also lets go of the selected army (right-clicks would
			-- otherwise keep ordering it while its panel is hidden).
			if selectedArmyId then
				selectArmy(nil, false)
			end
		end,
		onSelectArmy = function(armyId)
			if not inGame then
				return
			end
			local pending = pendingMoveArmyId
			if pending then
				if armyId == pending then
					cancelMoveOrder(true)
				else
					-- To where the other army is now.
					local spot = MapController.armyPoint(armyId)
					if spot then
						marchBar.show(pending, spot.X, spot.Y)
					end
				end
				return
			end
			selectArmy(armyId, false)
		end,
		onCommand = function(provinceId, point)
			if not inGame then
				return
			end
			if pendingMoveArmyId then
				cancelMoveOrder(true)
				return
			end
			local army = if selectedArmyId then store:army(selectedArmyId) else nil
			if army and army.houseId == store:myHouseId() then
				local x, y = destinationAt(provinceId, point)
				marchNow(army.id :: string, x, y)
			end
		end,
		onCommandArmy = function(armyId)
			if not inGame then
				return
			end
			if pendingMoveArmyId then
				cancelMoveOrder(true)
				return
			end
			-- The same target as a click on that token in move mode: where the army stands.
			local army = if selectedArmyId then store:army(selectedArmyId) else nil
			local spot = MapController.armyPoint(armyId)
			if army and spot and armyId ~= selectedArmyId and army.houseId == store:myHouseId() then
				marchNow(army.id :: string, spot.X, spot.Y)
			end
		end,
	})

	marchBar = MarchBar.mount(mapArea, {
		store = store,
		armyPoint = MapController.armyPoint,
		preview = MapController.preview,
		order = function(command: string, payload: { [string]: any })
			-- The cast only tells the type checker what the forward declaration already says.
			(order :: (string, string, { [string]: any }) -> ())(payload.armyId, command, payload)
		end,
		cancel = function()
			cancelMoveOrder(true)
			marchBar.hide()
		end,
	})

	local provincePanel = ProvincePanel.mount(panelContent, ctx)
	local realmPanel = RealmPanel.mount(panelContent, ctx)
	local armyPanel = ArmyPanel.mount(panelContent, ctx)
	local diplomacyPanel, focusDiplomacy = DiplomacyPanel.mount(panelContent, ctx)
	local chroniclePanel = ChroniclePanel.mount(panelContent, ctx)
	local warNotice = WarNotice.mount(gameScreen, ctx)
	local panels: { [UIContext.Tab]: UIContext.Panel } = {
		map = provincePanel,
		realm = realmPanel,
		military = armyPanel,
		diplomacy = diplomacyPanel,
		chronicle = chroniclePanel,
	}

	-- Navigation -------------------------------------------------------------------------------
	local tabButtons: { [string]: TextButton } = {}
	local tabs: { { id: UIContext.Tab, label: string, tip: string } } = {
		{ id = "map", label = "Map", tip = "The map and the selected province." },
		{ id = "realm", label = "Realm", tip = "Your ruler, family, finances and holdings." },
		{ id = "military", label = "Military", tip = "Your armies, levies, garrisons and ships." },
		{ id = "diplomacy", label = "Diplomacy", tip = "Relations with every other house." },
		{ id = "chronicle", label = "Chronicle", tip = "Everything that has happened." },
	}
	for index, tab in tabs do
		local button = UI.button({
			text = tab.label,
			variant = "chrome",
			size = UDim2.new(1, 0, 0, 40),
			textSize = Theme.TextSize.Small,
			order = index,
			parent = nav,
			onActivated = function()
				panelHidden = false
				showTab(tab.id)
			end,
		})
		Tooltip.setText(button, tab.tip)
		tabButtons[tab.id] = button
	end
	local hideButton = UI.button({
		text = "Hide panel",
		variant = "chrome",
		size = UDim2.new(1, 0, 0, 34),
		textSize = 12,
		order = 99,
		parent = nav,
	})

	local function applyLayout()
		local navWidth = if compact then 72 else Layout.NavWidth
		local panelWidth = if panelHidden then 0 elseif compact then Layout.CompactPanelWidth else Layout.PanelWidth
		nav.Size = UDim2.new(0, navWidth, 1, 0)
		mapArea.Position = UDim2.fromOffset(navWidth, 0)
		mapArea.Size = UDim2.new(1, -(navWidth + panelWidth), 1, 0)
		panelArea.Visible = not panelHidden
		panelArea.Position = UDim2.new(1, -panelWidth, 0, 0)
		panelArea.Size = UDim2.new(0, panelWidth, 1, 0)
		hideButton.Text = if panelHidden then "Show panel" else "Hide panel"
	end

	hideButton.Activated:Connect(function()
		panelHidden = not panelHidden
		if panelHidden then
			-- Its only on-screen hint is in the panel: no hidden move mode.
			cancelMoveOrder(true)
		end
		applyLayout()
	end)

	showTab = function(tab)
		activeTab = tab
		if tab ~= "military" then
			-- Move mode is shown only in the Military tab; a map click elsewhere must not march.
			cancelMoveOrder(true)
		end
		for id, button in tabButtons do
			UI.setSelected(button, id == tab)
		end
		for id, panel in panels do
			panel.setVisible(id == tab and not panelHidden)
		end
		applyLayout()
	end

	selectProvince = function(provinceId: string?, focus: boolean?)
		selectedProvinceId = provinceId
		MapController.select(provinceId)
		if provinceId then
			if focus then
				MapController.focusProvince(provinceId)
			end
			panelHidden = false
			showTab("map")
		elseif activeTab == "map" then
			provincePanel.setVisible(true)
		end
	end

	focusHouse = function(houseId)
		panelHidden = false
		focusDiplomacy(houseId)
		showTab("diplomacy")
	end

	-- Armies and orders ------------------------------------------------------------------------
	local function refreshArmyPanel()
		if activeTab == "military" and not panelHidden then
			armyPanel.setVisible(true)
		end
	end

	cancelMoveOrder = function(announce: boolean)
		marchBar.hide()
		if not pendingMoveArmyId then
			return
		end
		pendingMoveArmyId = nil
		if announce then
			notifications.toast("Move order cancelled.", "quiet")
		end
		refreshArmyPanel()
	end

	selectArmy = function(armyId: string?, focus: boolean?)
		if pendingMoveArmyId and pendingMoveArmyId ~= armyId then
			cancelMoveOrder(true)
		end
		selectedArmyId = armyId
		MapController.selectArmy(armyId)
		if armyId then
			if focus then
				MapController.focusArmy(armyId)
			end
			panelHidden = false
			showTab("military")
		else
			refreshArmyPanel()
		end
	end

	beginMoveOrder = function(armyId: string)
		local army = store:army(armyId)
		if not army or army.houseId ~= store:myHouseId() then
			return
		end
		if selectedArmyId ~= armyId then
			selectArmy(armyId, false)
		end
		pendingMoveArmyId = armyId
		notifications.toast(`Choose where the {ArmyInfo.name(army)} goes: click the map. Right-click or Esc cancels.`, "info")
		refreshArmyPanel()
	end

	-- Sends an order to an army and ends any choosing of its destination.
	order = function(armyId: string, command: string, payload: { [string]: any })
		pendingMoveArmyId = nil
		marchBar.hide()
		ActionController.run(command, payload, `move:{armyId}`, function(result)
			if result.ok then
				-- "The Army of Winterfell marches to Moat Cailin (27 days)."
				notifications.toast(result.message, "info")
			end
		end)
		refreshArmyPanel()
	end

	-- A right-click order: march at once if there is a way overland, else show the ways.
	marchNow = function(armyId: string, x: number, y: number)
		local army = store:army(armyId)
		local from = MapController.armyPoint(armyId)
		if not army or not from then
			return
		end
		local campaign = store.campaign
		local world: MovementRules.World = {
			gates = MovementRules.hostileGates(campaign.provinces, campaign.wars or {}, WarRules.realmOf(army.houseId)),
			cameFrom = army.cameFrom,
		}
		-- A fleet at sea has no road: send the order, and the server says why it cannot be taken.
		local activity = MovementRules.activity(army, ArmyInfo.today(store) or 0)
		local afloat = activity == "sail" or activity == "unload"
		if not afloat and not MovementRules.march(from.X, from.Y, x, y, army.units, world, GameConfig.Military) then
			marchBar.show(armyId, x, y)
			return
		end
		local castle = MarchBar.castleAt(x, y)
		if castle then
			order(armyId, Protocol.Commands.MoveArmy, { armyId = armyId, provinceId = castle })
		else
			order(armyId, Protocol.Commands.MarchTo, { armyId = armyId, x = x, y = y })
		end
	end

	-- Esc cancels move mode. Roblox also opens its own menu on Esc (and may not report the key as
	-- input at all), so the menu opening cancels the order too.
	UserInputService.InputBegan:Connect(function(input)
		if input.KeyCode == Enum.KeyCode.Escape and pendingMoveArmyId then
			cancelMoveOrder(true)
		end
	end)
	GuiService.MenuOpened:Connect(function()
		cancelMoveOrder(true)
	end)

	-- Responsive scaling -----------------------------------------------------------------------
	local function onViewportChanged()
		local camera = Workspace.CurrentCamera
		if not camera then
			return
		end
		local viewport = camera.ViewportSize
		scale = math.clamp(math.min(viewport.X / Layout.DesignWidth, viewport.Y / Layout.DesignHeight), 0.6, 1.5)
		mainScale.Scale = scale
		overlayScale.Scale = scale
		mainRoot.Size = UDim2.fromScale(1 / scale, 1 / scale)
		overlayRoot.Size = UDim2.fromScale(1 / scale, 1 / scale)
		Tooltip.setScale(scale)
		compact = viewport.X / scale < Layout.CompactBreakpoint
		phone = viewport.Y < 500 or viewport.X < viewport.Y
		screen = viewport / scale
		applyLayout()
		lobby.relayout()
	end
	local function watchCamera()
		local camera = Workspace.CurrentCamera
		if camera then
			camera:GetPropertyChangedSignal("ViewportSize"):Connect(onViewportChanged)
		end
		onViewportChanged()
	end
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)
	watchCamera()

	-- Screen switching and state updates -------------------------------------------------------
	local lobbyShown = false
	local currentHouseId: string? = nil
	local function syncScreen()
		if not store.ready then
			return
		end
		local houseId = store:myHouseId()
		if houseId then
			if not inGame then
				inGame = true
				lobbyShown = false
				lobby.setVisible(false)
				MapController.highlight(nil)
				MapController.moveTo(mapArea, false)
				MapController.setInsets(0, 0, 0, 0)
				gameScreen.Visible = true
				showTab("map")
			end
			if houseId ~= currentHouseId then
				-- New house (first selection, or restored by a campaign load): fly to its seat.
				currentHouseId = houseId
				local seat = seatProvince(houseId)
				if seat then
					selectProvince(seat, false)
					MapController.focusStart(seat)
				end
			end
		else
			currentHouseId = nil
			if inGame then
				inGame = false
				gameScreen.Visible = false
				campaignMenu.close()
				characterPage.close()
				pendingMoveArmyId = nil -- an order begun for the old house must not reach the next
				marchBar.hide()
			end
			if not lobbyShown then
				lobbyShown = true
				MapController.moveTo(lobby.mapHost, true)
				MapController.select(nil)
				lobby.setVisible(true)
				MapController.showWide(nil)
			end
		end
	end

	store.changed:Connect(function(changes)
		if changes.full or changes.session then
			syncScreen()
		end
		-- A full snapshot may reuse an army id for a different army (a loaded campaign restores its
		-- own id counter): let go of the selection and any pending order rather than command it.
		if changes.full then
			pendingMoveArmyId = nil
			if selectedArmyId then
				selectedArmyId = nil
				MapController.selectArmy(nil)
			end
		end
		-- A selected army that joined another on arrival (calling the banners) hands the selection
		-- to the army it joined; one that merged away, disbanded or deserted is deselected.
		if selectedArmyId then
			for _, event in changes.events do
				local data = event.data
				if event.kind == "ArmiesMerged" and data and data.mergedId == selectedArmyId and store:army(data.armyId) then
					selectedArmyId = data.armyId
					MapController.selectArmy(selectedArmyId)
				end
			end
			if not store:army(selectedArmyId) then
				selectedArmyId = nil
				MapController.selectArmy(nil)
			end
		end
		if pendingMoveArmyId and not store:army(pendingMoveArmyId) then
			pendingMoveArmyId = nil
		end
		-- A choice of destination cannot outlive its army, or the army being caught in a battle.
		local sending = marchBar.armyId()
		if sending and (changes.full or not store:army(sending) or WarRules.inBattle(store.campaign.battles or {}, sending)) then
			cancelMoveOrder(false)
			marchBar.hide()
		end
		-- Each view updates in isolation: an error in one must not stop the others refreshing.
		local function safely(label: string, fn: () -> ())
			local failure: string? = nil
			local ok = xpcall(fn, function(message: any)
				failure = debug.traceback(tostring(message), 2)
			end)
			if not ok then
				warn(`[IronThrone][UI] {label} failed to update: {failure}`)
			end
		end
		safely("lobby", function()
			lobby.update(changes)
		end)
		safely("character page", function()
			characterPage.update(changes)
		end)
		safely("map", function()
			MapController.refresh(changes)
		end)
		if inGame then
			safely("top bar", function()
				topBar.update(changes)
			end)
			for tab, panel in panels do
				safely(`{tab} panel`, function()
					panel.update(changes)
				end)
			end
		end
		-- Toasts for important events; routine ones only reach the chronicle.
		for _, event in changes.events do
			local text, tone = EventText.format(event, store:myHouseId())
			if tone ~= "quiet" then
				notifications.toast(text, tone)
			end
			if inGame then
				warNotice(event)
			end
		end
	end)

	ActionController.resultReported:Connect(function(_commandName, result)
		-- A question to the host (the home screen shows it), not a failure.
		if not result.ok and result.code ~= Protocol.ResultCodes.ConfirmRequired then
			notifications.toast(result.message, "bad")
		end
		-- Re-render the visible panel so busy/disabled states reflect the outcome.
		if inGame then
			local panel = panels[activeTab]
			if panel and not panelHidden then
				panel.setVisible(true)
			end
		end
	end)
end

return UIController
