--[[ Visible bodywork for the garage collection. Local -Z is the nose.
	The same geometry is built in a ViewportFrame or welded to the host's invisible chassis. ]]
local CarBody = {}

local dark = Color3.fromRGB(29, 33, 46)
local rim = Color3.fromRGB(190, 205, 216)
local glass = Color3.fromRGB(60, 105, 128)
local white = Color3.fromRGB(252, 246, 211)
local red = Color3.fromRGB(240, 63, 66)
local neon = Enum.Material.Neon

function CarBody.build(model, spec, root)
	local origin = if root then root.CFrame else CFrame.identity
	local w, l, paint, trim = spec.width, spec.length, spec.color, spec.accent
	local function part(name, x, y, z, sx, sy, sz, color, shape, rotation, material)
		local piece = Instance.new(if shape == "Wedge" then "WedgePart" else "Part")
		piece.Name = name
		piece.Size = Vector3.new(sx, sy, sz)
		piece.Color = color
		piece.Material = material or Enum.Material.SmoothPlastic
		piece.CFrame = origin * CFrame.new(x, y, z) * (rotation or CFrame.identity)
		piece.Anchored = root == nil
		piece.Massless = true
		piece.CanCollide = false
		piece.CanTouch = false
		piece.CanQuery = false
		if shape == "Wheel" then piece.Shape = Enum.PartType.Cylinder end
		if root then
			local weld = Instance.new("WeldConstraint")
			weld.Part0, weld.Part1, weld.Parent = root, piece, piece
		end
		piece.Parent = model
		return piece
	end
	local function cabin(z, length, height, roof)
		part("Cabin glass", 0, 0.82 + height/2, z, w*0.8, height, length, glass)
		part("Roof", 0, 0.86 + height, z, w*0.84, 0.18, length*1.03, roof)
		for _, side in {-1, 1} do
			for _, offset in {-0.48, 0, 0.48} do
				part("Pillar", side*w*0.4, 0.82+height/2, z+offset*length, 0.12, height, 0.15, roof)
			end
		end
	end
	local style = spec.body
	local rugged = style == "Buggy" or style == "Offroad"
	local tire = if rugged then 2.08 else 1.72
	part("Body", 0, 0.2, 0, w, 1.1, l, paint)
	part("Hood", 0, 0.77, -l*0.31, w*0.93, 0.21, l*0.32, paint)
	for _, side in {-1, 1} do
		part("Rocker", side*w*0.5, -0.12, 0, 0.14, 0.21, l*0.86, trim)
		for _, axle in {-1, 1} do
			part("Tire", side*w*0.49, -0.07, axle*l*0.32, 0.67, tire, tire, dark, "Wheel")
			part("Rim", side*(w*0.49+0.34), -0.07, axle*l*0.32, 0.09, tire*0.59, tire*0.59, rim, "Wheel")
			part("Hub", side*(w*0.49+0.4), -0.07, axle*l*0.32, 0.06, tire*0.22, tire*0.22, trim, "Wheel")
		end
		part("Headlamp", side*w*0.33, 0.47, -l*0.502, w*0.22, 0.22, 0.13, white, nil, nil, neon)
		part("Brake light", side*w*0.34, 0.48, l*0.502, w*0.19, 0.22, 0.13, red, nil, nil, neon)
	end
	part("Bumper", 0, -0.14, -l*0.5, w*0.9, 0.23, 0.24, dark)
	if style == "Buggy" then
		for _, side in {-1, 1} do
			part("Bucket seat", side*0.83, 1.21, 0.6, 1, 1.02, 0.43, dark, nil, CFrame.Angles(-0.16,0,0))
			for _, z in {-1.05, 1.2} do
				part("Roll cage", side*w*0.36, 1.51, z, 0.18, 1.8, 0.18, trim)
			end
			part("Cage rail", side*w*0.36, 2.36, 0.08, 0.19, 0.19, 2.5, trim)
		end
		part("Cage crossbar", 0, 2.36, -1.05, w*0.76, 0.2, 0.2, trim)
		part("Rear engine", 0, 1, l*0.35, w*0.53, 0.58, 1.1, dark)
	elseif style == "Taxi" then
		cabin(0.2, l*0.5, 1.12, paint)
		part("Taxi sign", 0, 2.23, 0.04, 1.8, 0.5, 0.66, white, nil, nil, neon)
		for _, side in {-1,1} do
			for index = 0, 7 do
				part("Checker", side*w*0.501, 0.47, (index-3.5)*0.63, 0.08, 0.34, 0.63, if index%2==0 then dark else white)
			end
		end
	elseif style == "Van" then
		cabin(-l*0.29, l*0.29, 1.45, paint)
		part("Cargo box", 0, 1.79, l*0.175, w*0.97, 2.55, l*0.61, paint)
		for _, side in {-1,1} do
			part("Parcel stripe", side*w*0.49, 1.96, l*0.18, 0.08, 0.48, l*0.52, trim)
			part("Rear door", side*w*0.23, 1.72, l*0.484, w*0.44, 2.02, 0.1, dark)
		end
	elseif style == "Wagon" then
		cabin(l*0.1, l*0.65, 1.22, trim)
		for _, z in {-0.85, 1.8} do
			part("Luggage rack", 0, 2.24, z, w*0.86, 0.15, 0.25, dark)
		end
		part("Surfboard", -0.32, 2.42, 0.45, 1.1, 0.22, l*0.76, trim)
		part("Surfboard fin", -0.32, 2.65, l*0.33, 0.12, 0.45, 0.58, paint, "Wedge")
	elseif style == "Offroad" then
		cabin(0.44, l*0.58, 1.48, dark)
		part("Roof rack", 0, 2.57, 0.62, w*0.73, 0.22, l*0.45, trim)
		for _, x in {-1.1, 0, 1.1} do
			part("Trail light", x, 2.78, -1.25, 0.6, 0.41, 0.31, white, nil, nil, neon)
		end
		part("Spare", 0, 1.25, l*0.5, 0.55, 1.85, 1.85, dark, "Wheel", CFrame.Angles(0,math.pi/2,0))
	elseif style == "Coupe" then
		cabin(0.25, l*0.37, 0.72, dark)
		part("Raked windshield", 0, 1.17, -l*0.19, w*0.79, 0.72, 1.3, glass, "Wedge")
		for _, side in {-1,1} do
			part("Hood stripe", side*0.44, 0.89, -l*0.31, 0.28, 0.06, l*0.31, trim)
			part("Wing strut", side*w*0.32, 1.06, l*0.4, 0.18, 0.68, 0.3, dark)
		end
		part("Rear wing", 0, 1.43, l*0.4, w, 0.15, 0.78, trim)
	else
		cabin(0.22, l*0.43, 1.1, paint)
	end
end

function CarBody.legacyLength(id)
	return if id == "Mini" then 5.7 elseif id == "Truck" then 9.6 elseif id == "Tank" then 9 else 8.3
end

-- Original five silhouettes, also used by the showroom.
function CarBody.buildLegacy(model, id, spec, root)
	local origin = if root then root.CFrame else CFrame.identity
	local width, length = spec.width, CarBody.legacyLength(id)
	local function detail(name, size, offset, color, rotation, material)
		local piece = Instance.new("Part")
		piece.Name = name
		piece.Size = size
		piece.CFrame = origin * CFrame.new(offset) * (rotation or CFrame.identity)
		piece.Color = color
		piece.Material = material or Enum.Material.SmoothPlastic
		piece.Anchored = root == nil
		piece.CanCollide = false
		piece.CanTouch = false
		piece.CanQuery = false
		if root then
			local weld = Instance.new("WeldConstraint")
			weld.Part0, weld.Part1, weld.Parent = root, piece, piece
			piece.Massless = true
		end
		piece.Parent = model
		return piece
	end
 local black=Color3.fromRGB(26,30,37);local glass=Color3.fromRGB(44,76,92);local metal=Color3.fromRGB(154,165,177);local paint=spec.color
 local function d(n,x,y,z,sx,sy,sz,col,rot,mat) return detail(n,Vector3.new(sx,sy,sz),Vector3.new(x,y,z),col,rot,mat) end
 d('Lower body',0,.06,0,width,.95,length,paint);d('Beltline',0,.57,0,width*.98,.36,length*.97,paint);d('Front hood',0,.83,-length*.28,width*.94,.4,length*.39,paint)
 local tall=id=='Truck' and 1.6 or id=='Tank' and 1.25 or id=='Sport' and .75 or 1.13
 local cabinZ=id=='Truck' and -.5 or .25;local cabinLen=length*(id=='Truck' and .32 or .39)
 d('Window cabin',0,.85+tall*.5,cabinZ,width*.75,tall,cabinLen,glass)
 d('Roof',0,.91+tall,cabinZ,width*.79,.19,cabinLen*.93,paint)
 for _,side in ipairs({-1,1}) do
  d('Side sill',side*width*.49,-.33,0,.16,.27,length*.86,black)
  d('A pillar',side*width*.36,.85+tall*.5,cabinZ-cabinLen*.47,.15,tall,.15,paint)
  d('B pillar',side*width*.38,.85+tall*.5,cabinZ,.13,tall,.13,paint)
  d('C pillar',side*width*.36,.85+tall*.5,cabinZ+cabinLen*.47,.18,tall,.18,paint)
  d('Mirror',side*width*.54,1,cabinZ-cabinLen*.33,.5,.23,.36,black)
  d('Handle',side*width*.506,.54,cabinZ+.25,.09,.12,.4,metal)
  for _,endZ in ipairs({-1,1}) do
   local wheel=d('Tire',side*width*.5,-.03,endZ*length*.32,.83,1.8,1.8,black);wheel.Shape=Enum.PartType.Cylinder
   local hub=d('Alloy rim',side*(width*.5+.43),-.03,endZ*length*.32,.12,1.08,1.08,metal);hub.Shape=Enum.PartType.Cylinder
   local cap=d('Hub cap',side*(width*.5+.5),-.03,endZ*length*.32,.1,.4,.4,black);cap.Shape=Enum.PartType.Cylinder
  end
  d('LED headlight',side*width*.33,.57,-length*.505,width*.25,.24,.14,Color3.fromRGB(255,244,204),nil,Enum.Material.Neon)
  d('Tail light',side*width*.33,.58,length*.505,width*.23,.25,.13,Color3.fromRGB(245,48,47),nil,Enum.Material.Neon)
 end
 d('Front bumper',0,-.22,-length*.505,width*.96,.34,.27,black);d('Rear bumper',0,-.22,length*.505,width*.96,.34,.27,black);d('Grille',0,.4,-length*.514,width*.32,.38,.15,black)
 if id=='Sport' then d('Spoiler',0,1.23,length*.4,width*.94,.13,.85,black);for _,side in ipairs({-1,1}) do d('Spoiler mount',side*width*.3,.96,length*.4,.16,.5,.3,black) end end
 if id=='Truck' then d('Bed liner',0,.83,length*.29,width*.74,.1,length*.35,black);for _,side in ipairs({-1,1}) do d('Bed rail',side*width*.43,1,length*.29,.3,.55,length*.38,paint) end end
 if id=='Tank' then d('Turret',0,2.4,0,width*.55,.5,2.7,paint);d('Barrel',0,2.4,-2,.5,.5,3,black) end
end

return CarBody
