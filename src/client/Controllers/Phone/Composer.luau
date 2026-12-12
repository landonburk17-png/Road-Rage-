--[[
	Phone/Composer: the text box for HonkGram's typed text (an optional caption on your post, a
	comment on a post). It only collects what you type and hands it to the Feed, which sends it as a
	PhoneAction intent. Everything that matters happens on the server (PhoneService): the minute
	between submissions, Roblox's chat permission, the text filter. The box never keeps what you
	sent: it empties on send, and the post shows the server's filtered copy when it comes back.

	What's here
	  - Composer.new(opts): a box with SEND (or Enter), a character counter, the server's countdown
	    to the next caption or comment (a hint only: the gate is on the server), and an explanation
	    instead of the box when Roblox says this account can't type (Composer.setState, from
	    PhoneEvent "textState"). Typing is cut at the limit with utf8.offset.
	  - The driving keys. The host script drives from a ContextActionService `keys` table that only
	    clears when a key's action ends; a key held as a text box takes focus could stay "held"
	    (the car keeps going) if no End reaches it while you type. So the box is opened through a
	    button: it first binds W A S D and the arrows at a higher priority than the host's 3000
	    (sinking them while you type; a higher binding over an input in progress should hand the
	    host's handler a Cancel, which releases the key), then focuses the box, and unbinds on focus
	    lost. NOT VERIFIED: Roblox doesn't document that Cancel, so a key held as the box takes
	    focus and let go while typing may stay "held" in the host (the car keeps going) until the
	    box lets go and the key is tapped. The strip under the box therefore only promises what's
	    sure (new presses go into the box) and, if a key was held, says what to do. Focus that arrives another way (a tap on a touch screen) gets the same through
	    Focused. If a driving key was held when typing started, a toast says "Tap W to take the
	    wheel back" when the box lets go, since the host may now read that key wrong either way.
	    Not editing host/: the proper fix is a TextBoxFocused -> table.clear(keys) line in
	    RoadRageClient (in the PR).
	    Touch pedals and gamepads can't stick (the host has no gamepad driving).
	  - A box lets go after Config.Phone.Text.TypeIdleSeconds without a keystroke, right after a
	    send, and when the phone closes (Composer.releaseAll), so the driving keys come back.
	  - The same guard for other phone screens: Composer.holdDriving(name, on). The Texts app holds
	    the keys while a chat is open, because its input bar belongs to Roblox's TextChannelWindow
	    and we can't see when it has focus. The keys are bound while a box has focus OR any screen
	    holds them, and come back only when neither does.
	  - Nothing here focuses a box on its own: only a tap, a click or a gamepad A does, so a phone's
	    keyboard never pops up by surprise. On consoles A opens the on-screen keyboard; its Done
	    counts as Enter.
]]

