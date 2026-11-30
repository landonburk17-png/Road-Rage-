--[[
	UI: tiny helpers so controllers can build interfaces in code (no hand-made ScreenGuis needed).

	UI.new("TextLabel", { Text = "hi", Parent = frame }, { UI.corner(8) })
	Parent is always applied last, after every other property and child.
]]

local UI = {}

UI.Colors = {
	Panel = Color3.fromRGB(20, 22, 28),
	PanelLight = Color3.fromRGB(42, 46, 56),
	Text = Color3.fromRGB(255, 255, 255),
	Muted = Color3.fromRGB(175, 180, 195),
	Rage = Color3.fromRGB(255, 60, 40),
	Cash = Color3.fromRGB(120, 230, 120),
	Robux = Color3.fromRGB(0, 160, 100),
	Warning = Color3.fromRGB(255, 205, 50),
	Good = Color3.fromRGB(80, 200, 255),
}
UI.Font = Enum.Font.FredokaOne
UI.BodyFont = Enum.Font.GothamBold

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
	return UI.new("UICorner", { CornerRadius = UDim.new(0, radius or 10) })
end

function UI.stroke(color: Color3?, thickness: number?): UIStroke
	return UI.new("UIStroke", {
		Color = color or Color3.new(0, 0, 0),
		Thickness = thickness or 2,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

function UI.label(props: { [string]: any }): TextLabel
	local merged = {
		BackgroundTransparency = 1,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
	}
	for key, value in props do
		merged[key] = value
	end
	return UI.new("TextLabel", merged)
end

function UI.button(props: { [string]: any }): TextButton
	local merged = {
		BackgroundColor3 = UI.Colors.PanelLight,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
		AutoButtonColor = true,
	}
	for key, value in props do
		merged[key] = value
	end
	return UI.new("TextButton", merged, { UI.corner(10) })
end

return UI
