--[[
	UI: shared arcade design system for the Road Rage interfaces.
	Parent is applied last. Buttons retain their original Activated callbacks.
]]

local TweenService = game:GetService("TweenService")
local UI = {}

UI.Colors = {
	Panel = Color3.fromRGB(18, 29, 66),
	PanelLight = Color3.fromRGB(35, 57, 119),
	Text = Color3.fromRGB(255, 255, 255),
	Muted = Color3.fromRGB(204, 220, 255),
	Rage = Color3.fromRGB(255, 76, 62),
	Cash = Color3.fromRGB(95, 255, 174),
	Robux = Color3.fromRGB(0, 119, 78),
	Warning = Color3.fromRGB(255, 216, 61),
	Good = Color3.fromRGB(91, 211, 255),
	Blue = Color3.fromRGB(32, 86, 217),
	Purple = Color3.fromRGB(110, 53, 207),
	Ink = Color3.fromRGB(10, 17, 42),
}

UI.Font = Enum.Font.GothamBlack
UI.BodyFont = Enum.Font.GothamMedium

function UI.new(className: string, props: { [string]: any }?, children: { Instance }?): any
	local inst = Instance.new(className)
	local parent = nil
	for key, value in props or {} do
		if key == "Parent" then
			parent = value
		else
			inst[key] = value
		end
	end
	for _, child in children or {} do
		child.Parent = inst
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

function UI.corner(radius: number?): UICorner
	return UI.new("UICorner", { CornerRadius = UDim.new(0, radius or 8) })
end

function UI.stroke(color: Color3?, thickness: number?): UIStroke
	return UI.new("UIStroke", {
		Color = color or UI.Colors.Ink,
		Thickness = thickness or 2,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

-- A strong outline and thin accent edge give information panels a recognizable silhouette.
function UI.panel(frame: GuiObject, accent: Color3?)
	frame.BorderSizePixel = 0
	local outline = UI.stroke(accent or UI.Colors.Blue, 2)
	outline.Transparency = 0.18
	outline.Parent = frame
	return outline
end

function UI.gradient(top: Color3, bottom: Color3): UIGradient
	return UI.new("UIGradient", {
		Color = ColorSequence.new(top, bottom),
		Rotation = 90,
	})
end

function UI.label(props: { [string]: any }): TextLabel
	local merged = {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
	}
	for key, value in props do
		merged[key] = value
	end
	local label = UI.new("TextLabel", merged)
	if label.TextScaled then
		UI.new("UITextSizeConstraint", { MinTextSize = 8, MaxTextSize = 44, Parent = label })
	end
	return label
end

function UI.button(props: { [string]: any }): TextButton
	local merged = {
		BackgroundColor3 = UI.Colors.PanelLight,
		BorderSizePixel = 0,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
		AutoButtonColor = true,
		TextStrokeColor3 = UI.Colors.Ink,
		TextStrokeTransparency = 0.65,
	}
	for key, value in props do
		merged[key] = value
	end
	local button = UI.new("TextButton", merged, { UI.corner(8), UI.stroke(UI.Colors.Ink, 2) })
	if button.TextScaled then
		UI.new("UITextSizeConstraint", { MinTextSize = 8, MaxTextSize = 24, Parent = button })
	end
	-- Motion is cosmetic only: no purchase calls, no changes to server state.
	local scale = UI.new("UIScale", { Scale = 1, Parent = button })
	local currentTween = nil
	local function animate(value: number)
		if currentTween then
			currentTween:Cancel()
		end
		currentTween = TweenService:Create(scale, TweenInfo.new(0.13, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Scale = value })
		currentTween:Play()
	end
	button.MouseEnter:Connect(function() animate(1.025) end)
	button.MouseLeave:Connect(function() animate(1) end)
	button.MouseButton1Down:Connect(function() animate(0.96) end)
	button.MouseButton1Up:Connect(function() animate(1) end)
	button.SelectionGained:Connect(function() animate(1.025) end)
	button.SelectionLost:Connect(function() animate(1) end)
	button:GetPropertyChangedSignal("Visible"):Connect(function()
		if not button.Visible then
			animate(1)
		end
	end)
	return button
end

return UI