local ContextActionService = game:GetService("ContextActionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))

local Composer = {}

local C = UI.Colors
local TX = Config.Phone.Text
local Text = PhoneCatalog.Text

-- One above the host's driving bindings (RoadRageClient binds them at priority 3000).
local TYPING_PRIORITY = 3001
local TYPING_ACTION = "RoadRagePhoneTyping"
local DRIVE_KEYS = {
	Enum.KeyCode.W, Enum.KeyCode.S, Enum.KeyCode.A, Enum.KeyCode.D,
	Enum.KeyCode.Up, Enum.KeyCode.Down, Enum.KeyCode.Left, Enum.KeyCode.Right,
}
local REFRESH_EVERY = 0.5 -- seconds between countdown repaints

-- What the server last said: can this account type (nil = Roblox hasn't answered yet), and when the
-- next caption or comment may go (os.clock()). waitingUntil: a send is waiting for the server's
-- answer (its "textState"), so the boxes are greyed out until it comes, or Text.AnswerWait at most.
-- Nothing guesses the 60 s here: a send the server refused before the gate costs nothing.
local state = { can = nil :: boolean?, readyAt = 0, waitingUntil = 0 }
local live = {} -- [composer] = true: boxes on screen, repainted together
local guardOn = false -- the typing binding is in place
local typing = false -- one of these boxes has focus
local holds = {} -- [name] = true: other phone screens holding the keys (Composer.holdDriving)
local heldAtFocus = {} -- [KeyCode] = true: driving keys down when typing started
local toastHook: ((string) -> ())? = nil
local loopRunning = false

--------------------------------------------------------------------------------------------------
-- The driving keys while typing
--------------------------------------------------------------------------------------------------

local function sink()
	return Enum.ContextActionResult.Sink
end

-- Binds or unbinds to match: bound while a box has focus or another screen holds the keys.
local function syncGuard()
	local want = typing or next(holds) ~= nil
	if want == guardOn then
		return
	end
	guardOn = want
	if want then
		table.clear(heldAtFocus)
		for _, key in DRIVE_KEYS do
			if UserInputService:IsKeyDown(key) then
				heldAtFocus[key] = true
			end
		end
		ContextActionService:BindActionAtPriority(TYPING_ACTION, sink, false, TYPING_PRIORITY, table.unpack(DRIVE_KEYS))
		return
	end
	ContextActionService:UnbindAction(TYPING_ACTION)
	-- A driving key that was down when typing started may now be wrong in the host either way: if
	-- our binding handed it a Cancel, a key still held reads "released" until pressed again; if it
	-- didn't, a key let go while typing still reads "held". One tap of that key puts it right.
	local first = next(heldAtFocus)
	if first and toastHook then
		toastHook("⌨️ Tap " .. first.Name .. " to take the wheel back")
	end
	table.clear(heldAtFocus)
end

local function holdKeys()
	typing = true
	syncGuard()
end

local function releaseKeys()
	typing = false
	syncGuard()
end

--------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------

-- Cuts `text` to `max` characters (never in the middle of one).
local function cut(text: string, max: number): string
	local length = utf8.len(text)
	if not length then
		return "" -- a text box only holds valid UTF-8; this is just in case
	end
	if length <= max then
		return text
	end
	local stop = utf8.offset(text, max + 1)
	return if stop then string.sub(text, 1, stop - 1) else text
end

local function trim(text: string): string
	local collapsed = string.gsub(text, "%s+", " ")
	return string.match(collapsed, "^%s*(.-)%s*$") or ""
end

local function gateLeft(): number
	return math.max(0, state.readyAt - os.clock())
end

local function waiting(): boolean
	return os.clock() < state.waitingUntil
end

local function paint(composer)
	local box: TextBox = composer.box
	local status: TextLabel = composer.status
	local can = state.can == true and TX.Enabled
	composer.row.Visible = can
	if not can then
		status.Text = if state.can == false or not TX.Enabled then Text.typingOff else "✏️ ..."
		status.TextColor3 = C.Muted
		return
	end
	local wait = gateLeft()
	local pending = waiting()
	local gated = (wait > 0 or pending) and not composer.freeNow()
	box.TextEditable = not gated
	composer.send.AutoButtonColor = not gated
	composer.send.BackgroundColor3 = if gated then C.Steel else C.Blue
	local length = utf8.len(box.Text) or 0
	local parts = {}
	if box:IsFocused() and UserInputService.KeyboardEnabled then
		-- A hint, not a promise: new key presses go into the box, but whether a key already held
		-- when typing started is released in the host script is up to ContextActionService (see
		-- the header), so that case gets told what to do if the car keeps going.
		local held = next(heldAtFocus)
		table.insert(parts, if held then "⌨️ Car still going? Press Enter, then tap " .. held.Name else "⌨️ Typing: keys go into the box")
	end
	if pending and wait <= 0 then
		table.insert(parts, "⏳ Sending...")
	elseif gated then
		table.insert(parts, "⏱️ Next in " .. math.ceil(wait) .. "s")
	end
	table.insert(parts, length .. "/" .. composer.max)
	status.Text = table.concat(parts, " · ")
	status.TextColor3 = if gated then C.Accent else C.Muted
end

local function ensureLoop()
	if loopRunning then
		return
	end
	loopRunning = true
	task.spawn(function()
		while next(live) do
			-- Belt and braces: the keys are never held with no box focused.
			if typing and UserInputService:GetFocusedTextBox() == nil then
				releaseKeys()
			end
			for composer in live do
				if composer.frame.Parent then
					paint(composer)
				else
					live[composer] = nil
				end
			end
			task.wait(REFRESH_EVERY)
		end
		loopRunning = false
	end)
end

--------------------------------------------------------------------------------------------------
-- Public
--------------------------------------------------------------------------------------------------

-- PhoneEvent "textState" { can = boolean?, wait = seconds }.
function Composer.setState(data)
	if type(data) ~= "table" then
		return
	end
	if data.can == true or data.can == false then
		state.can = data.can
	end
	if type(data.wait) == "number" and data.wait == data.wait then
		state.readyAt = os.clock() + math.clamp(data.wait, 0, TX.Gap * 2)
	end
	state.waitingUntil = 0 -- the server answered the last send

	for composer in live do
		if composer.frame.Parent then
			paint(composer)
		end
	end
end

function Composer.canType(): boolean?
	return if TX.Enabled then state.can else false
end

-- Is the one-a-minute gate closed (or SEND still waiting on the server's answer), and how many
-- seconds are left on it? Feed's POST checks it before sending a draft's typed caption.
function Composer.gateClosed(): (boolean, number)
	return gateLeft() > 0 or waiting(), gateLeft()
end

-- Where "Tap W to take the wheel back" goes (the phone's toast).
function Composer.setToast(hook: (string) -> ())
	toastHook = hook
end

-- Another phone screen takes the driving keys while it shows (on = true) or gives them back. The
-- Texts app holds them while a chat is open: Roblox draws that chat's input bar, so its focus can't
-- be watched like a box's.
function Composer.holdDriving(name: string, on: boolean)
	holds[name] = if on then true else nil
	syncGuard()
end

-- Lets go of any of these boxes that has focus (the phone closed).
function Composer.releaseAll()
	for composer in live do
		if composer.box.Parent and composer.box:IsFocused() then
			composer.box:ReleaseFocus(false)
		end
	end
	releaseKeys()
end

-- opts = {
--   parent, order, width,     where it goes (a vertical UIListLayout's LayoutOrder) and how wide
--   compact,                  the phone layout (smaller)
--   max,                      characters (Config.Phone.Text.CaptionMax / CommentMax)
--   placeholder,              grey text in the empty box
--   sendLabel,                SEND's text; nil = no button (Enter only: the draft's POST sends it)
--   allowEmpty: () -> bool,   an empty send means something (clearing a caption)
--   free: () -> bool,         this send doesn't spend the gate right now (clearing)
--   onSend: (string) -> (),   gets the trimmed text; the box is already empty
-- }
-- Returns { frame, box, text(), clear(), focus(), destroy() }.
function Composer.new(opts)
	local compact = opts.compact == true
	local width = opts.width
	local fieldHeight = if compact then 24 else 28
	local textSize = if compact then 12 else 14 -- the status line under the box is one smaller
	local sendWidth = if opts.sendLabel then (if compact then 44 else 56) else 0
	local gap = if opts.sendLabel then 4 else 0

	local frame = UI.new("Frame", {
		Name = "Composer",
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = opts.order or 0,
		Parent = opts.parent,
	}, { UI.list(Enum.FillDirection.Vertical, 2) })
	local row = UI.new("Frame", {
		Name = "Row",
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = 1,
		Parent = frame,
	})
	local field = UI.new("Frame", {
		Name = "Field",
		Size = UDim2.fromOffset(width - sendWidth - gap, fieldHeight),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Ink,
		BorderSizePixel = 0,
		Parent = row,
	}, { UI.corner(UI.Radius.S), UI.stroke(C.Steel, 1, 0.3) })
	local box = UI.new("TextBox", {
		Name = "Box",
		Text = "",
		PlaceholderText = opts.placeholder or "",
		PlaceholderColor3 = C.Muted,
		TextColor3 = C.Text,
		Font = UI.BodyFont,
		TextSize = textSize,
		TextScaled = false,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		MultiLine = false,
		ClearTextOnFocus = false,
		RichText = false,
		BackgroundTransparency = 1,
		Selectable = false, -- the gamepad goes through the Tap button (so the keys are held first)
		Position = UDim2.fromOffset(6, 0),
		Size = UDim2.new(1, -12, 0, fieldHeight),
		AutomaticSize = Enum.AutomaticSize.Y,
		Parent = field,
	})
	-- Opening the box goes through this button, so the driving keys are taken before the box has the
	-- keyboard. Hidden while the box has focus.
	local tap = UI.new("TextButton", {
		Name = "Tap",
		Text = "",
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Selectable = true,
		Size = UDim2.fromScale(1, 1),
		ZIndex = box.ZIndex + 1,
		Parent = field,
	})
	local send = UI.button({
		Name = "Send",
		Text = opts.sendLabel or "",
		TextScaled = false,
		TextSize = textSize,
		BackgroundColor3 = C.Blue,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(sendWidth, fieldHeight),
		Visible = opts.sendLabel ~= nil,
		Parent = row,
	})
	local status = UI.label({
		Name = "Status",
		Text = "",
		TextScaled = false,
		TextWrapped = true,
		TextSize = textSize - 1,
		Font = UI.LightFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
		Parent = frame,
	})

	local composer = {
		frame = frame,
		row = row,
		box = box,
		send = send,
		status = status,
		max = opts.max,
		freeNow = function(): boolean
			return opts.free ~= nil and opts.free() and trim(box.Text) == ""
		end,
	}
	local lastKey = os.clock()

	local function submit()
		if state.can ~= true or not TX.Enabled then
			return
		end
		local text = trim(cut(box.Text, opts.max))
		local free = opts.free ~= nil and opts.free() and text == ""
		if text == "" and not (opts.allowEmpty and opts.allowEmpty()) then
			return
		end
		if (gateLeft() > 0 or waiting()) and not free then
			if toastHook then
				toastHook(string.format(Text.textWait, math.ceil(gateLeft())))
			end
			return
		end
		-- What was typed doesn't stay on screen: the filtered copy comes back from the server.
		box.Text = ""
		if box:IsFocused() then
			box:ReleaseFocus(false)
		end
		if not free then
			-- Greyed out until the server's textState says how long the gate really is (60 s if it
			-- went out, nothing if it was refused before the gate, Retry if the filter failed).
			state.waitingUntil = os.clock() + TX.AnswerWait
		end
		opts.onSend(text)
		paint(composer)
	end

	function composer.text(): string
		return trim(cut(box.Text, opts.max))
	end
	function composer.clear()
		box.Text = ""
	end
	function composer.focus()
		if state.can ~= true or not TX.Enabled or not box.TextEditable then
			return
		end
		holdKeys()
		box:CaptureFocus()
	end
	function composer.destroy()
		live[composer] = nil
		if box:IsFocused() then
			box:ReleaseFocus(false)
		end
		frame:Destroy()
	end

	tap.Activated:Connect(composer.focus)
	send.Activated:Connect(submit)
	box:GetPropertyChangedSignal("Text"):Connect(function()
		lastKey = os.clock()
		local oneLine = string.gsub(box.Text, "[\r\n]", " ")
		local fixed = cut(oneLine, opts.max)
		if fixed ~= box.Text then
			box.Text = fixed
		end
		paint(composer)
	end)
	box.Focused:Connect(function()
		holdKeys() -- already held when it came through the Tap button
		tap.Visible = false
		lastKey = os.clock()
		paint(composer)
		task.spawn(function()
			while box.Parent and box:IsFocused() do
				task.wait(1)
				if box:IsFocused() and os.clock() - lastKey > TX.TypeIdleSeconds then
					box:ReleaseFocus(false)
				end
			end
		end)
	end)
	box.FocusLost:Connect(function(enterPressed: boolean)
		tap.Visible = true
		releaseKeys()
		if enterPressed then
			submit()
		end
		paint(composer)
	end)
	frame.Destroying:Connect(function()
		live[composer] = nil
		-- A box destroyed while it had focus may never send FocusLost: give the keys back.
		local focused = UserInputService:GetFocusedTextBox()
		if typing and (focused == nil or focused == box) then
			releaseKeys()
		end
	end)

	live[composer] = true
	paint(composer)
	ensureLoop()
	return composer
end

return Composer
