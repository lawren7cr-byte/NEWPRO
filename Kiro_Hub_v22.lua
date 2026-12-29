repeat task.wait() until game:IsLoaded()

-- ป้องกันรันซ้ำ: ปิดตัวเก่าก่อนเสมอ
local genv = (getgenv and getgenv()) or _G
if genv.KiroRaidStop then pcall(genv.KiroRaidStop) end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local RS = game:GetService("ReplicatedStorage")
local LP = Players.LocalPlayer
local t0 = os.clock()

local running = true
local connections = {}
local WindowRef, FallbackGui

local function track(conn)
	connections[#connections + 1] = conn
	return conn
end

-- ================= CONFIG =================
local DEFAULT_SKILLS = {
	"Blackhole", "Outerspace Bones", "Cross Bones",
	"Outerspace Blasters", "Interstellar Annihilation", "Star Blazing",
}

local Config = {
	AutoFight = false,
	UseSkills = true,
	PositionMode = "บน+ข้าง",  -- "บน" | "ล่าง" | "ข้าง" | "บน+ข้าง" | "ล่าง+ข้าง"
	Hover = 12,
	SideOffset = 8,
	CombatDistance = 14,
	SkillDelay = 0.3,
	ArenaRange = 500,
	FarmNearby = false,        -- ฟาร์มมอนใกล้ตัวนอกดัน
	FarmRange = 150,           -- ระยะหามอนตอนฟาร์ม (studs)
	Keyword = "",
	SkillList = {},
	SkillByNumber = true,      -- เลือกสกิลตามเลข 1-7 แทนชื่อ (ใช้ได้กับทุกตัวละคร)
	SkillNumbers = { 1, 2, 3, 4, 5, 6, 7 },

	DodgeEnabled = true,
	DodgeRadius = 14,
	DodgeCooldown = 0.45,

	RetreatEnabled = true,
	RetreatHPPercent = 50,
	RetreatDistance = 70,
	RetreatHeight = 14,
	RetreatRecoverBuffer = 5,

	HoldStill = true,          -- บินนิ่งๆ ขยับเฉพาะตอนสกิลเข้า
	FollowTolerance = 20,      -- มอนเดินห่าง/เข้าใกล้เกินกี่ studs ถึงขยับตาม
	PrioritizeDiego = true,    -- เจอ DIEGO BRANDO เมื่อไหร่ ให้เลือกตัวนี้ก่อน (ทั้งในดันและฟาร์มรอบๆ)
}
for _, n in ipairs(DEFAULT_SKILLS) do Config.SkillList[#Config.SkillList + 1] = n end

local EXCLUDE = { GB = true, RaidSans = true }
local NOT_SKILL = { ["Raid Token"] = true, ["Dash"] = true }

local DANGER_KEYWORDS = {
	"hitbox", "aoe", "danger", "warning", "telegraph", "zone",
	"slam", "spike", "laser", "beam", "shockwave", "blast", "mine",
}
local SAFE_NAME_SKIP = {
	"humanoidrootpart", "head", "torso", "uppertorso", "lowertorso", "raidsans",
}

-- ================= บันทึก/โหลดค่า =================
local SAVE_FILE = "Kiro_RaidConfig.json"
local SAVE_KEYS = {
	"UseSkills", "PositionMode", "Hover", "SideOffset", "CombatDistance", "SkillDelay",
	"DodgeEnabled", "DodgeRadius", "RetreatEnabled", "RetreatHPPercent",
	"RetreatDistance", "RetreatHeight", "SkillList", "HoldStill", "FollowTolerance", "PrioritizeDiego", "FarmRange", "SkillByNumber", "SkillNumbers",
}

local function saveConfig()
	if type(writefile) ~= "function" then return false end
	local data = {}
	for _, k in ipairs(SAVE_KEYS) do data[k] = Config[k] end
	local ok = pcall(function() writefile(SAVE_FILE, HttpService:JSONEncode(data)) end)
	return ok
end

local function loadConfig()
	if type(isfile) ~= "function" or type(readfile) ~= "function" then return end
	if not isfile(SAVE_FILE) then return end
	local ok, data = pcall(function() return HttpService:JSONDecode(readfile(SAVE_FILE)) end)
	if not (ok and type(data) == "table") then return end
	for _, k in ipairs(SAVE_KEYS) do
		if data[k] ~= nil and type(data[k]) == type(Config[k]) then
			Config[k] = data[k]
		end
	end
end
loadConfig()

local VALID_MODES = { ["บน"] = true, ["ล่าง"] = true, ["ข้าง"] = true, ["บน+ข้าง"] = true, ["ล่าง+ข้าง"] = true }
if not VALID_MODES[Config.PositionMode] then Config.PositionMode = "บน+ข้าง" end
Config.SkillDelay = math.max(Config.SkillDelay, 0.05)

local Skills = {}
for _, n in ipairs(Config.SkillList) do Skills[n] = true end

local NumSel = {} -- เลขสกิลที่เลือก (1-7)
for _, n in ipairs(Config.SkillNumbers) do
	if type(n) == "number" and n >= 1 and n <= 9 then NumSel[math.floor(n)] = true end
end

local SkillOrder = {}
local Target
local isRetreating = false
local lastDodgeAt = 0
local dodgeSide = 1
local holdPos, holdTarget, holdDist -- ตำแหน่งที่ล็อกไว้ (โหมดบินนิ่ง)
local externalUntil = 0 -- ตัวเก็บของตั้งค่านี้เพื่อให้ Raid หยุดวาร์ปชั่วขณะ (หมดอายุเอง)

-- ================= HELPERS =================
local function GetHRP(m)
	if not m then return nil end
	if m.Name == "DIEGO BRANDO" then
		local r, h = m:FindFirstChild("HumanoidRootPart"), m:FindFirstChild("Hitbox")
		local rOk, hOk = r and r:IsA("BasePart"), h and h:IsA("BasePart")
		if rOk and hOk and (r.Position - h.Position).Magnitude > 150 then return h end -- HRP ค้างไกลจากตัวจริง
		if rOk then return r end
		if hOk then return h end
	end
	return m:FindFirstChild("HumanoidRootPart") or m:FindFirstChild("Hitbox") or m:FindFirstChild("Torso") or m.PrimaryPart
		or m:FindFirstChild("UpperTorso") or m:FindFirstChild("Head") or m:FindFirstChildWhichIsA("BasePart", true)
end

local function inRaid()
	return LP:GetAttribute("RaidInstance") ~= nil and not LP:GetAttribute("RaidSpectating")
end

-- ในดัน: ใช้สวิตช์ Auto Fight / นอกดัน: ใช้สวิตช์ Farm มอนใกล้ตัว
local function fightOn()
	if inRaid() then return Config.AutoFight end
	return Config.FarmNearby
end

-- เก็บ Humanoid ทั้งแมพไว้ล่วงหน้า เพื่อหามอนใกล้ตัวได้เร็วโดยไม่ต้องไล่ workspace ทุกครั้ง
local mobHums = setmetatable({}, { __mode = "k" })
task.spawn(function()
	local n = 0
	for _, d in ipairs(workspace:GetDescendants()) do
		if not running then return end
		if d:IsA("Humanoid") then mobHums[d] = true end
		n = n + 1
		if n % 4000 == 0 then task.wait() end
	end
end)
track(workspace.DescendantAdded:Connect(function(d) if d:IsA("Humanoid") then mobHums[d] = true end end))
track(workspace.DescendantRemoving:Connect(function(d) mobHums[d] = nil end))

local diegoRef, diegoAt = nil, 0
local DIEGO = "DIEGO BRANDO"
local function diegoAlive(b)
	local h = b:FindFirstChildOfClass("Humanoid")
	return not h or h.Health > 0
end

-- หา DIEGO BRANDO ที่ "ยังมีชีวิต" (v19 เก็บตัวแรกที่เจอไว้ ถ้าตัวเก่าตายแล้วแต่ยังค้างในแมพ จะไม่เจอตัวใหม่เลย)
local function findDiego()
	local now = os.clock()
	if diegoRef and diegoRef.Parent and diegoAlive(diegoRef) then return diegoRef end
	if now - diegoAt < 0.5 then return (diegoRef and diegoRef.Parent) and diegoRef or nil end
	diegoAt = now
	local found, deadOne
	local function consider(b)
		if found or not b or not b:IsA("Model") or b.Name ~= DIEGO then return end
		if Players:GetPlayerFromCharacter(b) then return end -- ต้องเป็น NPC เท่านั้น
		if diegoAlive(b) then found = b else deadOne = deadOne or b end
	end
	local alive = workspace:FindFirstChild("Alive")
	if alive then
		for _, c in ipairs(alive:GetChildren()) do consider(c) end
	end
	if not found then
		for hum in pairs(mobHums) do
			if hum.Parent and hum.Parent.Name == DIEGO then consider(hum.Parent) end
		end
	end
	if not found then consider(workspace:FindFirstChild(DIEGO, true)) end
	diegoRef = found or deadOne
	return diegoRef
end

local NPC_NAMES = { "npc", "merchant", "shop", "vendor", "dialogue" }
local function findNearbyMobs(pos, range)
	local list = {}
	local kw = Config.Keyword ~= "" and Config.Keyword:lower() or nil
	for hum in pairs(mobHums) do
		local m = hum.Parent
		if m and m:IsA("Model") and hum.Health > 0 and not EXCLUDE[m.Name] and not Players:GetPlayerFromCharacter(m) then
			local hrp = GetHRP(m)
			if hrp and (hrp.Position - pos).Magnitude <= range then
				local lname = m.Name:lower()
				local skip = false
				for _, w in ipairs(NPC_NAMES) do
					if lname:find(w, 1, true) then skip = true break end
				end
				if not skip and kw and not lname:find(kw, 1, true) then skip = true end
				if not skip and m:FindFirstChildWhichIsA("ProximityPrompt", true) then skip = true end -- NPC/ร้านค้า
				if not skip then list[#list + 1] = m end
			end
		end
	end
	if Config.PrioritizeDiego then
		local dg = findDiego()
		if dg and GetHRP(dg) then
			local dh = dg:FindFirstChildOfClass("Humanoid")
			if not dh or dh.Health > 0 then
				local present = false
				for _, m in ipairs(list) do
					if m == dg then present = true break end
				end
				if not present then list[#list + 1] = dg end
			end
		end
	end
	return list
end

local function diegoDiagnose()
	print("[Kiro] ===== ตรวจ DIEGO BRANDO =====")
	print(string.format("สวิตช์: PrioritizeDiego=%s | FarmNearby=%s | AutoFight=%s | inRaid=%s | fightOn=%s | Target=%s",
		tostring(Config.PrioritizeDiego), tostring(Config.FarmNearby), tostring(Config.AutoFight),
		tostring(inRaid()), tostring(fightOn()), Target and Target:GetFullName() or "nil"))
	local me = GetHRP(LP.Character)
	local seen, n = {}, 0
	local function report(b)
		if seen[b] then return end
		seen[b] = true
		n = n + 1
		local hum = b:FindFirstChildOfClass("Humanoid")
		print(string.format("#%d %s | %s | เป็นตัวละครผู้เล่น=%s | Humanoid=%s",
			n, b:GetFullName(), b.ClassName, tostring(Players:GetPlayerFromCharacter(b) ~= nil),
			hum and string.format("HP %.0f/%.0f state=%s", hum.Health, hum.MaxHealth, tostring(hum:GetState())) or "ไม่มี"))
		for _, pn in ipairs({ "HumanoidRootPart", "Hitbox" }) do
			local p = b:FindFirstChild(pn)
			if p and p:IsA("BasePart") then
				print(string.format("   %s: pos=(%.0f, %.0f, %.0f) ห่างเรา=%s Anchored=%s Transparency=%.2f",
					pn, p.Position.X, p.Position.Y, p.Position.Z,
					me and string.format("%.0f", (p.Position - me.Position).Magnitude) or "?", tostring(p.Anchored), p.Transparency))
			else
				print("   " .. pn .. ": " .. (p and ("ไม่ใช่ BasePart (" .. p.ClassName .. ")") or "ไม่มี"))
			end
		end
		local used = GetHRP(b)
		print("   สคริปต์จะไปที่: " .. (used and used.Name or "ไม่เจอ part") .. " | มีชีวิต(ตามสคริปต์)=" .. tostring(diegoAlive(b)))
		local names = {}
		for i, c in ipairs(b:GetChildren()) do
			if i <= 30 then names[#names + 1] = c.Name .. "(" .. c.ClassName .. ")" end
		end
		print("   children: " .. table.concat(names, ", "))
	end
	for _, d in ipairs(workspace:GetDescendants()) do
		if d.Name == DIEGO and d:IsA("Model") then report(d) end
	end
	if n == 0 then print("ไม่พบโมเดลชื่อ DIEGO BRANDO ใน workspace เลย (ยังไม่เกิด / ชื่อไม่ตรง)") end
	local f = findDiego()
	print("findDiego() ได้:", f and f:GetFullName() or "nil")
end

local function getHum()
	local char = LP.Character
	return char and char:FindFirstChildOfClass("Humanoid")
end

local function getHPPercent()
	local hum = getHum()
	if not hum or hum.MaxHealth <= 0 then return 100 end
	return (hum.Health / hum.MaxHealth) * 100
end

local function shouldRetreat()
	if not Config.RetreatEnabled then
		isRetreating = false
		return false
	end
	local hpPct = getHPPercent()
	if hpPct < Config.RetreatHPPercent then
		isRetreating = true
	elseif isRetreating and hpPct >= (Config.RetreatHPPercent + Config.RetreatRecoverBuffer) then
		isRetreating = false
	end
	return isRetreating
end

local function isEnemy(m)
	if not m:IsA("Model") or EXCLUDE[m.Name] then return false end
	if Players:GetPlayerFromCharacter(m) then return false end
	if not GetHRP(m) then return false end
	local hum = m:FindFirstChildOfClass("Humanoid")
	if hum and hum.Health <= 0 then return false end
	if Config.Keyword ~= "" and not m.Name:lower():find(Config.Keyword:lower(), 1, true) then return false end
	return true
end

local function findEnemies()
	local list, seen = {}, {}
	local function add(m)
		if not seen[m] and isEnemy(m) then
			seen[m] = true
			list[#list + 1] = m
		end
	end
	for _, c in ipairs(workspace:GetChildren()) do add(c) end
	local alive = workspace:FindFirstChild("Alive")
	if alive then
		for _, c in ipairs(alive:GetChildren()) do add(c) end
	end
	local raids = workspace:FindFirstChild("Raids")
	if raids then
		for _, c in ipairs(raids:GetDescendants()) do
			if c:IsA("Model") then add(c) end
		end
	end
	return list
end

-- ================= เลือกเป้าหมาย (ทนเปลี่ยน Wave) =================
local lastName
task.spawn(function()
	while running do
		task.wait(0.25)
		if not fightOn() then
			Target = nil
			lastName = nil
		else
			local hrp = GetHRP(LP.Character)
			if hrp then
				local dgT = Config.PrioritizeDiego and findDiego() or nil
				if dgT and diegoAlive(dgT) and GetHRP(dgT) and Target ~= dgT then
					Target = dgT
					lastName = DIEGO
					print("[Kiro] เป้าหมายใหม่:", dgT:GetFullName(), "(DIEGO BRANDO มาก่อน)")
				end
				local curHRP = Target and Target.Parent and GetHRP(Target)
				local curHum = Target and Target:FindFirstChildOfClass("Humanoid")
				local curValid = curHRP and (not curHum or curHum.Health > 0)
					and ((curHRP.Position - hrp.Position).Magnitude <= (inRaid() and Config.ArenaRange or Config.FarmRange) or (Config.PrioritizeDiego and Target.Name == "DIEGO BRANDO"))

				if not curValid then
					local best, bestD
local range = inRaid() and Config.ArenaRange or Config.FarmRange
for _, m in ipairs(inRaid() and findEnemies() or findNearbyMobs(hrp.Position, range)) do
	local tHRP = GetHRP(m)
	if tHRP then
		local d = (tHRP.Position - hrp.Position).Magnitude
		if d <= range or (Config.PrioritizeDiego and m.Name == "DIEGO BRANDO") then
			-- โมเดลที่มี Humanoid มาก่อน (กันไปตีพร็อพ/NPC ที่ไม่ใช่มอน)
			local score = d
			if not m:FindFirstChildOfClass("Humanoid") then score = score + 10000 end
			if Config.PrioritizeDiego and m.Name == "DIEGO BRANDO" then score = score - 100000 end
			if not bestD or score < bestD then best, bestD = m, score end
		end
	end
end
Target = best
if not best then task.wait(0.25) end
					if best and best.Name ~= lastName then
						lastName = best.Name
						print("[Kiro] เป้าหมายใหม่:", best:GetFullName())
					end
				end
			end
		end
	end
end)

-- ================= ตรวจจับสกิลอันตราย (เบากว่าเดิม) =================
-- เดิมวน GetDescendants ของ workspace ทุกเฟรม -> ตอนนี้เก็บเฉพาะ part ที่น่าสงสัยไว้ล่วงหน้า
-- แล้วสแกนแค่ทุก ~0.06 วิ ร่วมกับ GetPartBoundsInRadius
local candidates = {}

local function nameIsDanger(lowerName)
	for _, kw in ipairs(DANGER_KEYWORDS) do
		if lowerName:find(kw, 1, true) then return true end
	end
	return false
end

local function considerPart(d)
	if candidates[d] or not d:IsA("BasePart") then return end
	if nameIsDanger(d.Name:lower()) or d.Material == Enum.Material.Neon or d.Transparency > 0.25 then
		candidates[d] = true
	end
end

task.spawn(function()
	local n = 0
	for _, d in ipairs(workspace:GetDescendants()) do
		if not running then return end
		considerPart(d)
		n = n + 1
		if n % 1500 == 0 then task.wait() end
	end
end)
track(workspace.DescendantAdded:Connect(function(d) task.defer(considerPart, d) end))
track(workspace.DescendantRemoving:Connect(function(d) candidates[d] = nil end))

local function isThreatPart(p)
	if not p.Parent or p.Transparency >= 0.95 then return false end
	local lowerName = p.Name:lower()
	for _, skip in ipairs(SAFE_NAME_SKIP) do
		if lowerName:find(skip, 1, true) then return false end
	end
	if LP.Character and p:IsDescendantOf(LP.Character) then return false end
-- ส่วนตัวของมอนที่เราตีอยู่ (สีแดง/นีออน) ไม่ใช่สกิล -> ไม่งั้นจะหลบรัวตลอด
if Target and p:IsDescendantOf(Target) and not nameIsDanger(lowerName) then return false end

if nameIsDanger(lowerName) then return true end
	if p.Material == Enum.Material.Neon or p.Transparency > 0.25 then
		local c = p.Color
		if c.R > 0.72 and c.G < 0.35 and c.B < 0.35 then return true end
	end
	return false
end

local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Exclude
overlap.MaxParts = 120

local nearby, lastNearby = {}, 0
local function refreshNearby(pPos)
	local now = os.clock()
	if now - lastNearby < 1.5 then return end
	lastNearby = now
	table.clear(nearby)
	for p in pairs(candidates) do
		if p.Parent then
			if (p.Position - pPos).Magnitude <= 350 then nearby[#nearby + 1] = p end
		else
			candidates[p] = nil
		end
	end
end

local function scanThreat(tHRP)
	local hrp = GetHRP(LP.Character)
	if not hrp then return false, nil end
	local r = Config.DodgeRadius
	local pPos = hrp.Position
	local tPos = tHRP and tHRP.Position

	-- 1) part ที่เก็บไว้ล่วงหน้า
		refreshNearby(pPos)
	for _, p in ipairs(nearby) do
		if p.Parent then
			local pos = p.Position
			local d = (pos - pPos).Magnitude
			if tPos then d = math.min(d, (pos - tPos).Magnitude) end
			if d <= r and isThreatPart(p) then return true, pos end
		end
	end

	-- 2) สำรอง: ค้นตามรัศมี (กันกรณี part ถูกเปลี่ยนสี/วัสดุทีหลัง)
	overlap.FilterDescendantsInstances = { LP.Character }
	local centers = { pPos }
	if tPos then centers[2] = tPos end
	for _, c in ipairs(centers) do
		for _, p in ipairs(workspace:GetPartBoundsInRadius(c, r, overlap)) do
			if isThreatPart(p) then return true, p.Position end
		end
	end
	return false, nil
end

local lastScan, lastThreat, lastThreatPos = 0, false, nil
local function getThreat(tHRP)
	local now = os.clock()
	if now - lastScan >= 0.06 then
		lastScan = now
		lastThreat, lastThreatPos = scanThreat(tHRP)
	end
	return lastThreat, lastThreatPos
end

-- ================= ตำแหน่ง + หลบ + หนี =================
-- ฟาร์มนอกดัน + เลือก "บน"/"ล่าง" = อยู่ตรงเหนือ/ใต้ตัวมอนเป๊ะ (ไม่เยื้องข้าง ไม่ถอยห่าง)
local function isPureFarm(mode)
	return not inRaid() and (mode == "บน" or mode == "ล่าง")
end

local function computeAnchor(hrp, tHRP, mode, sideSign, extraDist)
	local tp = tHRP.Position
	local flatLook = tHRP.CFrame.LookVector * Vector3.new(1, 0, 1)
	if flatLook.Magnitude < 0.1 then flatLook = Vector3.new(0, 0, 1) end
	flatLook = flatLook.Unit
	local flatRight = Vector3.new(-flatLook.Z, 0, flatLook.X) * sideSign

	local away = hrp.Position - tp
	local flatAway = Vector3.new(away.X, 0, away.Z)
	if flatAway.Magnitude < 0.5 then
		flatAway = -flatLook
	else
		flatAway = flatAway.Unit
	end

	local dist = math.max(Config.CombatDistance + (extraDist or 0), 0)
	local yOff, sideOff = 0, 0
	local radialDir = flatAway

	if mode == "บน" then
		yOff = Config.Hover
		sideOff = Config.SideOffset * 0.35
	elseif mode == "ล่าง" then
		yOff = -math.max(Config.Hover, 6)
		sideOff = Config.SideOffset * 0.35
	elseif mode == "ข้าง" then
		yOff = 2
		sideOff = math.max(Config.SideOffset, 6)
		radialDir = (flatAway * 0.4 + flatRight * 0.6).Unit
	elseif mode == "ล่าง+ข้าง" then
		yOff = -math.max(Config.Hover, 6)
		sideOff = math.max(Config.SideOffset, 6)
	else -- "บน+ข้าง"
		yOff = Config.Hover
		sideOff = math.max(Config.SideOffset, 6)
	end

	if isPureFarm(mode) then dist, sideOff = 0, 0 end
	return tp + (radialDir * dist) + (flatRight * sideOff) + Vector3.new(0, yOff, 0)
end

local function computeRetreatPos(hrp, tHRP)
	local tp = tHRP.Position
	local away = hrp.Position - tp
	local flatAway = Vector3.new(away.X, 0, away.Z)
	if flatAway.Magnitude < 0.5 then
		local look = tHRP.CFrame.LookVector * Vector3.new(1, 0, 1)
		flatAway = (look.Magnitude < 0.1) and Vector3.new(0, 0, -1) or (-look.Unit)
	else
		flatAway = flatAway.Unit
	end
	return tp + flatAway * Config.RetreatDistance + Vector3.new(0, Config.RetreatHeight, 0)
end

local lastSetPos -- ตำแหน่งล่าสุดที่สคริปต์สั่งตัวละคร (ไว้เทียบหา desync)
local lastSkillName, lastSkillAt = nil, 0 -- สกิลล่าสุดที่ใช้ (ไว้ดูว่าสกิลไหนทำให้ networkOwner เปลี่ยน)
local function moveTo(hrp, pos, lookAt)
	lastSetPos = pos
	hrp.AssemblyLinearVelocity = Vector3.zero
	local dir = lookAt - pos
	local up = (math.abs(dir.X) + math.abs(dir.Z) < 0.01) and Vector3.new(0, 0, -1) or Vector3.new(0, 1, 0)
	hrp.CFrame = CFrame.lookAt(pos, lookAt, up)
end

local function step()
	if not (fightOn() and Target and Target.Parent) then
		isRetreating = false
		holdPos = nil
		lastSetPos = nil
		return
	end
	local hum = getHum()
	if hum and hum.Health <= 0 then return end
	if os.clock() < externalUntil then return end
	local hrp = GetHRP(LP.Character)
	local tHRP = GetHRP(Target)
	if not (hrp and tHRP) then return end

	if shouldRetreat() then
		holdPos = nil
		moveTo(hrp, computeRetreatPos(hrp, tHRP), tHRP.Position)
		return
	end

	local mode = Config.PositionMode
	if not Config.HoldStill then holdPos = nil end

	if Config.DodgeEnabled and not isPureFarm(mode) then
		local threatened, threatPos = getThreat(tHRP)
		if threatened then
			local now = os.clock()
			local cooledDown = now - lastDodgeAt >= Config.DodgeCooldown
			-- โหมดนิ่ง: หลบครั้งเดียวต่อรอบ cooldown แล้วนิ่งที่จุดใหม่ / โหมดเดิม: คำนวณใหม่ทุกเฟรม
			if cooledDown or not Config.HoldStill or not holdPos then
				if cooledDown then
					lastDodgeAt = now
					dodgeSide = -dodgeSide
				end
				if mode == "บน" or mode == "ข้าง" then
					mode = "บน+ข้าง"
				elseif mode == "ล่าง" then
					mode = "ล่าง+ข้าง"
				end
				local pos = computeAnchor(hrp, tHRP, mode, dodgeSide, 8)
				if threatPos and (pos - threatPos).Magnitude < 8 then
					pos = pos + Vector3.new(0, Config.Hover * 0.5, 0)
				end
				if Config.HoldStill then
					holdPos, holdTarget = pos, Target
					holdDist = (pos - tHRP.Position).Magnitude
				else
					moveTo(hrp, pos, tHRP.Position)
					return
				end
			end
		end
	end

	if Config.HoldStill then
		local tp = tHRP.Position
		local needNew = (not holdPos) or holdTarget ~= Target
		if not needNew then
			local cur = (holdPos - tp).Magnitude
			if math.abs(cur - (holdDist or cur)) > Config.FollowTolerance then needNew = true end
			if not needNew and isPureFarm(mode) then
				local dx, dz = holdPos.X - tp.X, holdPos.Z - tp.Z
				if dx * dx + dz * dz > 9 then needNew = true end -- หลุดจากเหนือหัวเกิน 3 studs -> ตามไปใหม่
			end
		end
		if needNew then
			holdPos = computeAnchor(hrp, tHRP, mode, dodgeSide, 0)
			holdTarget = Target
			holdDist = (holdPos - tp).Magnitude
		end
		moveTo(hrp, holdPos, tp)
		return
	end

	moveTo(hrp, computeAnchor(hrp, tHRP, mode, dodgeSide, 0), tHRP.Position)
end

local lastErrAt = 0
track(RunService.Heartbeat:Connect(function()
	local ok, err = pcall(step)
	if not ok and os.clock() - lastErrAt > 5 then
		lastErrAt = os.clock()
		warn("[Kiro] step error:", err)
	end
end))

-- ================= เลือกสกิลตามเลข =================
-- เลขสกิล: อ่านจาก Attribute (SkillNumber ฯลฯ) หรือเลขในชื่อ Tool (เช่น "1. Blackhole", "Skill 3")
-- ถ้าไม่มีเลขในตัว Tool ใช้ลำดับที่เห็นครั้งแรกของ Tool ในกระเป๋า (1 = ตัวแรก)
local SKILL_NUM_ATTRS = { "SkillNumber", "SkillNum", "SkillNo", "SkillIndex", "Skill" }
local toolSeq, toolSeqN = {}, 0 -- ชื่อ Tool -> ลำดับที่เห็นครั้งแรก

local function explicitNumber(tool)
	for _, a in ipairs(SKILL_NUM_ATTRS) do
		local v = tool:GetAttribute(a)
		if type(v) == "number" then return v end
		if type(v) == "string" and tonumber(v) then return tonumber(v) end
	end
	local n = tool.Name:match("^%s*(%d+)%s*[%.%):%-]") or tool.Name:match("^%s*(%d+)%s+%a")
		or tool.Name:lower():match("skill%s*(%d+)")
	return n and tonumber(n) or nil
end

local function skillTools()
	local list = {}
	for _, c in ipairs({ LP:FindFirstChildOfClass("Backpack"), LP.Character }) do
		if c then
			for _, t in ipairs(c:GetChildren()) do
				if t:IsA("Tool") and not NOT_SKILL[t.Name] then
					if not toolSeq[t.Name] then
						toolSeqN = toolSeqN + 1
						toolSeq[t.Name] = toolSeqN
					end
					list[#list + 1] = t
				end
			end
		end
	end
	return list
end

-- คืนตาราง เลข -> ชื่อ Tool
local function numberedSkills()
	local tools = skillTools()
	local map, anyExplicit = {}, false
	for _, t in ipairs(tools) do
		local n = explicitNumber(t)
		if n then
			anyExplicit = true
			if not map[n] then map[n] = t.Name end
		end
	end
	if anyExplicit then return map end
	table.sort(tools, function(a, b) return toolSeq[a.Name] < toolSeq[b.Name] end)
	for i, t in ipairs(tools) do map[i] = t.Name end
	return map
end

local function selectedByNumber()
	local map = numberedSkills()
	local names = {}
	for n = 1, 9 do
		if NumSel[n] and map[n] then names[#names + 1] = map[n] end
	end
	return names
end

-- ================= วนใช้สกิล =================
local function findTool(name)
	local char = LP.Character
	local t = char and char:FindFirstChild(name)
	if t and t:IsA("Tool") then return t end
	local bp = LP:FindFirstChildOfClass("Backpack")
	t = bp and bp:FindFirstChild(name)
	if t and t:IsA("Tool") then return t end
end

-- ================= บอส: workspace.Map.Enemies.Boss =================
local function getBosses()
	local list = {}
	local map = workspace:FindFirstChild("Map")
	local enemies = map and map:FindFirstChild("Enemies")
	if not enemies then return list end
	local function add(m)
		if m:IsA("Model") and not Players:GetPlayerFromCharacter(m)
			and (GetHRP(m) or m:FindFirstChildWhichIsA("BasePart", true)) then
			list[#list + 1] = m
			return true
		end
		return false
	end
	for _, c in ipairs(enemies:GetChildren()) do
		if c.Name == "Boss" then
			-- Boss อาจเป็นตัวบอสเอง หรือเป็นโฟลเดอร์/โมเดลที่ห่อบอสหลายตัว
			local inner = false
			for _, d in ipairs(c:GetChildren()) do
				if d:IsA("Model") and d:FindFirstChildOfClass("Humanoid") then inner = add(d) or inner end
			end
			if not inner then add(c) end
		end
	end
	return list
end

-- ================= ล็อกสกิลใส่มอน + ดักหน้า (ไม่เล็งผู้เล่น) =================
local AimLock = (function()
	local BIND = "KiroAimLock"
	local M = {
		On = false,
		ProjectileSpeed = 150, -- ความเร็วกระสุน (studs/วิ) 0 = สกิลโดนทันที ไม่ต้องคิดเวลาเดินทาง
		CastDelay = 0,         -- เวลาง้างก่อนสกิลออก (วินาที)
		Hold = 0.35,           -- ล็อกกล้องค้างไว้หลังกดสกิล
		Range = 200,
		FaceTarget = true,
	}
	local token = 0
	local savedCam

	local function isMob(m)
		if not (m and m.Parent) then return false end
		if Players:GetPlayerFromCharacter(m) then return false end
		local hum = m:FindFirstChildOfClass("Humanoid")
		if hum and hum.Health <= 0 then return false end
		return GetHRP(m) ~= nil
	end

	local function pickMob(pos)
		if Target and isMob(Target) then return Target end
		local best, bestD
		for _, list in ipairs({ findNearbyMobs(pos, M.Range), findEnemies(), getBosses() }) do
			for _, m in ipairs(list) do
				if isMob(m) then
					local d = (GetHRP(m).Position - pos).Magnitude
					if d <= M.Range and (not bestD or d < bestD) then best, bestD = m, d end
				end
			end
		end
		return best
	end

	local function predict(origin, part, vel)
		local pos = part.Position + vel * M.CastDelay
		if M.ProjectileSpeed <= 0 then return pos end
		local t = (pos - origin).Magnitude / M.ProjectileSpeed
		for _ = 1, 2 do
			t = (pos + vel * t - origin).Magnitude / M.ProjectileSpeed
		end
		return pos + vel * t
	end

	local function release()
		pcall(function() RunService:UnbindFromRenderStep(BIND) end)
		if savedCam and workspace.CurrentCamera then workspace.CurrentCamera.CFrame = savedCam end
		savedCam = nil
	end

	function M.activate(tool)
		local hrp = GetHRP(LP.Character)
		local mob = M.On and hrp and pickMob(hrp.Position)
		local part = mob and GetHRP(mob)
		if not part then
			tool:Activate()
			return
		end

		-- วัดความเร็วมอนจากตำแหน่งจริง (ใช้แทนเมื่อ AssemblyLinearVelocity เป็น 0)
		local p0, t0v = part.Position, os.clock()
		task.wait(0.08)
		if not (part.Parent and tool.Parent) then return end
		local measured = (part.Position - p0) / math.max(os.clock() - t0v, 0.001)

		release()
		token = token + 1
		local myToken = token
		local camera = workspace.CurrentCamera
		local mouse = LP:GetMouse()
		savedCam = camera.CFrame
		local screenDir = savedCam:VectorToObjectSpace(camera:ScreenPointToRay(mouse.X, mouse.Y).Direction)

		RunService:BindToRenderStep(BIND, Enum.RenderPriority.Camera.Value + 1, function()
			local h = GetHRP(LP.Character)
			if not (h and part.Parent) then return end
			local vel = part.AssemblyLinearVelocity
			if vel.Magnitude < 0.5 then vel = measured end
			local aim = predict(h.Position, part, vel)
			if M.FaceTarget then
				local flat = Vector3.new(aim.X, h.Position.Y, aim.Z)
				if (flat - h.Position).Magnitude > 0.5 then h.CFrame = CFrame.lookAt(h.Position, flat) end
			end
			-- หมุนกล้องให้จุดดักหน้าอยู่ตรงตำแหน่งเมาส์/นิ้วพอดี (Mouse.Hit จะชี้ที่จุดนั้น)
			local camPos = h.Position:Lerp(aim, 0.35)
			local rot = CFrame.lookAt(Vector3.zero, aim - camPos) * CFrame.lookAt(Vector3.zero, screenDir):Inverse()
			camera.CFrame = CFrame.new(camPos) * rot
		end)

		RunService.RenderStepped:Wait()
		RunService.RenderStepped:Wait()
		pcall(function() tool:Activate() end)
		task.delay(M.Hold, function()
			if token == myToken then release() end
		end)
	end

	function M.stop()
		M.On = false
		token = token + 1
		release()
	end

	return M
end)()

-- ================= ESP ผู้เล่น + บอส (ชื่อ / เลือด / ระยะ) =================
local UnitESP = (function()
	local M = { Players = false, Boss = false, MaxDist = 2000 }
	local tags = {} -- [model] = { gui, label, hl }
	local holder

	local function getHolder()
		if holder and holder.Parent then return holder end
		holder = Instance.new("Folder")
		holder.Name = "KiroUnitESP"
		holder.Parent = LP:WaitForChild("PlayerGui")
		return holder
	end

	local function remove(m)
		local e = tags[m]
		if not e then return end
		if e.gui then e.gui:Destroy() end
		if e.hl then e.hl:Destroy() end
		tags[m] = nil
	end

	local function healthOf(m)
		local hum = m:FindFirstChildOfClass("Humanoid")
		if hum then return hum.Health, hum.MaxHealth end
		for _, key in ipairs({ "Health", "HP" }) do
			local v = m:GetAttribute(key)
			if type(v) == "number" then return v, m:GetAttribute("Max" .. key) end
			local o = m:FindFirstChild(key)
			if o and (o:IsA("NumberValue") or o:IsA("IntValue")) then
				local mx = m:FindFirstChild("Max" .. key)
				return o.Value, mx and mx.Value
			end
		end
	end

	local function show(m, title, color, origin)
		local part = GetHRP(m) or m:FindFirstChildWhichIsA("BasePart", true)
		if not part then return false end
		local dist = origin and (part.Position - origin).Magnitude or 0
		if dist > M.MaxDist then return false end
		local e = tags[m]
		if not e or not e.gui.Parent then
			remove(m)
			local gui = Instance.new("BillboardGui")
			gui.Adornee = part
			gui.AlwaysOnTop = true
			gui.Size = UDim2.fromOffset(200, 34)
			gui.StudsOffset = Vector3.new(0, 4, 0)
			local label = Instance.new("TextLabel")
			label.Size = UDim2.fromScale(1, 1)
			label.BackgroundTransparency = 1
			label.Font = Enum.Font.GothamBold
			label.TextSize = 13
			label.TextStrokeTransparency = 0.2
			label.Parent = gui
			gui.Parent = getHolder()
			local hl = Instance.new("Highlight")
			hl.FillColor = color
			hl.OutlineColor = color
			hl.FillTransparency = 0.75
			hl.Adornee = m
			hl.Parent = getHolder()
			e = { gui = gui, label = label, hl = hl }
			tags[m] = e
		end
		e.gui.Adornee = part
		e.label.TextColor3 = color
		local hp, maxHp = healthOf(m)
		local hpText = "HP ?"
		if hp then
			if type(maxHp) == "number" and maxHp > 0 then
				hpText = string.format("HP %d/%d (%d%%)", math.floor(hp), math.floor(maxHp), math.floor(hp / maxHp * 100))
			else
				hpText = "HP " .. math.floor(hp)
			end
		end
		e.label.Text = string.format("%s [%dm]\n%s", title, math.floor(dist), hpText)
		return true
	end

	task.spawn(function()
		while running do
			task.wait(0.25)
			local seen = {}
			local hrp = GetHRP(LP.Character)
			local origin = hrp and hrp.Position
			if M.Boss then
				for _, m in ipairs(getBosses()) do
					local hum = m:FindFirstChildOfClass("Humanoid")
					local name = (hum and hum.DisplayName ~= "" and hum.DisplayName) or m.Name
					if show(m, "[BOSS] " .. name, Color3.fromRGB(255, 70, 70), origin) then seen[m] = true end
				end
			end
			if M.Players then
				for _, p in ipairs(Players:GetPlayers()) do
					local c = p ~= LP and p.Character
					if c and not seen[c] and show(c, p.DisplayName, Color3.fromRGB(90, 200, 255), origin) then seen[c] = true end
				end
			end
			for m in pairs(tags) do
				if not seen[m] then remove(m) end
			end
		end
	end)

	function M.stop()
		M.Players, M.Boss = false, false
		for m in pairs(tags) do remove(m) end
		if holder then holder:Destroy() holder = nil end
	end

	return M
end)()

local function useTool(name)
	local char = LP.Character
	local hum = getHum()
	local tool = findTool(name)
	if not (hum and tool) then return end
	if tool.Parent ~= char then
		pcall(function() hum:EquipTool(tool) end)
		task.wait(0.08)
	end
	if tool.Parent == char then
		pcall(AimLock.activate, tool)
		lastSkillName, lastSkillAt = name, os.clock()
	end
end

task.spawn(function()
	local i = 0
	while running do
		task.wait(Config.SkillDelay)
		if fightOn() and Config.UseSkills and not isRetreating and Target and Target.Parent then
			local names = {}
			if Config.SkillByNumber then
				names = selectedByNumber()
			else
				for _, n in ipairs(SkillOrder) do
					if Skills[n] then names[#names + 1] = n end
				end
			end
			if #names > 0 then
				i = i % #names + 1
				useTool(names[i])
			end
		end
	end
end)

-- ================= LOG ปุ่ม & สถานะห้อง =================
local clickLog = {}
local function logC(line)
	clickLog[#clickLog + 1] = string.format("[%.1fs] %s", os.clock() - t0, line)
	if #clickLog > 400 then table.remove(clickLog, 1) end
	print("[Kiro]", line)
end

local watched = setmetatable({}, { __mode = "k" })
local function watchBtn(b)
	if watched[b] or not (b:IsA("TextButton") or b:IsA("ImageButton")) then return end
	watched[b] = true
	b.Activated:Connect(function()
		if not running then return end
		logC("กดปุ่ม: " .. b:GetFullName() .. " | text=" .. (b:IsA("TextButton") and b.Text or ""))
	end)
end

local pg = LP:WaitForChild("PlayerGui")
for _, d in ipairs(pg:GetDescendants()) do watchBtn(d) end
track(pg.DescendantAdded:Connect(watchBtn))

track(LP.AttributeChanged:Connect(function(a)
	if a:find("Raid") then
		logC("แอตทริบิวต์ " .. a .. " = " .. tostring(LP:GetAttribute(a)))
	end
end))

pcall(function()
	local st = RS.RaidShared.Remotes.State
	track(st.OnClientEvent:Connect(function(kind, data)
		if kind == "Room" then
			logC("Room: " .. (type(data) == "table" and (
				"state=" .. tostring(data.state)
				.. " raid=" .. tostring(data.raid)
				.. " diff=" .. tostring(data.diff)
				.. " countdown=" .. tostring(data.countdown)
			) or "nil"))
		else
			logC("State: " .. tostring(kind))
		end
	end))
end)

-- ================= ช่วยกด Sans =================
local function talkToSans()
	local sans = workspace:FindFirstChild("RaidSans")
	local prompt = sans and sans:FindFirstChildWhichIsA("ProximityPrompt", true)
	if not prompt then warn("[Kiro] ไม่พบ Workspace.RaidSans") return end
	pcall(function() prompt.HoldDuration = 0 end)
	if type(fireproximityprompt) == "function" then
		pcall(fireproximityprompt, prompt)
	else
		pcall(function()
			prompt:InputHoldBegin()
			task.wait(0.1)
			prompt:InputHoldEnd()
		end)
	end
	print("[Kiro] กด Sans แล้ว")
end

-- ================= รายชื่อสกิล =================
local skillValues, seen = {}, {}
local function addSkill(n)
	if not seen[n] and not NOT_SKILL[n] then
		seen[n] = true
		skillValues[#skillValues + 1] = n
	end
end

local function refreshSkills()
	skillTools()
	for _, n in ipairs(DEFAULT_SKILLS) do addSkill(n) end
	for _, n in ipairs(Config.SkillList) do addSkill(n) end
	local containers = {}
local bp = LP:FindFirstChildOfClass("Backpack")
if bp then containers[#containers + 1] = bp end
if LP.Character then containers[#containers + 1] = LP.Character end
for _, c in ipairs(containers) do
	for _, t in ipairs(c:GetChildren()) do
		if t:IsA("Tool") then addSkill(t.Name) end
	end
end
	SkillOrder = skillValues
end
refreshSkills()
track(LP.ChildAdded:Connect(function(c)
	if c:IsA("Backpack") then
		task.wait(0.5)
		refreshSkills()
	end
end))
track(LP.CharacterAdded:Connect(function()
	task.wait(1)
	refreshSkills()
end))

-- ================= MISC (ความเร็ววิ่ง / กระโดด) =================
local Misc = { SpeedOn = false, Speed = 50, JumpOn = false, Jump = 100 }
local origSpeed, origJump, origJumpH

local function restoreMisc()
	local hum = getHum()
	if hum then
		if origSpeed then hum.WalkSpeed = origSpeed end
		if origJump then hum.JumpPower = origJump end
		if origJumpH then hum.JumpHeight = origJumpH end
	end
	origSpeed, origJump, origJumpH = nil, nil, nil
end

track(RunService.Heartbeat:Connect(function()
	local hum = getHum()
	if not hum then return end
	if Misc.SpeedOn then
		if not origSpeed then origSpeed = hum.WalkSpeed end
		if hum.WalkSpeed ~= Misc.Speed then hum.WalkSpeed = Misc.Speed end
	elseif origSpeed then
		hum.WalkSpeed = origSpeed
		origSpeed = nil
	end
	if Misc.JumpOn then
		if hum.UseJumpPower then
			if not origJump then origJump = hum.JumpPower end
			if hum.JumpPower ~= Misc.Jump then hum.JumpPower = Misc.Jump end
		else
			if not origJumpH then origJumpH = hum.JumpHeight end
			hum.JumpHeight = Misc.Jump * 0.144 -- JumpPower 50 ~ JumpHeight 7.2
		end
	else
		if origJump then hum.JumpPower = origJump origJump = nil end
		if origJumpH then hum.JumpHeight = origJumpH origJumpH = nil end
	end
end))

-- ================= กันล้ม/กันสตั๊น + ตรวจ desync ตอนต่อสู้ =================
Misc.AntiRagdoll = true
Misc.DebugDesync = false
local ragdollFixed = setmetatable({}, { __mode = "k" })
local lastDesyncPrint, driftCount, lastOwner = 0, 0, nil
local BAD_STATES = { Enum.HumanoidStateType.FallingDown, Enum.HumanoidStateType.Ragdoll }

local function setRagdollStates(hum, enabled)
	for _, st in ipairs(BAD_STATES) do
		pcall(function() hum:SetStateEnabled(st, enabled) end)
	end
end

local function restoreAntiRagdoll()
	for hum in pairs(ragdollFixed) do
		if hum.Parent then setRagdollStates(hum, true) end
		ragdollFixed[hum] = nil
	end
end

-- Stepped = ก่อนฟิสิกส์ของเฟรมถัดไป: ตอนนี้ตำแหน่งตัวละครควรเท่ากับที่เราตั้งไว้ตอน Heartbeat
-- ถ้าไม่เท่า แปลว่ามีอะไรขยับตัวเรา (เซิร์ฟเวอร์ดีด / ท่าตีของมอน / สถานะล้ม)
track(RunService.Stepped:Connect(function()
	local hum = getHum()
	local active = fightOn() and hum ~= nil
	if hum then
		if active and Misc.AntiRagdoll then
			if not ragdollFixed[hum] then
				ragdollFixed[hum] = true
				setRagdollStates(hum, false)
			end
			if hum.PlatformStand then hum.PlatformStand = false end
		elseif ragdollFixed[hum] then
			ragdollFixed[hum] = nil
			setRagdollStates(hum, true)
		end
	end

	if not (Misc.DebugDesync and active and lastSetPos) then return end
	if os.clock() < externalUntil then return end -- ตัวเก็บของกำลังวาร์ปอยู่ ไม่นับ
	local hrp = GetHRP(LP.Character)
	if not hrp then return end
	local drift = (hrp.Position - lastSetPos).Magnitude
	local owner = "?"
	if type(isnetworkowner) == "function" then
		local ok, v = pcall(isnetworkowner, hrp)
		if ok then owner = tostring(v) end
	end
	if owner ~= lastOwner then
		if lastOwner ~= nil then
			local ra = "?"
			pcall(function() ra = string.format("%.2f", hrp.ReceiveAge) end)
			print(string.format("[Kiro] networkOwner %s -> %s | สกิลล่าสุด=%s (%.1f วิก่อน) | Anchored=%s | ReceiveAge=%s | state=%s",
				lastOwner, owner, tostring(lastSkillName), os.clock() - lastSkillAt, tostring(hrp.Anchored), ra, tostring(hum:GetState())))
		end
		lastOwner = owner
	end
	if drift > 4 or owner == "false" then
		driftCount = driftCount + 1
		if os.clock() - lastDesyncPrint > 1 then
			lastDesyncPrint = os.clock()
			print(string.format("[Kiro] desync? ห่างจากที่สั่ง=%.1f studs | state=%s | networkOwner=%s | สกิลล่าสุด=%s (%.1f วิก่อน) | ครั้งที่=%d",
				drift, tostring(hum:GetState()), owner, tostring(lastSkillName), os.clock() - lastSkillAt, driftCount))
		end
	end
end))

-- ================= INSTANT PROMPT (กดทีเดียวติด ไม่ต้องกดค้าง) =================
-- ตั้ง HoldDuration = 0 ให้ ProximityPrompt ทุกอัน (ของเดิม + ที่เกิดใหม่) และกวาดซ้ำทุก 0.25 วิ กันเกมตั้งกลับ
Misc.InstantPrompt = false
local promptSet = setmetatable({}, { __mode = "k" })  -- prompt ที่รู้จัก
local origHold = setmetatable({}, { __mode = "k" })   -- ค่า HoldDuration เดิม (ไว้คืนตอนปิด)
local promptHooked = false

local function zeroPrompt(p)
	if p.HoldDuration ~= 0 then
		if origHold[p] == nil then origHold[p] = p.HoldDuration end
		p.HoldDuration = 0
	end
end

local function setInstantPrompt(v)
	Misc.InstantPrompt = v and true or false
	if Misc.InstantPrompt then
		if not promptHooked then
			promptHooked = true
			track(workspace.DescendantAdded:Connect(function(d)
				if d:IsA("ProximityPrompt") then
					promptSet[d] = true
					if Misc.InstantPrompt then pcall(zeroPrompt, d) end
				end
			end))
			task.spawn(function()
				local n = 0
				for _, d in ipairs(workspace:GetDescendants()) do
					if not running then return end
					if d:IsA("ProximityPrompt") then promptSet[d] = true end
					n = n + 1
					if n % 4000 == 0 then task.wait() end
				end
			end)
		end
	else
		for p, v in pairs(origHold) do
			if p.Parent then pcall(function() p.HoldDuration = v end) end
			origHold[p] = nil
		end
	end
end

task.spawn(function()
	while running do
		task.wait(0.25)
		if Misc.InstantPrompt then
			for p in pairs(promptSet) do
				if p.Parent then pcall(zeroPrompt, p) else promptSet[p] = nil end
			end
		end
	end
end)

-- ================= COLLECTOR MODULE (Capsule + Presents) =================
local Collector = (function()
	local PathfindingService = game:GetService("PathfindingService")
	local M = {}
	local ALL_LABEL = "ทั้งหมด (All)"

	local CC = {
		AutoCapsule = false,
		AutoPresents = false,
		AutoDrops = false,
		AutoItems = false,
		AutoCursed = false,        -- โหมด Misc: เก็บเฉพาะ Cursed Present
		CursedRange = 1000,        -- ระยะเก็บ Cursed Present (studs)
		CollectItems = false,      -- เก็บไอเทมอื่นทั้งหมด (ที่ไม่ใช่ Capsule/Present/Soul/Rune)
		TrapMinHP = 40,           -- ไม่เก็บ Cursed Present (กับดักโดนดาเมจ) ถ้าเลือดต่ำกว่ากี่ %
		DebugSkip = false,        -- log ตอนเก็บของไม่ติด (ดูใน F9)
		ItemsWide = false,         -- โหมดกว้าง: เก็บทุก Prompt ที่ไม่ใช่ NPC/ร้าน/ประตู (ใช้เมื่อโหมดปกติไม่เจอของ)
		ItemsMapWide = true,       -- ไอเทมอื่น: ไม่จำกัดระยะ (ทั้งแมพ)
		CollectAllDrops = true,
		DropsInRaid = true,        -- เก็บของทุกชนิด (Capsule/Present/Soul/Rune) ระหว่าง Auto Raid
		RaidPickupRange = 80,      -- ระหว่างดัน เก็บเฉพาะของที่อยู่ห่างมอนไม่เกินกี่ studs
		Mode = "วาร์ป",            -- "วาร์ป" | "เดิน"
		CollectAll = true,
		CollectAllPresents = true,
		MaxRange = 1000,
		WarpStay = 0.9,
		FireEvery = 1,
		BatchRadius = 8,
		SkipSeconds = 10,
		ReturnHome = true,

		ESPOn = false,
		ESPPresents = false,
		ESPOnlySelected = false,
		ESPMaxDist = 500,
	}

	local CAPSULE_TYPES = {
		"Common Capsule", "Better Capsule", "Rare Capsule", "Epic Capsule",
		"Exotic Capsule", "Legendary Capsule", "Godly Capsule", "ULTIMATE Capsule.",
	}
	local PRESENT_TYPES = {
		"Legendary Present", "Rare Present", "Normal Present", "Coloured Present", "Winter Present", "Cursed Present",
	}

	local function keywordOf(name)
		return (name:lower():gsub("capsule", ""):gsub("present", ""):gsub("[%p%s]", ""))
	end

	local EnabledKeywords = {}
	local EnabledPresentTypes = {}
	local EnabledDropTypes = {}
	local DROP_TYPES = { "Soul", "Rune" }
	local AutoCollect = false
	local Everything = false

	local runToken = 0
	local Current
	local homeCF, didWarp = nil, false

	-- ถ้า Auto Raid กำลังคุมตัวละครอยู่ ให้ตัวเก็บของหยุดรอ (ไม่งั้นวาร์ปแย่งกัน)
	local function raidBusy() return fightOn() and (inRaid() or Target ~= nil) end
	local busy = raidBusy
	local function anyOn() return CC.AutoCapsule or CC.AutoPresents or CC.AutoDrops or CC.AutoItems or CC.AutoCursed end
	local function warpOn(t) return running and anyOn() and CC.Mode == "วาร์ป" and t == runToken end
	local function walkOn(t) return running and anyOn() and CC.Mode == "เดิน" and t == runToken end

	-- ================= HELPERS =================
	local function partOf(o)
		if not o then return nil end
		if o:IsA("BasePart") then return o end
		if o:IsA("Attachment") then return o.Parent end
		return o:FindFirstChildWhichIsA("BasePart", true)
	end

	local function hasAny(s, list)
		s = s:lower()
		for _, w in ipairs(list) do
			if s:find(w, 1, true) then return true end
		end
		return false
	end

	local function flatten(s)
		return (s:lower():gsub("[%s%p]", ""))
	end

	local function stopMoving()
		local char = LP.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		local hrp = GetHRP(char)
		if hum and hrp then
			pcall(function()
				hum:Move(Vector3.zero)
				hum:MoveTo(hrp.Position)
			end)
		end
	end

	local ConfiguredPrompts = setmetatable({}, { __mode = "k" })
	local function firePrompt(p)
		if not ConfiguredPrompts[p] then
			ConfiguredPrompts[p] = true
			pcall(function()
				p.HoldDuration = 0
				p.RequiresLineOfSight = false
			end)
		end
		if type(fireproximityprompt) == "function" then
			pcall(fireproximityprompt, p)
		else
			task.spawn(function()
				pcall(function()
					p:InputHoldBegin()
					task.wait(0.05)
					p:InputHoldEnd()
				end)
			end)
		end
	end

	-- นับการเปลี่ยนของกระเป๋าเฉพาะของที่ชื่อ capsule/present
	local bagChange = 0
	local hookedBags = setmetatable({}, { __mode = "k" })
	local function isLoot(inst)
		local n = inst.Name:lower()
		return n:find("capsule", 1, true) ~= nil or n:find("present", 1, true) ~= nil
			or n:find("soul", 1, true) ~= nil or n:find("rune", 1, true) ~= nil
	end
	local function hookBag(container)
		if not container or hookedBags[container] then return end
		hookedBags[container] = true
		track(container.ChildAdded:Connect(function(c) if isLoot(c) then bagChange = bagChange + 1 end end))
		track(container.ChildRemoved:Connect(function(c) if isLoot(c) then bagChange = bagChange + 1 end end))
	end
	hookBag(LP:FindFirstChildOfClass("Backpack"))
	hookBag(LP.Character)
	-- Backpack ถูกสร้างใหม่ทุกครั้งที่เกิดใหม่ -> ผูกผ่าน Player
	track(LP.ChildAdded:Connect(function(c) if c:IsA("Backpack") then hookBag(c) end end))
	track(LP.CharacterAdded:Connect(function(c) hookBag(c) end))

	local function walkTo(pos, timeout, stopDist, isOn)
		local char = LP.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		local hrp = GetHRP(char)
		if not (hum and hrp) then return false end
		local path = PathfindingService:CreatePath({ AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = true, AgentCanClimb = true })
		local t0 = os.clock()
		while os.clock() - t0 < timeout do
			if not isOn() then stopMoving() return false end
			if not hrp.Parent then return false end -- ตายระหว่างเดิน
			if (hrp.Position - pos).Magnitude <= stopDist then return true end
			local ok = pcall(function() path:ComputeAsync(hrp.Position, pos) end)
			if ok and path.Status == Enum.PathStatus.Success then
				for i, wp in ipairs(path:GetWaypoints()) do
					if i > 1 then
						if not isOn() then stopMoving() return false end
						if wp.Action == Enum.PathWaypointAction.Jump then hum.Jump = true end
						hum:MoveTo(wp.Position)
						local t1 = os.clock()
						while os.clock() - t1 < 2
							and (Vector3.new(wp.Position.X, hrp.Position.Y, wp.Position.Z) - hrp.Position).Magnitude > 3.5 do
							if not isOn() or not hrp.Parent then stopMoving() return false end
							task.wait(0.05)
						end
						if (hrp.Position - pos).Magnitude <= stopDist or os.clock() - t0 > timeout then break end
					end
				end
			else
				hum:MoveTo(pos)
				task.wait(0.3)
			end
		end
		return hrp.Parent ~= nil and (hrp.Position - pos).Magnitude <= stopDist
	end

	-- ================= ITEM CACHE =================
	local Items = {} -- [key] = item

	-- ของตั้งโชว์ ห้ามเก็บ (ตรงเส้นทางแบบ substring, ตัวพิมพ์เล็ก) -- เพิ่มเส้นทางอื่นในลิสต์นี้ได้
	local BLOCK_PATHS = { "map.bmroom.shopspawner" }
	local function pathBlocked(inst)
		if not inst then return false end
		local full = inst:GetFullName():lower()
		for _, bp in ipairs(BLOCK_PATHS) do
			if full:find(bp, 1, true) then return true end
		end
		return false
	end
	-- ทุกครั้งที่มีใครพยายามลงทะเบียนรายการ ถ้าชิ้น/ปุ่มอยู่ในเส้นทางต้องห้าม จะถูกทิ้งทันที
	setmetatable(Items, {
		__newindex = function(t, k, v)
			if type(v) == "table" and (pathBlocked(v.part) or pathBlocked(v.obj)) then return end
			rawset(t, k, v)
		end,
	})
	local skipUntil = {}

	local BAD_PATH = { "portal", "e404", "statue", "npc", "merchant", "dialogue" }
	local BAD_TEXT = { "buy", "purchase", "ซื้อ", "shop", "robux", "roll", "spin", "trade" }

	local function isInteract(d)
		return d:IsA("ProximityPrompt") or d:IsA("ClickDetector") or d:IsA("TouchTransmitter")
	end

	local function classifyCapsule(d)
		if not d:IsDescendantOf(workspace) then return nil end
		if d:IsA("ProximityPrompt") and hasAny(d.ActionText .. " " .. d.ObjectText, BAD_TEXT) then
			return nil
		end
		local owner, a, n = nil, d.Parent, 0
		while a and a ~= workspace and a ~= game do
			if a:IsA("Tool") then return nil end
			if a:IsA("Model") and (a:FindFirstChildOfClass("Humanoid") or Players:GetPlayerFromCharacter(a)) then
				return nil
			end
			n = n + 1
			if n <= 4 then
				if hasAny(a.Name, BAD_PATH) then return nil end
				if not owner and a.Name:lower():find("capsule", 1, true) then owner = a end
			end
			a = a.Parent
		end
		if not owner and d:IsA("ProximityPrompt") and (d.ObjectText .. " " .. d.ActionText):lower():find("capsule", 1, true) then
			owner = d.Parent
		end
		return owner
	end

	local function capsuleSel(it)
		if CC.CollectAll then return true end
		for kw in pairs(EnabledKeywords) do
			if it.flat:find(kw, 1, true) then return true end
		end
		return false
	end

	local function presentSel(it)
		if CC.CollectAllPresents then return true end
		return EnabledPresentTypes[it.label] == true
	end

	local function dropSel(it)
		if CC.CollectAllDrops or CC.CollectItems then return true end
		return EnabledDropTypes[it.label] == true
	end

	local function recomputeSel()
		for _, it in pairs(Items) do
			if it.isItem then it.sel = true
			elseif it.isDrop then it.sel = dropSel(it)
			elseif it.isPresent then it.sel = presentSel(it)
			else it.sel = capsuleSel(it) end
		end
	end

	local function addCapsule(d)
		if Items[d] then return end
		local owner = classifyCapsule(d)
		if not owner then return end
		local kind = d:IsA("ProximityPrompt") and "prompt" or (d:IsA("ClickDetector") and "click" or "touch")
		local part = (kind == "touch") and d.Parent or partOf(d.Parent)
		if not (part and part:IsA("BasePart")) then return end

		local parts = { owner.Name }
		local a, n = part, 0
		while a and a ~= workspace and n < 4 do
			parts[#parts + 1] = a.Name
			for k, v in pairs(a:GetAttributes()) do parts[#parts + 1] = tostring(k) .. tostring(v) end
			a, n = a.Parent, n + 1
		end
		if d:IsA("ProximityPrompt") then parts[#parts + 1] = d.ObjectText .. " " .. d.ActionText end

		local it = { kind = kind, obj = d, key = d, part = part, owner = owner, isPresent = false,
			flat = flatten(table.concat(parts, " ")) }
		it.sel = capsuleSel(it)
		Items[d] = it
	end

	-- ---- Soul / Rune (จาก log: Workspace.SoulDrop, Workspace.BasicRune; ปุ่ม "Pick Up") ----
	local function isBadContext(d, allowTool)
		local a, n = d.Parent, 0
		while a and a ~= workspace and a ~= game do
			if a:IsA("Tool") and not allowTool then return true end
			if a:IsA("Model") and (a:FindFirstChildOfClass("Humanoid") or Players:GetPlayerFromCharacter(a)) then return true end
			n = n + 1
			if n <= 4 and hasAny(a.Name, BAD_PATH) then return true end
			a = a.Parent
		end
		return false
	end

	local function dropLabelOf(d)
		local p = d.Parent
		local text = ((p and p.Name or "") .. " " .. d.ObjectText .. " " .. d.ActionText):lower()
		if text:find("soul", 1, true) then return "Soul" end
		if text:find("rune", 1, true) then return "Rune" end
		return nil
	end

	local function addDrop(d)
		if not d:IsA("ProximityPrompt") then return false end
		if Items[d] then return true end
		if not d:IsDescendantOf(workspace) then return false end
		if not d.ActionText:lower():find("pick", 1, true) then return false end
		local label = dropLabelOf(d)
		if not label then return false end
		if hasAny(d.ActionText .. " " .. d.ObjectText, BAD_TEXT) or isBadContext(d) then return false end
		local part = partOf(d.Parent)
		if not part then return false end
		local it = { kind = "prompt", obj = d, key = d, part = part, owner = d.Parent,
			isPresent = false, isDrop = true, label = label, flat = flatten(label) }
		it.sel = dropSel(it)
		Items[d] = it
		return true
	end

	-- ---- Presents ----
	local function getMapFolder()
		return workspace:FindFirstChild("Map")
	end

	local function detectPresentLabel(o)
		local map = getMapFolder()
		if not map or not o:IsDescendantOf(map) then return nil end
		local full = o:GetFullName():lower()
		local flatFull = flatten(full)
		for _, pType in ipairs(PRESENT_TYPES) do
			if full:find(pType:lower(), 1, true) or flatFull:find(flatten(pType), 1, true) then return pType end
		end
		if full:find("wintermarkers.presents", 1, true) then return "Winter Present" end
		if o.Parent and o.Parent.Name == "Zalgo" and isInteract(o) then return "Winter Present" end
		return nil
	end

	local function addPresent(obj, label)
		if Items[obj] then
			Items[obj].label = label
			Items[obj].trap = tostring(label):lower():find("cursed", 1, true) ~= nil
			return
		end
		local kind, part, promptObj = "touch", nil, nil
		if obj:IsA("ProximityPrompt") then
			kind, promptObj, part = "prompt", obj, partOf(obj.Parent)
		elseif obj:IsA("ClickDetector") then
			kind, promptObj, part = "click", obj, partOf(obj.Parent)
		elseif obj:IsA("TouchTransmitter") then
			kind, part = "touch", obj.Parent
		elseif obj:IsA("BasePart") then
			part = obj
			local map = getMapFolder()
			local zalgo = map and map:FindFirstChild("Zalgo")
			local zPrompt = zalgo and zalgo:FindFirstChildWhichIsA("ProximityPrompt", false)
			if zPrompt then kind, promptObj = "prompt", zPrompt end
		end
		if not (part and part:IsA("BasePart") and part:IsDescendantOf(workspace)) then return end

		local owner = (part.Parent and part.Parent:IsA("Model")) and part.Parent or part
		local it = { kind = kind, obj = promptObj or obj, key = obj, part = part, owner = owner,
			isPresent = true, label = label or "Present" }
		it.sel = presentSel(it)
		it.trap = tostring(it.label):lower():find("cursed", 1, true) ~= nil
		Items[obj] = it
	end

	local function addPickupPresent(d)
		if not d:IsA("ProximityPrompt") then return false end
		if Items[d] then return Items[d].isPresent == true end
		if not d:IsDescendantOf(workspace) then return false end
		local actL = d.ActionText:lower()
		if not (actL:find("pick", 1, true) or actL:find("open", 1, true) or actL:find("collect", 1, true)
			or actL:find("grab", 1, true) or actL:find("loot", 1, true)
			or actL:find("เก็บ", 1, true) or actL:find("เปิด", 1, true)) then return false end
		local p = d.Parent
		local owner = (p and p:IsA("BasePart") and p.Parent) or p
		local text = ((p and p.Name or "") .. " " .. (owner and owner.Name or "") .. " " .. d.ObjectText):lower()
		if not text:find("present", 1, true) then return false end
		if hasAny(d.ActionText .. " " .. d.ObjectText, BAD_TEXT) or isBadContext(d) then return false end
		local label = "Present"
		for _, pType in ipairs(PRESENT_TYPES) do
			if flatten(text):find(flatten(pType), 1, true) then
				label = pType
				break
			end
		end
		addPresent(d, label)
		if Items[d] then Items[d].byText = true end
		return Items[d] ~= nil
	end

	-- ไอเทมอื่นทั้งหมด (ไม่ใช่ Capsule/Present/Soul/Rune)
	-- แมตช์ตาม "คำ" ไม่ใช่ substring (v8 ตัดของที่มี roll/sit/enter อยู่ในคำ เช่น Scroll, Deposit, Center ทิ้ง)
	local ITEM_ACTIONS = { "pick", "pickup", "collect", "grab", "loot", "เก็บ", "หยิบ" }
	local ITEM_BAD_ACTION = { "quest", "talk", "enter", "teleport", "sit", "equip", "open", "buy", "sell", "upgrade",
		"craft", "rebirth", "join", "leave", "exit", "start", "ready", "vote", "trade" }
	local ITEM_BAD_NAME = { "portal", "e404", "statue", "npc", "merchant", "dialogue", "door", "gate", "shop", "altar",
		"seat", "chair", "sans", "vendor", "teleport", "checkpoint" }
	local ITEM_HINT = { "drop", "loot", "pickup", "collect", "coin", "gem", "orb", "token", "shard", "essence",
		"crystal", "fragment", "material", "reward" }
	local Pending = setmetatable({}, { __mode = "k" }) -- ปุ่มที่ยังไม่ผ่านตัวกรอง (ลองใหม่ทุก 3 วิ เผื่อ ActionText ถูกตั้งทีหลัง)

	local function hasWord(str, list)
		str = str:lower()
		for _, w in ipairs(list) do
			if w:find("^%a+$") then
				if str:find("%f[%a]" .. w .. "%f[%A]") then return true end
			elseif str:find(w, 1, true) then
				return true
			end
		end
		return false
	end

	local function addItem(d)
		if not isInteract(d) then return false end
		if Items[d] then return Items[d].isItem == true end
		if not d:IsDescendantOf(workspace) then return false end
		local p = d.Parent
		if not p then return false end
		local isPrompt = d:IsA("ProximityPrompt")
		local act = isPrompt and d.ActionText or ""
		local obj = isPrompt and d.ObjectText or ""
		local owner = (p:IsA("BasePart") and p.Parent and p.Parent:IsA("Model")) and p.Parent or p
		local names = (p.Name .. " " .. owner.Name .. " " .. obj):lower()
		local actL = act:lower()
		if names:find("capsule", 1, true) or names:find("present", 1, true)
			or actL:find("capsule", 1, true) or actL:find("present", 1, true) then return false end
		if hasWord(act .. " " .. obj, BAD_TEXT) or hasWord(act, ITEM_BAD_ACTION)
			or hasAny(names, ITEM_BAD_NAME) or isBadContext(d, true) then return false end
		local byAction = isPrompt and hasWord(act, ITEM_ACTIONS)
		local byHint = hasAny(names, ITEM_HINT)
		if not (byAction or byHint or (CC.ItemsWide and isPrompt)) then return false end
		local part
		if d:IsA("TouchTransmitter") then
			part = p:IsA("BasePart") and p or nil
		else
			part = partOf(p)
		end
		if not (part and part:IsA("BasePart")) then return false end
		local kind = isPrompt and "prompt" or (d:IsA("ClickDetector") and "click" or "touch")
		local label = (obj ~= "" and obj) or owner.Name
		Items[d] = { kind = kind, obj = d, key = d, part = part, owner = owner,
			isPresent = false, isItem = true, label = label, flat = flatten(label), sel = true }
		return true
	end

	-- Tool ที่วางอยู่ในแมพ (ของดรอปแบบ Roblox คลาสสิก: เดินชน Handle แล้วเก็บเอง)
	local function addToolDrop(t)
		if Items[t] then return true end
		if not t:IsA("Tool") or not t:IsDescendantOf(workspace) then return false end
		local a = t.Parent
		while a and a ~= workspace and a ~= game do
			if a:IsA("Model") and (a:FindFirstChildOfClass("Humanoid") or Players:GetPlayerFromCharacter(a)) then return false end
			a = a.Parent
		end
		local ln = t.Name:lower()
		if ln:find("capsule", 1, true) or ln:find("present", 1, true) then return false end
		local part = t:FindFirstChild("Handle")
		if not (part and part:IsA("BasePart")) then part = partOf(t) end
		if not (part and part:IsA("BasePart")) then return false end
		Items[t] = { kind = "touch", obj = t, key = t, part = part, owner = t,
			isPresent = false, isItem = true, label = t.Name, flat = flatten(t.Name), sel = true }
		return true
	end

	-- ปุ่มที่ห้ามไปยุ่ง: Ghosted Soul / SoulFragments และปุ่มสูตรคราฟต์ (ข้อความมี "1x ... 2x ..." หลายรายการ)
	local function isBlocked(d)
		if d:IsA("ProximityPrompt") then
			local t = (d.ObjectText .. " " .. d.ActionText):lower()
			if t:find("ghosted soul", 1, true) then return true end
			local _, costs = t:gsub("%d+x%s", "")
			if costs >= 2 then return true end
		end
		local full = d:GetFullName():lower()
		for _, bp in ipairs(BLOCK_PATHS) do
			if full:find(bp, 1, true) then return true end
		end
		return full:find("soulfragments", 1, true) ~= nil or full:find("ghosted soul", 1, true) ~= nil
	end

	local function classifyInteract(d)
		if isBlocked(d) then
			Items[d] = nil
			return true -- ถือว่าจัดการแล้ว ไม่ต้องตรวจซ้ำ
		end
		-- Present ที่อยู่ใต้ Map (ชื่อโฟลเดอร์ตรงชนิด Present) แม้ข้อความปุ่มไม่ใช่ "Pick Up"
		local pl = detectPresentLabel(d)
		if pl and not (d:IsA("ProximityPrompt") and hasWord(d.ActionText .. " " .. d.ObjectText, BAD_TEXT)) then
			addPresent(d, pl) if Items[d] then Items[d].byText = true return true end
		end
		if addDrop(d) or addPickupPresent(d) then return true end
		addCapsule(d)
		if Items[d] then return true end
		return addItem(d)
	end

	task.spawn(function()
		while running do
			task.wait(3)
			for d in pairs(Pending) do
				if not d.Parent or not d:IsDescendantOf(workspace) then
					Pending[d] = nil
				elseif classifyInteract(d) then
					Pending[d] = nil
				end
			end
		end
	end)

	local function registerContainerPresents(container, label)
		if not container then return end
		local added = false
		for _, d in ipairs(container:GetDescendants()) do
			if isInteract(d) then
				addPresent(d, label)
				added = true
			end
		end
		if not added then
			local p = partOf(container)
			if p then addPresent(p, label) end
		end
	end

	local function scanPresents()
		for key, it in pairs(Items) do
			if it.isPresent and not it.byText then Items[key] = nil end
		end
		local map = getMapFolder()
		if not map then return end

		for _, pType in ipairs(PRESENT_TYPES) do
			registerContainerPresents(map:FindFirstChild(pType), pType)
		end

		local zalgo = map:FindFirstChild("Zalgo")
		if zalgo then
			for _, child in ipairs(zalgo:GetChildren()) do
				if isInteract(child) then
					addPresent(child, "Winter Present")
				elseif child.Name == "WinterMarkers" then
					local presents = child:FindFirstChild("Presents")
					if presents then
						for _, d in ipairs(presents:GetDescendants()) do
							if isInteract(d) or d:IsA("BasePart") then addPresent(d, "Winter Present") end
						end
					end
				elseif child.Name:lower():find("present", 1, true) then
					local lbl = "Winter Present"
					for _, pType in ipairs(PRESENT_TYPES) do
						if flatten(child.Name):find(flatten(pType), 1, true) then
							lbl = pType
							break
						end
					end
					registerContainerPresents(child, lbl)
				end
			end
		end
	end

	-- สแกนครั้งแรก (แบ่งเป็นช่วง ไม่ให้กระตุก)
	task.spawn(function()
		local n = 0
		for _, d in ipairs(workspace:GetDescendants()) do
			if not running then return end
			if isInteract(d) then
				if not classifyInteract(d) then Pending[d] = true end
			elseif d:IsA("Tool") then
				addToolDrop(d)
			end
			n = n + 1
			if n % 4000 == 0 then task.wait() end
		end
		scanPresents()
	end)

	track(workspace.DescendantAdded:Connect(function(d)
		local interact = isInteract(d)
		local presentPart = false
		if not interact and d:IsA("BasePart") then
			local p = d.Parent
			if p and (p.Name == "Presents" or (p.Parent and p.Parent.Name == "Presents")) then presentPart = true end
		end
		local isTool = d:IsA("Tool")
		if not (interact or presentPart or isTool) then return end
		task.defer(function()
			if not d.Parent then return end
			if isTool then addToolDrop(d) return end
			local label = detectPresentLabel(d)
			if label then addPresent(d, label) if Items[d] then Items[d].byText = true end elseif interact then
				if not classifyInteract(d) then Pending[d] = true end
			end
		end)
	end))

	track(workspace.DescendantRemoving:Connect(function(d)
		Items[d] = nil
		skipUntil[d] = nil
	end))

	local function itemGone(it)
		if not it.obj.Parent or not it.part.Parent then return true end
		if not it.part:IsDescendantOf(workspace) then return true end -- ถูกเก็บ/ย้ายออกจากแมพแล้ว (เช่น Tool เข้ากระเป๋า)
		if it.kind == "prompt" and not it.obj.Enabled then return true end
		return false
	end

	local function wanted(it)
		if it.trap and CC.AutoCursed then return true end
		if not it.sel then return false end
		if it.isItem then return CC.AutoItems end
		if it.isDrop then return CC.AutoDrops end
		if it.isPresent then return CC.AutoPresents end
		return CC.AutoCapsule
	end

	local function pickNearest(fromPos, dropsOnly)
		local best, bestD
		local now = os.clock()
		for key, it in pairs(Items) do
			if not it.part.Parent or not it.obj.Parent then
				Items[key] = nil
			elseif wanted(it) and (skipUntil[key] or 0) < now and not itemGone(it)
				and not (it.trap and getHPPercent() < CC.TrapMinHP) then
				local pos = it.part.Position
				if pos.Y > -100 then
					local d = (pos - fromPos).Magnitude
					local lim = dropsOnly and math.min(CC.MaxRange, CC.RaidPickupRange) or CC.MaxRange
					if it.isItem and CC.ItemsMapWide and not dropsOnly then lim = math.huge end
					if Everything and not dropsOnly then lim = math.huge end
					if it.trap and CC.AutoCursed and not dropsOnly then lim = math.max(lim, CC.CursedRange) end
					if d <= lim and (not bestD or d < bestD) then best, bestD = it, d end
				end
			end
		end
		return best
	end

	local function triggerItem(it)
		if it.kind == "prompt" then
			firePrompt(it.obj)
		elseif it.kind == "click" then
			if type(fireclickdetector) == "function" then pcall(fireclickdetector, it.obj) end
		else
			local hrp = GetHRP(LP.Character)
			if type(firetouchinterest) == "function" and hrp then
				pcall(function()
					firetouchinterest(hrp, it.part, 0)
					firetouchinterest(hrp, it.part, 1)
				end)
			end
		end
	end

	local function nearbyBatch(it, dropsOnly)
		local list = { it }
		local r = CC.BatchRadius
		if r <= 0 then return list end
		local p0 = it.part.Position
		for _, o in pairs(Items) do
			if #list >= 6 then break end
			if o ~= it and o.kind ~= "touch" and wanted(o) and o.part.Parent and o.obj.Parent and not itemGone(o) then
				if (o.part.Position - p0).Magnitude <= r then list[#list + 1] = o end
			end
		end
		return list
	end

	-- ================= LOOPS =================
	-- ปุ่มต้องอยู่ในระยะกด: ถ้าปุ่มอยู่ไกลจากชิ้นของ ให้วาร์ปไปที่ปุ่มแทน
	local function targetPartOf(it)
		if it.kind == "prompt" then
			local pp = it.obj.Parent and partOf(it.obj.Parent)
			if pp and pp ~= it.part and pp.Parent then
				local reach = math.max((it.obj.MaxActivationDistance or 10) - 2, 3)
				if (pp.Position - it.part.Position).Magnitude > reach then return pp end
			end
		end
		return it.part
	end

	local function describeItem(it)
		local s = string.format("%s | %s | %s",
			(it.isPresent and ("🎁 " .. it.label)) or (it.isDrop and ("💠 " .. it.label)) or (it.isItem and ("📦 " .. it.label)) or "Capsule",
			it.part:GetFullName(), it.kind)
		if it.kind == "prompt" then
			local pp = it.obj.Parent and partOf(it.obj.Parent)
			local dist = pp and math.floor((pp.Position - it.part.Position).Magnitude + 0.5) or -1
			s = s .. string.format(" | enabled=%s | maxDist=%s | ปุ่มห่างจากชิ้นของ=%sm | ปุ่ม=%s | action=%q",
				tostring(it.obj.Enabled), tostring(it.obj.MaxActivationDistance), dist, it.obj:GetFullName(), it.obj.ActionText)
		end
		return s
	end

	local function goHome()
		if homeCF and didWarp and CC.ReturnHome then
			local hrp = GetHRP(LP.Character)
			if hrp and hrp.Parent then
				hrp.AssemblyLinearVelocity = Vector3.zero
				hrp.CFrame = homeCF
			end
		end
		homeCF, didWarp = nil, false
	end

	local function warpLoop(token)
		while warpOn(token) do
			local hrp = GetHRP(LP.Character)
			local raidOn = raidBusy()
			-- ในดัน: เก็บของที่เลือกไว้ที่อยู่รอบมอน (ถ้าเปิดไว้ และไม่ได้กำลังหนีเลือดต่ำ) แล้วคืนการควบคุมให้ Raid
			local dropOnly = raidOn and CC.DropsInRaid and anyOn() and not isRetreating
			if not hrp or (raidOn and not dropOnly) then
				task.wait(0.3)
			else
				local origin = hrp.Position
				if dropOnly and Target then
					local th = GetHRP(Target)
					if th then origin = th.Position end
				end
				local it = pickNearest(origin, dropOnly)
				if not it then
					Current = nil
					task.wait(0.1)
				else
					Current = it.key
					local batch = nearbyBatch(it, dropOnly)
					local lastBag, lastBagAt = bagChange, 0
					local got = false
					local frame = 0
					didWarp = true
					if dropOnly then externalUntil = os.clock() + 0.4 end

					hrp.AssemblyLinearVelocity = Vector3.zero
					hrp.CFrame = targetPartOf(it).CFrame * CFrame.new(0, 1.2, 0)
					local lastSnap = os.clock()
					local t0 = lastSnap

					while warpOn(token) and (not raidBusy() or dropOnly) and os.clock() - t0 < CC.WarpStay do
						frame = frame + 1
						if dropOnly then externalUntil = os.clock() + 0.4 end
						hrp = GetHRP(LP.Character)
						if not hrp then break end

						if bagChange ~= lastBag then
							lastBag, lastBagAt, got = bagChange, os.clock(), true
						end
						local allGone = true
						for _, o in ipairs(batch) do
							if not itemGone(o) then allGone = false break end
						end
						if allGone then break end
						-- เก็บได้แล้ว (กระเป๋าเปลี่ยน) และไม่มีอะไรเพิ่มใน 0.4 วิ -> ไปชิ้นต่อไป
						if got and os.clock() - lastBagAt > 0.4 then break end

						if os.clock() - lastSnap > 0.1 or (hrp.Position - targetPartOf(it).Position).Magnitude > 4 then
							hrp.AssemblyLinearVelocity = Vector3.zero
							hrp.CFrame = targetPartOf(it).CFrame * CFrame.new(0, 1.2, 0)
							lastSnap = os.clock()
						end

						if frame == 1 or frame % CC.FireEvery == 0 then
							for _, o in ipairs(batch) do
								if not itemGone(o) then triggerItem(o) end
							end
						end
						RunService.Heartbeat:Wait()
					end

					for _, o in ipairs(batch) do
						if not itemGone(o) then
							skipUntil[o.key] = os.clock() + CC.SkipSeconds
							if CC.DebugSkip then print("[Kiro] เก็บไม่ติด:", describeItem(o)) end
						end
					end
					externalUntil = 0
				end
			end
		end
		Current = nil
	end

	local function walkLoop(token)
		local isOn = function() return walkOn(token) and not busy() end
		while walkOn(token) do
			local hrp = GetHRP(LP.Character)
			if busy() or not hrp then
				task.wait(0.4)
			else
				local it = pickNearest(hrp.Position)
				if not it then
					Current = nil
					task.wait(0.3)
				else
					Current = it.key
					local bagBefore = bagChange
					local reach = (it.kind == "prompt") and math.max((it.obj.MaxActivationDistance or 10) - 2, 3)
						or (it.kind == "click" and math.max((it.obj.MaxActivationDistance or 32) - 4, 4) or 3)
					if walkTo(it.part.Position, 30, reach, isOn) and not itemGone(it) then
						local t0 = os.clock()
						while isOn() and os.clock() - t0 < 1.5 do
							triggerItem(it)
							if itemGone(it) or bagChange ~= bagBefore then break end
							task.wait(0.15)
						end
					end
					if not itemGone(it) then
						skipUntil[it.key] = os.clock() + CC.SkipSeconds
					end
				end
			end
		end
		Current = nil
		stopMoving()
	end

	local function restartRun()
		runToken = runToken + 1
		Current = nil
		externalUntil = 0
		if anyOn() then
			if not homeCF then
				local hrp = GetHRP(LP.Character)
				if hrp then homeCF = hrp.CFrame end
			end
			local loop = (CC.Mode == "วาร์ป") and warpLoop or walkLoop
			task.spawn(loop, runToken)
		else
			stopMoving()
			goHome()
		end
	end

	-- ================= ESP =================
	local RARITY = {
		{ "ultimate", Color3.fromRGB(255, 60, 60) },
		{ "godly", Color3.fromRGB(255, 120, 220) },
		{ "legendary", Color3.fromRGB(255, 210, 60) },
		{ "exotic", Color3.fromRGB(255, 140, 40) },
		{ "epic", Color3.fromRGB(180, 90, 255) },
		{ "rare", Color3.fromRGB(80, 160, 255) },
		{ "better", Color3.fromRGB(80, 240, 220) },
		{ "common", Color3.fromRGB(230, 230, 230) },
	}
	local PRESENT_COLORS = {
		["Legendary Present"] = Color3.fromRGB(255, 210, 60),
		["Rare Present"] = Color3.fromRGB(80, 160, 255),
		["Normal Present"] = Color3.fromRGB(220, 235, 255),
		["Coloured Present"] = Color3.fromRGB(255, 90, 180),
		["Winter Present"] = Color3.fromRGB(255, 90, 120),
		["Cursed Present"] = Color3.fromRGB(190, 80, 255),
	}

	local function capsuleColor(it)
		if it.color then return it.color end
		for _, r in ipairs(RARITY) do
			if it.flat:find(r[1], 1, true) then it.color = r[2] return r[2] end
		end
		it.color = Color3.fromRGB(200, 200, 200)
		return it.color
	end

	local espGui = {}
	local function espRemove(key)
		local e = espGui[key]
		if not e then return end
		if e.gui then pcall(function() e.gui:Destroy() end) end
		espGui[key] = nil
	end

	local function espMake(part, name, width)
		local gui = Instance.new("BillboardGui")
		gui.Name = name
		gui.Adornee = part
		gui.AlwaysOnTop = true
		gui.Size = UDim2.fromOffset(width, 34)
		gui.StudsOffset = Vector3.new(0, 3, 0)
		gui.Parent = part
		local label = Instance.new("TextLabel")
		label.Size = UDim2.fromScale(1, 1)
		label.BackgroundTransparency = 1
		label.Font = Enum.Font.GothamBold
		label.TextSize = 13
		label.TextStrokeTransparency = 0.3
		label.Parent = gui
		return { gui = gui, label = label }
	end

	task.spawn(function()
		while running do
			task.wait(0.5)
			local hrp = GetHRP(LP.Character)
			local origin = hrp and hrp.Position
			local seen = {}

			if (CC.ESPOn or CC.ESPPresents) and origin then
				for _, it in pairs(Items) do
					local want = it.isPresent and CC.ESPPresents or (not it.isPresent and CC.ESPOn)
					if want and it.part.Parent and (it.sel or not CC.ESPOnlySelected) and not itemGone(it) then
						local dist = (it.part.Position - origin).Magnitude
						if dist <= CC.ESPMaxDist and not seen[it.part] then
							seen[it.part] = true
							local e = espGui[it.part]
							if not e or not e.gui.Parent then
								espRemove(it.part)
								e = espMake(it.part, it.isPresent and "KiroPresentESP" or "KiroCapsuleESP", it.isPresent and 185 or 170)
								espGui[it.part] = e
							end
							local star = (Current == it.key) and "⭐ " or ""
							local d = math.floor(dist + 0.5)
							local text
							if it.isPresent then
								text = string.format("%s🎁 %s [%dm]", star, it.label, d)
								e.label.TextColor3 = PRESENT_COLORS[it.label] or Color3.fromRGB(255, 90, 120)
							elseif it.isItem then
								text = string.format("%s📦 %s [%dm]", star, it.label, d)
								e.label.TextColor3 = Color3.fromRGB(120, 255, 140)
							elseif it.isDrop then
								text = string.format("%s💠 %s [%dm]", star, it.label, d)
								e.label.TextColor3 = (it.label == "Soul") and Color3.fromRGB(150, 220, 255) or Color3.fromRGB(255, 170, 60)
							else
								text = string.format("%s%s%s [%dm]", star, it.sel and "✓ " or "✗ ", it.owner.Name, d)
								e.label.TextColor3 = capsuleColor(it)
							end
							if e.text ~= text then
								e.text = text
								e.label.Text = text
							end
						end
					end
				end
			end

			for key in pairs(espGui) do
				if not seen[key] then espRemove(key) end
			end
		end
	end)

	-- ================= SELECTION / FLAGS =================
	local function refreshFlags()
		local capsuleAny = CC.CollectAll or next(EnabledKeywords) ~= nil
		local presentAny = CC.CollectAllPresents or next(EnabledPresentTypes) ~= nil
		local dropAny = CC.CollectAllDrops or next(EnabledDropTypes) ~= nil
		local newC = (AutoCollect and capsuleAny) and true or false
		local newP = (AutoCollect and presentAny) and true or false
		local newD = ((AutoCollect and dropAny) or CC.CollectItems) and true or false
		local newI = CC.CollectItems and true or false -- สวิตช์ไอเทมอื่นทำงานเองได้ ไม่ต้องเปิด Auto Collect หลัก
		local changed = (newC ~= CC.AutoCapsule) or (newP ~= CC.AutoPresents) or (newD ~= CC.AutoDrops) or (newI ~= CC.AutoItems)
		CC.AutoCapsule, CC.AutoPresents, CC.AutoDrops, CC.AutoItems = newC, newP, newD, newI
		if changed then
			if newP then scanPresents() end
			restartRun()
		end
	end

	local function applySelection(set)
		local all = set[ALL_LABEL] == true
		CC.CollectAll = all
		CC.CollectAllPresents = all
		CC.CollectAllDrops = all
		EnabledKeywords, EnabledPresentTypes, EnabledDropTypes = {}, {}, {}
		local isDropName = {}
		for _, dn in ipairs(DROP_TYPES) do isDropName[dn] = true end
		local shown = {}
		for n in pairs(set) do
			shown[#shown + 1] = n
			if n ~= ALL_LABEL then
				if isDropName[n] then
					EnabledDropTypes[n] = true
				elseif n:lower():find("capsule", 1, true) then
					local kw = keywordOf(n)
					if kw ~= "" then EnabledKeywords[kw] = true end
				else
					EnabledPresentTypes[n] = true
				end
			end
		end
		recomputeSel()
		print("[Kiro] เลือกเก็บ:", #shown > 0 and table.concat(shown, ", ") or "(ไม่ได้เลือก)")
		refreshFlags()
	end

	-- ================= PUBLIC API =================
	function M.setAuto(v)
		AutoCollect = v and true or false
		refreshFlags()
	end

	function M.setEverything(v)
		v = v and true or false
		Everything = v
		if v then
			CC.CollectAll, CC.CollectAllPresents, CC.CollectAllDrops = true, true, true
			CC.ItemsMapWide = true
			CC.CollectItems = true
			AutoCollect = true
		else
			CC.CollectItems = false
			AutoCollect = false
		end
		recomputeSel()
		refreshFlags()
	end

	function M.setItems(v)
		CC.CollectItems = v and true or false
		recomputeSel()
		refreshFlags()
	end

	function M.setCursed(v)
		v = v and true or false
		if CC.AutoCursed == v then return end
		CC.AutoCursed = v
		restartRun()
	end

	function M.setCursedRange(v)
		CC.CursedRange = v
	end

	function M.stopNow()
		AutoCollect = false
		Everything = false
		CC.CollectItems = false
		CC.AutoCapsule, CC.AutoPresents, CC.AutoDrops, CC.AutoItems = false, false, false, false
		CC.AutoCursed = false
		externalUntil = 0
		runToken = runToken + 1
		Current = nil
		stopMoving()
		goHome()
		print("[Kiro] หยุดเก็บของแล้ว (ถ้าสวิตช์ยังเปิดอยู่ในเมนู ให้กดปิดเองอีกที)")
	end

	function M.cleanup()
		AutoCollect = false
		Everything = false
		CC.AutoCapsule, CC.AutoPresents, CC.AutoDrops, CC.AutoItems = false, false, false, false
		CC.AutoCursed = false
		externalUntil = 0
		runToken = runToken + 1
		Current = nil
		goHome()
		for key in pairs(espGui) do espRemove(key) end
		table.clear(Items)
		table.clear(skipUntil)
	end

	function M.buildUI(Window, H)
		local MainTab = Window:Tab({ Title = "Auto Collect" })
		local ESPTab = Window:Tab({ Title = "ESP" })
		local DebugTab = Window:Tab({ Title = "Debug เก็บของ" })

		H.AddToggle(MainTab, "⭐ เก็บของทุกอย่างทั้งแมพ (Capsule/Present/Soul/Rune/ไอเทมอื่น)", false, function(v) M.setEverything(v) end)
		H.AddToggle(MainTab, "Auto Collect (Capsule / Present / Soul / Rune)", false, function(v) M.setAuto(v) end)

		local allValues = { ALL_LABEL }
		for _, n in ipairs(CAPSULE_TYPES) do allValues[#allValues + 1] = n end
		for _, n in ipairs(PRESENT_TYPES) do allValues[#allValues + 1] = n end
		for _, n in ipairs(DROP_TYPES) do allValues[#allValues + 1] = n end
		H.AddMulti(MainTab, "เลือกที่จะเก็บ (Capsule / Presents / Soul / Rune)", allValues, { ALL_LABEL }, applySelection)

		local modeOk = pcall(function()
			MainTab:Dropdown({
				Title = "วิธีเก็บ",
				Values = { "วาร์ป", "เดิน" },
				Value = CC.Mode,
				Callback = function(v)
					if type(v) == "table" then v = v[1] end
					if v ~= "วาร์ป" and v ~= "เดิน" then return end
					CC.Mode = v
					print("[Kiro] วิธีเก็บ:", v)
					if anyOn() then restartRun() end
				end,
			})
		end)
		if not modeOk then
			H.AddToggle(MainTab, "โหมดวาร์ป (ปิด = เดิน)", true, function(v)
				CC.Mode = v and "วาร์ป" or "เดิน"
				if anyOn() then restartRun() end
			end)
		end

		H.AddToggle(MainTab, "กลับจุดเดิมเมื่อปิดวาร์ป", CC.ReturnHome, function(v) CC.ReturnHome = v end)
		H.AddToggle(MainTab, "เก็บของระหว่าง Auto Raid (โหมดวาร์ป)", CC.DropsInRaid, function(v) CC.DropsInRaid = v end)
		H.AddSlider(MainTab, "ระยะเก็บรอบมอนระหว่างดัน (studs)", 10, 200, CC.RaidPickupRange, function(v) CC.RaidPickupRange = v end)
		H.AddSlider(MainTab, "ไม่เก็บ Cursed Present เมื่อเลือดต่ำกว่า (%)", 0, 90, CC.TrapMinHP, function(v) CC.TrapMinHP = v end)
		H.AddToggle(MainTab, "เก็บไอเทมอื่นทั้งหมด (ไม่ใช่ Capsule/Present) - เปิดแยกได้เลย", CC.CollectItems, function(v)
			M.setItems(v)
		end)
		H.AddToggle(MainTab, "โหมดกว้าง: เก็บทุกปุ่มที่ไม่ใช่ NPC/ร้าน/ประตู (ลองถ้ายังไม่เจอของ)", CC.ItemsWide, function(v)
			CC.ItemsWide = v
		end)
		H.AddToggle(MainTab, "ไอเทมอื่น: ไม่จำกัดระยะ (ทั้งแมพ)", CC.ItemsMapWide, function(v) CC.ItemsMapWide = v end)
		H.AddSlider(MainTab, "เก็บของใกล้กันในวาร์ปเดียว (เมตร, 0 = ปิด)", 0, 12, CC.BatchRadius, function(v) CC.BatchRadius = v end)
		H.AddSlider(MainTab, "กดทุกกี่เฟรม (1 = รัวสุด)", 1, 6, CC.FireEvery, function(v) CC.FireEvery = v end)
		H.AddSlider(MainTab, "อยู่กับของชิ้นเดิมสูงสุด (x0.1 วินาที)", 3, 30, math.floor(CC.WarpStay * 10 + 0.5), function(v) CC.WarpStay = v * 0.1 end)
		H.AddSlider(MainTab, "ข้ามชิ้นที่เก็บไม่ได้ (วินาที)", 3, 60, CC.SkipSeconds, function(v) CC.SkipSeconds = v end)
		H.AddSlider(MainTab, "ระยะค้นหาสูงสุด", 30, 1000, CC.MaxRange, function(v) CC.MaxRange = v end)
		H.AddButton(MainTab, "สแกนของขวัญซ้ำ", function()
			scanPresents()
			local n = 0
			for _, it in pairs(Items) do if it.isPresent then n = n + 1 end end
			print("[Kiro] พบรายการของขวัญทั้งหมด:", n)
		end)
		H.AddButton(MainTab, "⏹ หยุดเก็บทันที", M.stopNow)

		H.AddToggle(ESPTab, "ESP (Capsule + Presents)", false, function(v)
			CC.ESPOn = v
			CC.ESPPresents = v
			if v then scanPresents() end
		end)
		H.AddToggle(ESPTab, "แสดงเฉพาะที่เลือกเก็บ", false, function(v) CC.ESPOnlySelected = v end)
		H.AddSlider(ESPTab, "ระยะแสดงสูงสุด", 50, 2000, CC.ESPMaxDist, function(v) CC.ESPMaxDist = v end)

		H.AddButton(DebugTab, "ปริ้นรายการที่ติดตามอยู่ (F9)", function()
			local c, p, dr, im, shown = 0, 0, 0, 0, 0
			for _, it in pairs(Items) do
				if it.isPresent then p = p + 1 elseif it.isItem then im = im + 1 elseif it.isDrop then dr = dr + 1 else c = c + 1 end
				if shown < 25 then
					shown = shown + 1
					print("  " .. describeItem(it) .. " | ตรงที่เลือก: " .. tostring(it.sel) .. " | หาย/ปิด: " .. tostring(itemGone(it)))
				end
			end
			print("[Kiro] Capsule:", c, "| Presents:", p, "| Soul/Rune:", dr, "| ไอเทมอื่น:", im, "| รอตรวจซ้ำ:", (function() local k = 0 for _ in pairs(Pending) do k = k + 1 end return k end)())
		end)
		H.AddButton(DebugTab, "ปริ้นเฉพาะ Present ที่ติดตามอยู่ (F9)", function()
			local hrp = GetHRP(LP.Character)
			local rows = {}
			for _, it in pairs(Items) do
				if it.isPresent then
					rows[#rows + 1] = { hrp and (it.part.Position - hrp.Position).Magnitude or 0, it }
				end
			end
			table.sort(rows, function(a, b) return a[1] < b[1] end)
			print("[Kiro] Present ที่ติดตาม:", #rows)
			for i = 1, math.min(#rows, 40) do
				local it = rows[i][2]
				print(string.format("  %dm | %s | หาย/ปิด: %s", math.floor(rows[i][1]), describeItem(it), tostring(itemGone(it))))
			end
		end)
		H.AddToggle(DebugTab, "log ตอนเก็บของไม่ติด (F9)", CC.DebugSkip, function(v) CC.DebugSkip = v end)
		H.AddButton(DebugTab, "ปริ้นปุ่ม/ของที่ยังไม่ติดตาม ใกล้ตัว 80 studs (F9)", function()
			local hrp = GetHRP(LP.Character)
			if not hrp then return end
			local rows = {}
			for d in pairs(Pending) do
				if d.Parent and d:IsDescendantOf(workspace) then
					local part = d:IsA("TouchTransmitter") and d.Parent or partOf(d.Parent)
					if part and part:IsA("BasePart") then
						local dist = (part.Position - hrp.Position).Magnitude
						if dist <= 80 then rows[#rows + 1] = { dist, d } end
					end
				end
			end
			table.sort(rows, function(a, b) return a[1] < b[1] end)
			print("[Kiro] ยังไม่ติดตาม (ในระยะ 80):", #rows)
			for i = 1, math.min(#rows, 30) do
				local d = rows[i][2]
				local at, ot = "", ""
				if d:IsA("ProximityPrompt") then at, ot = d.ActionText, d.ObjectText end
				print(string.format("  %dm | %s | %s | Action=%q Object=%q", math.floor(rows[i][1]), d.ClassName, d:GetFullName(), at, ot))
			end
		end)
		H.AddButton(DebugTab, "ปริ้นสถานะตอนนี้ (F9)", function()
			print("[Kiro] AutoCapsule:", CC.AutoCapsule, "| AutoPresents:", CC.AutoPresents, "| AutoDrops:", CC.AutoDrops, "| AutoItems:", CC.AutoItems, "| โหมดกว้าง:", CC.ItemsWide,
				"| โหมด:", CC.Mode, "| เป้าหมายปัจจุบัน:", Current and Current:GetFullName() or "ไม่มี",
				"| Raid คุมอยู่:", tostring(busy()))
		end)
	end

	return M
end)()

-- ================= Auto Skill (Misc: สกิล 1-7) =================
local VIM
pcall(function() VIM = game:GetService("VirtualInputManager") end)

local SKILL_KEYS = {
	Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four,
	Enum.KeyCode.Five, Enum.KeyCode.Six, Enum.KeyCode.Seven,
}

local AutoSkill = {
	On = false,
	Selected = { [1] = true },
	Delay = 0.4,       -- วินาทีต่อการใช้สกิล 1 ครั้ง (วนไล่ตามสกิลที่เลือก)
	ToolMode = true,   -- true = Equip + Activate เฉพาะ Tool สกิล (ไม่ยุ่งกับไอเทม) / false = จำลองกดปุ่มเลข 1-7
}
local skillToken = 0

local function skPressKey(i)
	if not VIM then return end
	pcall(function()
		VIM:SendKeyEvent(true, SKILL_KEYS[i], false, game)
		task.wait(0.03)
		VIM:SendKeyEvent(false, SKILL_KEYS[i], false, game)
	end)
end

-- สกิล = Tool ที่ "ไม่ใช่ไอเทมเก็บ" (Capsule/Present/Soul/Rune ฯลฯ ถูกตัดออก กันไปสลับถือไอเทม)
-- สกิลที่รู้จักใน DEFAULT_SKILLS มาก่อนตามลำดับ ที่เหลือเรียงตามที่เจอครั้งแรก
local SK_LOOT_WORDS = { "capsule", "present", "soul", "rune", "token", "vial", "essence", "fragment", "cube", "gift" }
local skOrder, skOrderSet, skDefaultSet = {}, {}, {}
for _, n in ipairs(DEFAULT_SKILLS) do
	skOrder[#skOrder + 1] = n
	skOrderSet[n] = true
	skDefaultSet[n] = true
end

local function skIsSkillTool(t)
	if not t:IsA("Tool") or NOT_SKILL[t.Name] then return false end
	if skDefaultSet[t.Name] then return true end
	local n = t.Name:lower()
	for _, w in ipairs(SK_LOOT_WORDS) do
		if n:find(w, 1, true) then return false end
	end
	return true
end

local function skSkillList()
	local found = {}
	local function scan(c)
		if not c then return end
		for _, t in ipairs(c:GetChildren()) do
			if skIsSkillTool(t) then
				found[t.Name] = true
				if not skOrderSet[t.Name] then
					skOrderSet[t.Name] = true
					skOrder[#skOrder + 1] = t.Name
				end
			end
		end
	end
	scan(LP:FindFirstChildOfClass("Backpack"))
	scan(LP.Character)
	local list = {}
	for _, n in ipairs(skOrder) do
		if found[n] then list[#list + 1] = n end
	end
	return list
end

local function skPrintMap()
	local list = skSkillList()
	print("[Kiro] สกิลที่จับได้ (" .. #list .. "):")
	for i, n in ipairs(list) do print("  สกิล " .. i .. " = " .. n) end
end

local function skFindTool(name)
	local char = LP.Character
	local t = char and char:FindFirstChild(name)
	if t and t:IsA("Tool") then return t end
	local bp = LP:FindFirstChildOfClass("Backpack")
	t = bp and bp:FindFirstChild(name)
	if t and t:IsA("Tool") then return t end
end

local function skUseSlot(i)
	local name = skSkillList()[i]
	local char = LP.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local tool = name and skFindTool(name)
	if not (tool and hum) then return end
	if tool.Parent ~= char then
		pcall(function() hum:EquipTool(tool) end)
		task.wait(0.08)
	end
	if tool.Parent == char then
		pcall(AimLock.activate, tool)
	end
end

local function skillLoop(myToken)
	local idx = 0
	while running and AutoSkill.On and myToken == skillToken do
		task.wait(AutoSkill.Delay)
		local char = LP.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if hum and hum.Health > 0 then
			local sel = {}
			for i = 1, 7 do
				if AutoSkill.Selected[i] then sel[#sel + 1] = i end
			end
			if #sel > 0 then
				idx = idx % #sel + 1
				if AutoSkill.ToolMode then skUseSlot(sel[idx]) else skPressKey(sel[idx]) end
			end
		end
	end
end

local function setAutoSkill(v)
	v = v and true or false
	if AutoSkill.On == v then return end
	AutoSkill.On = v
	skillToken = skillToken + 1
	if v then
		if AutoSkill.ToolMode then skPrintMap() end
		if not VIM and not AutoSkill.ToolMode then
			warn("[Kiro] executor นี้ไม่มี VirtualInputManager -> เปิด 'โหมด Tool' แทน")
		end
		task.spawn(skillLoop, skillToken)
	end
end

-- ================= Auto ตี DIEGO BRANDO (Misc): ยืนพื้น + วาร์ปหลบสกิล =================
local DG = {
	On = false,
	Dodge = true,
	Melee = 7,          -- ยืนห่างจากบอสกี่ studs (บนพื้น)
	Margin = 8,         -- ถือว่า "โดน" ถ้าสกิลอยู่ใกล้ตัวไม่เกินกี่ studs
	Follow = 10,        -- บอสเดินห่าง/เข้าใกล้เกินกี่ studs ถึงล็อกจุดยืนใหม่
	AttackDelay = 0.3,  -- ตีทุกกี่วินาที
	AlsoClick = false,  -- คลิกซ้ายจำลอง (ปิดไว้: บนมือถือจะแย่งการสัมผัสจนกดหน้าจอเองไม่ได้)
	EscapeHP = 35,      -- เลือดต่ำกว่ากี่ % ให้ถอยหนีบอส (0 = ปิด)
	EscapeDist = 90,    -- ถอยห่างจากบอสกี่ studs (ลอยสูง 25)
}
local dgHold, dgHoldDist, dgLastDodge = nil, 0, 0
local dgLastScan, dgThreats, dgCanHit = 0, {}, false
local dgLastErr, dgLastMissing = 0, 0
local dgEscaping = false

local dgRay = RaycastParams.new()
dgRay.FilterType = Enum.RaycastFilterType.Exclude
pcall(function() dgRay.RespectCanCollide = true end) -- ข้ามฮิตบ็อกซ์/เอฟเฟกต์ที่ไม่ชน จะได้เจอพื้นจริง

local dgOverlap = OverlapParams.new()
dgOverlap.FilterType = Enum.RaycastFilterType.Exclude
dgOverlap.MaxParts = 150

local function dgGetBoss() return findDiego() end

local function dgGround(x, refY, z)
	local ignore = {}
	if LP.Character then ignore[#ignore + 1] = LP.Character end
	local alive = workspace:FindFirstChild("Alive")
	if alive then ignore[#ignore + 1] = alive end
	dgRay.FilterDescendantsInstances = ignore
	local res = workspace:Raycast(Vector3.new(x, refY + 25, z), Vector3.new(0, -90, 0), dgRay)
	if res then return Vector3.new(x, res.Position.Y + 3, z) end
	return nil
end

-- ระยะจากจุดหนึ่งถึงกล่อง part (รองรับฮิตบ็อกซ์ใหญ่)
local function dgDist(pt, p)
	local rel = p.CFrame:PointToObjectSpace(pt)
	local h = p.Size * 0.5
	local c = Vector3.new(math.clamp(rel.X, -h.X, h.X), math.clamp(rel.Y, -h.Y, h.Y), math.clamp(rel.Z, -h.Z, h.Z))
	return (rel - c).Magnitude
end
local function dgDistPlayer(pt, p)
	return math.min(dgDist(pt, p), dgDist(pt - Vector3.new(0, 2.5, 0), p)) -- วัดทั้งระดับตัวและระดับเท้า
end

local function dgIsThreat(p, boss, alive)
	if not p.Parent or p.Transparency >= 0.95 then return false end
	local lower = p.Name:lower()
	for _, skip in ipairs(SAFE_NAME_SKIP) do
		if lower:find(skip, 1, true) then return false end
	end
	if LP.Character and p:IsDescendantOf(LP.Character) then return false end
	local danger = nameIsDanger(lower)
	-- ตัวบอสเอง (สีแดง/นีออน) ไม่ใช่สกิล ยกเว้น part ที่ชื่อเป็นสกิลจริง / ของคนอื่นใน Alive ไม่นับ
	if p:IsDescendantOf(boss) then return danger end
	if alive and p:IsDescendantOf(alive) then return false end
	if danger then return true end
	if p.Material == Enum.Material.Neon or p.Transparency > 0.25 then
		local c = p.Color
		if c.R > 0.72 and c.G < 0.35 and c.B < 0.35 then return true end
	end
	return false
end

local function dgCollectThreats(boss, pPos, bPos, radius)
	local alive = workspace:FindFirstChild("Alive")
	local list, seen = {}, {}
	local function consider(p)
		if seen[p] then return end
		seen[p] = true
		if dgIsThreat(p, boss, alive) then list[#list + 1] = p end
	end
	for p in pairs(candidates) do
		if p.Parent then
			local pos = p.Position
			if (pos - pPos).Magnitude <= radius or (pos - bPos).Magnitude <= radius then consider(p) end
		end
	end
	dgOverlap.FilterDescendantsInstances = LP.Character and { LP.Character } or {}
	for _, c in ipairs({ pPos, bPos }) do
		for _, p in ipairs(workspace:GetPartBoundsInRadius(c, radius, dgOverlap)) do consider(p) end
	end
	return list
end

-- หาจุดบนพื้นรอบบอสที่ไม่โดนสกิล: ยิ่งใกล้บอสยิ่งดี ถ้าไม่มีที่ปลอดภัยเลยเลือกที่ไกลสกิลที่สุด
local function dgPickSafe(bPos, threats)
	local best, bestScore, bestR
	for _, mult in ipairs({ 1, 1.6, 2.4, 3.4 }) do
		local r = DG.Melee * mult
		for k = 0, 11 do
			local ang = k * math.pi / 6
			local pt = dgGround(bPos.X + math.cos(ang) * r, bPos.Y, bPos.Z + math.sin(ang) * r)
			if pt then
				local minD = math.huge
				for _, p in ipairs(threats) do
					if p.Parent then
						local d = dgDistPlayer(pt, p)
						if d < minD then minD = d end
					end
				end
				local score
				if minD >= DG.Margin then
					score = 1000 - r + math.min(minD, 30) * 0.1
				else
					score = minD
				end
				if not bestScore or score > bestScore then best, bestScore, bestR = pt, score, r end
			end
		end
	end
	return best, bestR
end

local function dgStep()
	if not DG.On then return end
	local hrp = GetHRP(LP.Character)
	local hum = getHum()
	local boss = dgGetBoss()
	if not (hrp and boss) or (hum and hum.Health <= 0) then
		dgHold, dgCanHit = nil, false
		if not boss and inRaid() and os.clock() - dgLastMissing > 30 then
			dgLastMissing = os.clock()
			print("[Kiro] ไม่พบ Workspace.Alive[\"DIEGO BRANDO\"] (รอ...)")
		end
		return
	end
	local bh = GetHRP(boss)
	if not bh then
		if os.clock() - dgLastMissing > 10 then
			dgLastMissing = os.clock()
			local names = {}
			for _, c in ipairs(boss:GetChildren()) do names[#names + 1] = c.Name .. "(" .. c.ClassName .. ")" end
			print("[Kiro] พบ DIEGO BRANDO แต่ไม่เจอ part หลัก | children:", table.concat(names, ", "))
		end
		dgHold, dgCanHit = nil, false
		return
	end
	local bhum = boss:FindFirstChildOfClass("Humanoid")
	if bhum and bhum.Health <= 0 then
		dgHold, dgCanHit = nil, false
		return
	end

	externalUntil = os.clock() + 0.3 -- ให้ Auto Raid หยุดวาร์ป ไม่แย่งตำแหน่ง
	local bPos = bh.Position
	local now = os.clock()

	-- 0) เลือดต่ำ -> ถอยไปไกลจากบอสแล้วลอยสูง รอเลือดฟื้นค่อยกลับมาสู้
	if DG.EscapeHP > 0 then
		local hpPct = getHPPercent()
		if hpPct < DG.EscapeHP then
			dgEscaping = true
		elseif dgEscaping and hpPct >= DG.EscapeHP + 10 then
			dgEscaping = false
		end
	else
		dgEscaping = false
	end
	if dgEscaping then
		local away = Vector3.new(hrp.Position.X - bPos.X, 0, hrp.Position.Z - bPos.Z)
		away = (away.Magnitude > 0.5) and away.Unit or Vector3.new(0, 0, 1)
		hrp.AssemblyLinearVelocity = Vector3.zero
		hrp.CFrame = CFrame.new(bPos + away * DG.EscapeDist + Vector3.new(0, 25, 0))
		dgHold, dgCanHit = nil, false
		return
	end

	-- 1) ล็อกจุดยืนบนพื้นข้างบอส
	local needNew = dgHold == nil
	if dgHold then
		local hd = Vector3.new(dgHold.X - bPos.X, 0, dgHold.Z - bPos.Z).Magnitude
		if math.abs(hd - dgHoldDist) > DG.Follow then needNew = true end
	end
	if needNew then
		local dir = Vector3.new(hrp.Position.X - bPos.X, 0, hrp.Position.Z - bPos.Z)
		dir = (dir.Magnitude > 0.5) and dir.Unit or Vector3.new(0, 0, 1)
		local pt = dgGround(bPos.X + dir.X * DG.Melee, bPos.Y, bPos.Z + dir.Z * DG.Melee)
		dgHold = pt or hrp.Position
		dgHoldDist = DG.Melee
	end

	-- 2) สกิลเข้า -> วาร์ปไปจุดบนพื้นที่ไม่โดน แล้วยืนนิ่งที่จุดนั้น
	if DG.Dodge then
		if now - dgLastScan >= 0.06 then
			dgLastScan = now
			dgThreats = dgCollectThreats(boss, hrp.Position, bPos, 45)
		end
		if #dgThreats > 0 and now - dgLastDodge >= 0.25 then
			local danger = false
			for _, p in ipairs(dgThreats) do
				if p.Parent and dgDistPlayer(dgHold, p) < DG.Margin then danger = true break end
			end
			if danger then
				local pt, r = dgPickSafe(bPos, dgThreats)
				if pt then
					dgHold, dgHoldDist = pt, r
					dgLastDodge = now
				end
			end
		end
	end

	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.CFrame = CFrame.lookAt(dgHold, Vector3.new(bPos.X, dgHold.Y, bPos.Z))
	dgCanHit = (dgHold - bPos).Magnitude <= DG.Melee * 3.5 + 6
end

track(RunService.Heartbeat:Connect(function()
	local ok, err = pcall(dgStep)
	if not ok and os.clock() - dgLastErr > 5 then
		dgLastErr = os.clock()
		warn("[Kiro] Diego step error:", err)
	end
end))

local dgSkillIdx = 0
local function dgAttack()
	-- ถ้าเปิด Auto Skill อยู่แล้ว ให้ตัวนั้นใช้สกิลเอง ไม่ต้องซ้ำ
	if AutoSkill.On then return end
	-- ตี = วนใช้สกิลที่เลือกไว้ใน Misc (Equip + Activate) ไม่ต้องคลิกหน้าจอ
	local sel = {}
	for i = 1, 7 do
		if AutoSkill.Selected[i] then sel[#sel + 1] = i end
	end
	if #sel > 0 then
		dgSkillIdx = dgSkillIdx % #sel + 1
		skUseSlot(sel[dgSkillIdx])
		return
	end
	-- ไม่ได้เลือกสกิลเลย: ใช้ Tool ที่ถืออยู่
	local char = LP.Character
	local tool = char and char:FindFirstChildOfClass("Tool")
	if tool then pcall(function() tool:Activate() end) end
	if DG.AlsoClick and VIM then
		local cam = workspace.CurrentCamera
		local c = cam and (cam.ViewportSize / 2) or Vector2.new(400, 300)
		pcall(function()
			VIM:SendMouseButtonEvent(c.X, c.Y, 0, true, game, 0)
			VIM:SendMouseButtonEvent(c.X, c.Y, 0, false, game, 0)
		end)
	end
end

task.spawn(function()
	while running do
		task.wait(DG.AttackDelay)
		if DG.On and dgCanHit then dgAttack() end
	end
end)

local function setDiego(v)
	v = v and true or false
	if DG.On == v then return end
	DG.On = v dgHold, dgCanHit, dgEscaping = nil, false, false
	if v then
		pcall(Collector.stopNow) -- ปิดการวาร์ปเก็บของระหว่างตีบอส (กันแย่งตำแหน่ง)
		if not dgGetBoss() then
			print("[Kiro] ยังไม่พบ Workspace.Alive[\"DIEGO BRANDO\"] จะเริ่มทันทีที่เกิด")
		end
	else
		externalUntil = 0
	end
end

local function dgPrintThreats()
	local hrp = GetHRP(LP.Character)
	local boss = dgGetBoss()
	local bh = boss and GetHRP(boss)
	if not (hrp and bh) then print("[Kiro] ไม่พบบอส") return end
	local list = dgCollectThreats(boss, hrp.Position, bh.Position, 45)
	print("[Kiro] ของอันตรายใกล้บอส/ตัวเรา (45 studs):", #list)
	for i, p in ipairs(list) do
		if i <= 25 then
			print(string.format("  %s | ห่างเรา %.1f | size=%s | โปร่งใส=%.2f | %s",
				p:GetFullName(), dgDistPlayer(hrp.Position, p), tostring(p.Size), p.Transparency, tostring(p.Material)))
		end
	end
end

-- ================= ล็อกเลือดเต็ม (ฝั่งเรา) =================
-- เลือดจริงคุมที่เซิร์ฟเวอร์ ตัวนี้แก้ได้แค่ฝั่งเรา: ถ้าเกมเช็กเลือดจากฝั่งผู้เล่นถึงจะได้ผล
local GodLock = false
track(RunService.Heartbeat:Connect(function()
	if not GodLock then return end
	local hum = getHum()
	if hum and hum.Health > 0 and hum.Health < hum.MaxHealth then
		pcall(function() hum.Health = hum.MaxHealth end)
	end
end))

-- ================= Stop / Unload =================
local function Stop()
	running = false
	Config.AutoFight = false
	Target = nil
	if Collector then pcall(Collector.cleanup) end
	pcall(AimLock.stop)
	pcall(UnitESP.stop)
	pcall(restoreMisc)
	pcall(restoreAntiRagdoll)
	pcall(setInstantPrompt, false)
	AutoSkill.On = false
	DG.On = false
	GodLock = false
	skillToken = skillToken + 1
	for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
	table.clear(connections)
	table.clear(candidates)
	if WindowRef then pcall(function() WindowRef:Destroy() end) end
	if FallbackGui then pcall(function() FallbackGui:Destroy() end) end
	genv.KiroRaidStop = nil
	print("[Kiro] ปิดสคริปต์แล้ว")
end
genv.KiroRaidStop = Stop

-- ================= CRAFT (เมนูคราฟ) =================
-- อ่านสูตรจาก ReplicatedStorage.Crafting.Recipes ตอนรัน แล้วเรียก Crafting.Craft:InvokeServer
local Craft = { List = {}, Map = {}, Names = {}, Sel = nil, Times = 1, SkipCheck = false, Busy = false, Learned = nil }
do
	local folder = RS:FindFirstChild("Crafting")
	local remote = folder and folder:FindFirstChild("Craft")
	local recMod = folder and folder:FindFirstChild("Recipes")
	Craft.Remote = remote
	Craft.Notify = function() end

	local function say(title, text)
		print("[Kiro][Craft] " .. title .. ": " .. tostring(text))
		pcall(Craft.Notify, title, tostring(text))
	end
	Craft.say = say

	local NAME_F = { "Name", "Result", "Output", "Item", "Reward", "Id", "ID", "Title" }
	local ING_F = { "Ingredients", "Cost", "Costs", "Requires", "Requirements", "Materials", "Inputs", "Input", "Recipe", "Items", "Needs", "Need", "Price" }

	local function parseIng(t)
		local out = {}
		if type(t) ~= "table" then return out end
		for k, v in pairs(t) do
			if type(k) == "string" and type(v) == "number" then
				out[#out + 1] = { name = k, count = v }
			elseif type(v) == "table" then
				local n = v.Name or v.Item or v.Id or v.ID or v[1]
				local c = v.Amount or v.Count or v.Quantity or v.Qty or v.Need or v[2] or 1
				if type(n) == "string" then out[#out + 1] = { name = n, count = tonumber(c) or 1 } end
			elseif type(v) == "string" then
				out[#out + 1] = { name = v, count = 1 }
			end
		end
		table.sort(out, function(a, b) return a.name < b.name end)
		return out
	end

	local function strOf(v)
		if type(v) == "string" then return v end
		if type(v) == "table" then return v.Name or v.Item or v.Id or v.ID or v[1] end
		return nil
	end

	function Craft.load()
		table.clear(Craft.List); table.clear(Craft.Map); table.clear(Craft.Names)
		if not recMod then say("ไม่พบ", "ReplicatedStorage.Crafting.Recipes") return end
		local ok, data = pcall(require, recMod)
		if not ok or type(data) ~= "table" then say("อ่านสูตรไม่ได้", data) return end
		Craft.Raw = data
		if type(data.Recipes) == "table" then data = data.Recipes end
		local used = {}
		local keys = {}
		for k in pairs(data) do keys[#keys + 1] = k end
		table.sort(keys, function(a, b)
			if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then return a < b end
			return tostring(a) < tostring(b)
		end)
		for _, k in ipairs(keys) do
			local v = data[k]
			if type(v) == "table" then
				local name
				for _, f in ipairs(NAME_F) do
					local s = strOf(v[f])
					if s then name = s break end
				end
				if not name and type(k) == "string" then name = k end
				local ing = {}
				for _, f in ipairs(ING_F) do
					if type(v[f]) == "table" then ing = parseIng(v[f]) if #ing > 0 then break end end
				end
				name = name or ("สูตร " .. tostring(k))
				local disp = name
				if used[disp] then disp = name .. " #" .. tostring(k) end
				used[disp] = true
				local r = { key = k, name = name, disp = disp, ing = ing, id = v.Id or v.ID, raw = v }
				Craft.List[#Craft.List + 1] = r
				Craft.Map[disp] = r
				Craft.Names[#Craft.Names + 1] = disp
			end
		end
		print(string.format("[Kiro][Craft] โหลดสูตรได้ %d สูตร", #Craft.List))
	end

	-- นับของที่มี (Backpack/Character + หน้าต่าง Inventory)
	local function toolQty(t)
		for _, a in ipairs({ "Amount", "Count", "Quantity", "Stack", "Qty" }) do
			local v = t:GetAttribute(a)
			if type(v) == "number" then return v end
			local c = t:FindFirstChild(a)
			if c and c:IsA("ValueBase") and type(c.Value) == "number" then return c.Value end
		end
		return 1
	end
	function Craft.count(name)
		local low = string.lower(name)
		local n = 0
		for _, c in ipairs({ LP:FindFirstChildOfClass("Backpack"), LP.Character }) do
			if c then
				for _, t in ipairs(c:GetChildren()) do
					if t:IsA("Tool") and string.lower(t.Name) == low then n = n + toolQty(t) end
				end
			end
		end
		local g = 0
		local pg2 = LP:FindFirstChild("PlayerGui")
		local inv = pg2 and pg2:FindFirstChild("Inventory")
		local fr = inv and inv:FindFirstChild("Frame")
		local it = fr and fr:FindFirstChild(name)
		if it then
			g = 1
			for _, d in ipairs(it:GetDescendants()) do
				if d:IsA("ValueBase") and type(d.Value) == "number" and (d.Name == "Amount" or d.Name == "Count" or d.Name == "Quantity") then
					g = math.max(g, d.Value)
				elseif d:IsA("TextLabel") then
					local m = string.match(d.Text, "[xX]%s*(%d+)") or string.match(d.Text, "^%s*(%d+)%s*[xX]?%s*$")
					if m then g = math.max(g, tonumber(m)) end
				end
			end
		end
		return math.max(n, g)
	end

	function Craft.missing(r, times)
		local miss = {}
		for _, i in ipairs(r.ing) do
			local have, need = Craft.count(i.name), i.count * times
			if have < need then miss[#miss + 1] = string.format("%s (มี %d/ต้อง %d)", i.name, have, need) end
		end
		return miss
	end

	function Craft.describe(r)
		if not r then return "ยังไม่ได้เลือกไอเทม" end
		if #r.ing == 0 then return r.disp .. ": อ่านวัตถุดิบจากสูตรไม่ได้ (กดปริ้น Recipes แล้วส่งมาให้ดู)" end
		local parts = {}
		for _, i in ipairs(r.ing) do
			parts[#parts + 1] = string.format("%s x%d (มี %d)", i.name, i.count, Craft.count(i.name))
		end
		return r.disp .. " ต้องใช้: " .. table.concat(parts, ", ")
	end

	-- เรียนรู้รูปแบบอาร์กิวเมนต์จากการคราฟด้วยมือ 1 ครั้ง
	local function matchStyle(args)
		for i, a in ipairs(args) do
			for _, r in ipairs(Craft.List) do
				if a == r.key then return i, "key" end
				if r.id ~= nil and a == r.id then return i, "id" end
				if a == r.name then return i, "name" end
			end
		end
	end
	if remote and type(hookmetamethod) == "function" and type(getnamecallmethod) == "function" then
		pcall(function()
			local old
			old = hookmetamethod(game, "__namecall", function(self, ...)
				if running and self == remote and getnamecallmethod() == "InvokeServer"
					and (type(checkcaller) ~= "function" or not checkcaller()) then
					local args = table.pack(...)
					local pos, style = matchStyle(args)
					Craft.Learned = { args = args, pos = pos, style = style }
					task.defer(print, "[Kiro][Craft] จับอาร์กิวเมนต์คราฟของเกมได้ ตำแหน่ง", pos, "แบบ", style, "(ใช้ตามนี้ตอนคราฟ)")
				end
				return old(self, ...)
			end)
		end)
	end

	local function buildArgs(r)
		local L = Craft.Learned
		if L and L.pos then
			local args = table.pack(table.unpack(L.args, 1, L.args.n))
			args[L.pos] = (L.style == "name" and r.name) or (L.style == "id" and r.id) or r.key
			return args
		end
		return table.pack(r.key)
	end

	function Craft.run(times)
		if Craft.Busy then say("กำลังคราฟอยู่", "รอให้เสร็จก่อน") return end
		if not remote then say("ไม่พบ", "ReplicatedStorage.Crafting.Craft") return end
		local r = Craft.Sel and Craft.Map[Craft.Sel]
		if not r then say("ยังไม่ได้เลือก", "เลือกไอเทมที่จะคราฟก่อน") return end
		times = times or Craft.Times
		if not Craft.SkipCheck and #r.ing > 0 then
			local miss = Craft.missing(r, times)
			if #miss > 0 then
				say("ของไม่ครบ คราฟ " .. r.disp .. " x" .. times, table.concat(miss, " | "))
				return
			end
		end
		Craft.Busy = true
		task.spawn(function()
			local done = 0
			for i = 1, times do
				if not running then break end
				if not Craft.SkipCheck and #r.ing > 0 and #Craft.missing(r, 1) > 0 then
					say("ของหมดกลางคัน", string.format("คราฟ %s ได้ %d/%d | ขาด: %s", r.disp, done, times, table.concat(Craft.missing(r, 1), ", ")))
					break
				end
				local args = buildArgs(r)
				local ok, res = pcall(function() return remote:InvokeServer(table.unpack(args, 1, args.n)) end)
				if not ok then say("คราฟพลาด", res) break end
				if res == false or (type(res) == "table" and (res.Success == false or res.success == false or res.Error or res.error)) then
					local why = type(res) == "table" and tostring(res.Error or res.error or res.Message or res.message or "เซิร์ฟเวอร์ปฏิเสธ") or "เซิร์ฟเวอร์ปฏิเสธ"
					say("คราฟไม่สำเร็จ", string.format("%s ครั้งที่ %d: %s", r.disp, i, why))
					break
				end
				if type(res) == "string" and #res > 0 and not string.find(string.lower(res), "success") then
					print("[Kiro][Craft] เซิร์ฟเวอร์ตอบ:", res)
				end
				done = done + 1
				task.wait(0.4)
			end
			Craft.Busy = false
			say("คราฟเสร็จ", string.format("%s สำเร็จ %d/%d ครั้ง", r.disp, done, times))
		end)
	end

	function Craft.dumpRecipes()
		local function dump(t, ind, depth, out)
			if depth > 3 then return end
			for k, v in pairs(t) do
				if type(v) == "table" then
					out[#out + 1] = ind .. tostring(k) .. " = {"
					dump(v, ind .. "  ", depth + 1, out)
					out[#out + 1] = ind .. "}"
				else
					out[#out + 1] = ind .. tostring(k) .. " = " .. tostring(v)
				end
			end
		end
		local out = {}
		if type(Craft.Raw) == "table" then dump(Craft.Raw, "", 1, out) end
		local text = table.concat(out, "\n")
		if type(writefile) == "function" then pcall(writefile, "Kiro_Recipes.txt", text) end
		print("[Kiro][Craft] สูตรดิบ (" .. #out .. " บรรทัด) บันทึกที่ Kiro_Recipes.txt แล้ว")
		for i = 1, math.min(#out, 80) do print(out[i]) end
		if type(decompile) == "function" and folder then
			local cc = folder:FindFirstChild("CraftClient")
			if cc then
				local ok, src = pcall(decompile, cc)
				if ok and type(src) == "string" and type(writefile) == "function" then
					pcall(writefile, "Kiro_CraftClient.txt", src)
					print("[Kiro][Craft] บันทึกโค้ด CraftClient ที่ Kiro_CraftClient.txt แล้ว")
				end
			end
		end
	end

	Craft.load()
end

-- ================= UI (WindUI + Fallback) =================
local function buildFallbackRaidUI()
	local old = pg:FindFirstChild("KiroRaidFallback")
	if old then old:Destroy() end
	local sg = Instance.new("ScreenGui")
	sg.Name = "KiroRaidFallback"
	sg.ResetOnSpawn = false
	sg.DisplayOrder = 100
	sg.Parent = pg
	FallbackGui = sg

	local btn = Instance.new("TextButton")
	btn.Size = UDim2.fromOffset(180, 42)
	btn.Position = UDim2.new(0.03, 0, 0.42, 0)
	btn.BackgroundColor3 = Color3.fromRGB(165, 55, 55)
	btn.TextColor3 = Color3.new(1, 1, 1)
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = 12
	btn.Text = "Auto Raid: OFF"
	btn.Active = true
	btn.Draggable = true
	btn.Parent = sg
	Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 8)
	btn.MouseButton1Click:Connect(function()
		Config.AutoFight = not Config.AutoFight
		btn.Text = Config.AutoFight and "Auto Raid: ON" or "Auto Raid: OFF"
		btn.BackgroundColor3 = Config.AutoFight and Color3.fromRGB(35, 145, 95) or Color3.fromRGB(165, 55, 55)
	end)

	local btn2 = Instance.new("TextButton")
	btn2.Size = UDim2.fromOffset(180, 42)
	btn2.Position = UDim2.new(0.03, 0, 0.42, 50)
	btn2.BackgroundColor3 = Color3.fromRGB(165, 55, 55)
	btn2.TextColor3 = Color3.new(1, 1, 1)
	btn2.Font = Enum.Font.GothamBold
	btn2.TextSize = 12
	btn2.Text = "Auto Collect: OFF"
	btn2.Active = true
	btn2.Draggable = true
	btn2.Parent = sg
	Instance.new("UICorner", btn2).CornerRadius = UDim.new(0, 8)
	local collectOn = false
	btn2.MouseButton1Click:Connect(function()
		collectOn = not collectOn
		Collector.setAuto(collectOn)
		btn2.Text = collectOn and "Auto Collect: ON" or "Auto Collect: OFF"
		btn2.BackgroundColor3 = collectOn and Color3.fromRGB(35, 145, 95) or Color3.fromRGB(165, 55, 55)
	end)

	local btn3 = Instance.new("TextButton")
	btn3.Size = UDim2.fromOffset(180, 42)
	btn3.Position = UDim2.new(0.03, 0, 0.42, 100)
	btn3.BackgroundColor3 = Color3.fromRGB(165, 55, 55)
	btn3.TextColor3 = Color3.new(1, 1, 1)
	btn3.Font = Enum.Font.GothamBold
	btn3.TextSize = 12
	btn3.Text = "เก็บไอเทมอื่น: OFF"
	btn3.Active = true
	btn3.Draggable = true
	btn3.Parent = sg
	Instance.new("UICorner", btn3).CornerRadius = UDim.new(0, 8)
	local itemsOn = false
	btn3.MouseButton1Click:Connect(function()
		itemsOn = not itemsOn
		Collector.setItems(itemsOn)
		btn3.Text = itemsOn and "เก็บไอเทมอื่น: ON" or "เก็บไอเทมอื่น: OFF"
		btn3.BackgroundColor3 = itemsOn and Color3.fromRGB(35, 145, 95) or Color3.fromRGB(165, 55, 55)
	end)

	local btn4 = Instance.new("TextButton")
	btn4.Size = UDim2.fromOffset(180, 42)
	btn4.Position = UDim2.new(0.03, 0, 0.42, 150)
	btn4.BackgroundColor3 = Color3.fromRGB(165, 55, 55)
	btn4.TextColor3 = Color3.new(1, 1, 1)
	btn4.Font = Enum.Font.GothamBold
	btn4.TextSize = 12
	btn4.Text = "Farm ใกล้ตัว: OFF"
	btn4.Active = true
	btn4.Draggable = true
	btn4.Parent = sg
	Instance.new("UICorner", btn4).CornerRadius = UDim.new(0, 8)
	btn4.MouseButton1Click:Connect(function()
		Config.FarmNearby = not Config.FarmNearby
		holdPos = nil
		btn4.Text = Config.FarmNearby and "Farm ใกล้ตัว: ON" or "Farm ใกล้ตัว: OFF"
		btn4.BackgroundColor3 = Config.FarmNearby and Color3.fromRGB(35, 145, 95) or Color3.fromRGB(165, 55, 55)
	end)
end

local okUI = pcall(function()
	local WindUI = loadstring(game:HttpGet("https://github.com/Footagesus/WindUI/releases/latest/download/main.lua"))()
	local Window = WindUI:CreateWindow({ Title = "Kiro Hub | Raid & Collect", Author = "Kiro" })
	WindowRef = Window
	local MainTab = Window:Tab({ Title = "Auto Raid" })
	local SurvTab = Window:Tab({ Title = "หลบ & หนี" })
	local LogTab = Window:Tab({ Title = "ตั้งค่า & Log" })
	local MiscTab = Window:Tab({ Title = "Misc" })

	local function AddToggle(tab, title, default, cb)
		tab:Toggle({ Title = title, Value = default, Default = default, Callback = cb })
	end
	local function AddSlider(tab, title, min, max, default, cb)
		tab:Slider({
			Title = title,
			Value = { Min = min, Max = max, Default = default },
			Min = min, Max = max, Default = default,
			Callback = cb,
		})
	end
	local function AddButton(tab, title, cb)
		tab:Button({ Title = title, Callback = cb })
	end

	local function parseSel(v)
		local set = {}
		if type(v) == "string" then set[v] = true
		elseif type(v) == "table" then
			for k, x in pairs(v) do
				if type(x) == "string" then set[x] = true
				elseif type(x) == "boolean" and x and type(k) == "string" then set[k] = true
				elseif type(x) == "table" and type(x.Title) == "string" then set[x.Title] = true end
			end
		end
		return set
	end

	local function applySkills(set)
		Skills = set
		local arr = {}
		for n in pairs(set) do arr[#arr + 1] = n end
		table.sort(arr)
		Config.SkillList = arr
	end

	local function AddMulti(tab, title, values, defaults, apply)
		local ok = pcall(function()
			tab:Dropdown({
				Title = title, Values = values, Value = defaults, Multi = true, AllowNone = true,
				Callback = function(v) apply(parseSel(v)) end,
			})
		end)
		if not ok then
			warn("[Kiro] Multi dropdown ใช้ไม่ได้ ใช้สวิตช์รายสกิลแทน")
			local cur = {}
			for _, n in ipairs(defaults) do cur[n] = true end
			for _, n in ipairs(values) do
				AddToggle(tab, n, cur[n] == true, function(v) cur[n] = v or nil; apply(cur) end)
			end
		end
		apply(parseSel(defaults))
	end

	-- แท็บ Auto Raid
	AddToggle(MainTab, "Auto Fight (ระยะห่าง + สูง/ข้าง + หลบ + หนี + สกิล)", false, function(v) Config.AutoFight = v end)
	AddToggle(MainTab, "Farm มอนใกล้ตัว (นอกดัน ใช้ตำแหน่ง/หลบ/หนี/สกิลชุดเดียวกัน)", Config.FarmNearby, function(v)
		Config.FarmNearby = v
		holdPos = nil
	end)
	AddSlider(MainTab, "ระยะหามอนฟาร์ม (studs)", 30, 500, Config.FarmRange, function(v) Config.FarmRange = v end)
	AddToggle(MainTab, "ใช้สกิลอัตโนมัติ", Config.UseSkills, function(v) Config.UseSkills = v end)
	local function applyNumbers(set)
		NumSel = {}
		local arr = {}
		for k in pairs(set) do
			local n = tonumber(k)
			if n then
				NumSel[n] = true
				arr[#arr + 1] = n
			end
		end
		table.sort(arr)
		Config.SkillNumbers = arr
	end
	local numValues, numDefaults = {}, {}
	for i = 1, 7 do numValues[i] = tostring(i) end
	for _, n in ipairs(Config.SkillNumbers) do numDefaults[#numDefaults + 1] = tostring(n) end

	AddToggle(MainTab, "เลือกสกิลตามเลข 1-7 (ปิด = เลือกตามชื่อด้านล่าง)", Config.SkillByNumber, function(v) Config.SkillByNumber = v end)
	AddMulti(MainTab, "เลือกสกิลตามเลข (1-7)", numValues, numDefaults, applyNumbers)
	AddMulti(MainTab, "เลือกสกิลที่จะใช้ (ตามชื่อ)", skillValues, Config.SkillList, applySkills)

	pcall(function()
	MainTab:Input({
		Title = "กรองชื่อมอน (เว้นว่าง = ทั้งหมด)",
		Placeholder = "เช่น sans",
		Callback = function(v) Config.Keyword = tostring(v or "") end,
	})
end)

local modes = { "บน+ข้าง", "ล่าง+ข้าง", "บน", "ล่าง", "ข้าง" }
	local okDD = pcall(function()
		MainTab:Dropdown({
			Title = "เลือกตำแหน่งเทียบกับมอน",
			Values = modes,
			Value = Config.PositionMode,
			Callback = function(v)
				local chosen = type(v) == "table" and v[1] or v
				if chosen then Config.PositionMode = chosen end
			end,
		})
	end)
	if not okDD then
		local modeIdx = 1
		AddButton(MainTab, "สลับตำแหน่ง (กดวน)", function()
			modeIdx = (modeIdx % #modes) + 1
			Config.PositionMode = modes[modeIdx]
			print("[Kiro] ตำแหน่ง:", Config.PositionMode)
		end)
	end

	AddSlider(MainTab, "ระยะห่างจากมอน (studs)", 0, 80, Config.CombatDistance, function(v) Config.CombatDistance = v end)
	AddSlider(MainTab, "ความสูงบน/ล่าง (studs)", 4, 100, Config.Hover, function(v) Config.Hover = v end)
	AddSlider(MainTab, "เยื้องด้านข้าง (studs)", 0, 40, Config.SideOffset, function(v) Config.SideOffset = v end)
	AddToggle(MainTab, "บินนิ่งๆ (ขยับเฉพาะตอนสกิลเข้า)", Config.HoldStill, function(v) Config.HoldStill = v; holdPos = nil end)
	AddToggle(MainTab, "ให้ความสำคัญ DIEGO BRANDO ก่อน (ถ้าเจอ ทั้งในดัน/ฟาร์มรอบๆ)", Config.PrioritizeDiego, function(v) Config.PrioritizeDiego = v end)
	AddButton(MainTab, "ตรวจ DIEGO BRANDO ทำไมไม่ไป (ปริ้น F9)", diegoDiagnose)
	AddSlider(MainTab, "ขยับตามมอนเมื่อห่าง/ใกล้เกิน (studs)", 5, 60, Config.FollowTolerance, function(v) Config.FollowTolerance = v end)
	AddSlider(MainTab, "ความถี่ใช้สกิล (x0.05 วิ ยิ่งน้อยยิ่งเร็ว)", 2, 20,
		math.floor(Config.SkillDelay / 0.05 + 0.5), function(v) Config.SkillDelay = v * 0.05 end)
	AddButton(MainTab, "คุยกับ Sans (เปิดหน้าต่างเข้าดัน)", talkToSans)
	AddButton(MainTab, "รีเฟรชรายชื่อสกิลจากกระเป๋า", refreshSkills)
	AddButton(MainTab, "ปริ้นเลขสกิลตอนนี้ (F9)", function()
		local tools = skillTools()
		table.sort(tools, function(a, b) return toolSeq[a.Name] < toolSeq[b.Name] end)
		local map = numberedSkills()
		print("[Kiro] เลขสกิล -> ชื่อ:")
		for n = 1, 9 do
			if map[n] then print("  ", n, map[n], NumSel[n] and "(เลือกใช้)" or "") end
		end
		for _, t in ipairs(tools) do
			local attrs = {}
			for k, v in pairs(t:GetAttributes()) do attrs[#attrs + 1] = k .. "=" .. tostring(v) end
			print(string.format("  ลำดับ %d | %s | อยู่ใน %s | เลขที่ตรวจเจอ=%s | ToolTip=%q | attrs: %s",
				toolSeq[t.Name], t.Name, t.Parent and t.Parent.Name or "?", tostring(explicitNumber(t)), t.ToolTip, table.concat(attrs, ", ")))
		end
	end)
	AddButton(MainTab, "รีเซ็ตลำดับเลขสกิล (กดตอนไม่ได้ถือสกิลอยู่)", function()
		toolSeq, toolSeqN = {}, 0
		skillTools()
		print("[Kiro] รีเซ็ตลำดับเลขสกิลแล้ว")
	end)
	AddButton(MainTab, "ปริ้นมอนที่พบตอนนี้ (F9)", function()
		local hrp0 = GetHRP(LP.Character)
		local list = (inRaid() or not hrp0) and findEnemies() or findNearbyMobs(hrp0.Position, Config.FarmRange)
		print("[Kiro] พบมอน:", #list, "| ในดัน:", tostring(inRaid()), "| โหมด:", Config.PositionMode, "| ห่าง:", Config.CombatDistance)
		for i, m in ipairs(list) do if i <= 15 then print("  ", m:GetFullName()) end end
	end)

	-- แท็บ หลบ & หนี
	AddToggle(SurvTab, "หลบสกิลมอนอัตโนมัติ", Config.DodgeEnabled, function(v) Config.DodgeEnabled = v end)
	AddSlider(SurvTab, "รัศมีตรวจจับสกิลหลบ (studs)", 5, 35, Config.DodgeRadius, function(v) Config.DodgeRadius = v end)
	AddToggle(SurvTab, "หนีตาม % เลือดอัตโนมัติ", Config.RetreatEnabled, function(v) Config.RetreatEnabled = v end)
	AddSlider(SurvTab, "หนีเมื่อเลือดต่ำกว่า (%)", 10, 90, Config.RetreatHPPercent, function(v) Config.RetreatHPPercent = v end)
	AddSlider(SurvTab, "ระยะถอยห่างจากมอน (studs)", 25, 150, Config.RetreatDistance, function(v) Config.RetreatDistance = v end)
	AddSlider(SurvTab, "ความสูงตอนถอยหนี (studs)", 0, 40, Config.RetreatHeight, function(v) Config.RetreatHeight = v end)

	-- แท็บ Misc
	AddToggle(MiscTab, "เพิ่มความเร็ววิ่ง", Misc.SpeedOn, function(v) Misc.SpeedOn = v end)
	AddSlider(MiscTab, "ความเร็ววิ่ง (WalkSpeed)", 16, 300, Misc.Speed, function(v) Misc.Speed = v end)
	AddToggle(MiscTab, "เพิ่มความสูงกระโดด", Misc.JumpOn, function(v) Misc.JumpOn = v end)
	AddSlider(MiscTab, "แรงกระโดด (JumpPower)", 50, 400, Misc.Jump, function(v) Misc.Jump = v end)
	AddToggle(MiscTab, "Instant Prompt (กดปุ่มทีเดียวติด ไม่ต้องกดค้าง)", Misc.InstantPrompt, function(v) setInstantPrompt(v) end)
	AddToggle(MiscTab, "กันล้ม/กันสตั๊น ตอนต่อสู้ (Anti-Ragdoll)", Misc.AntiRagdoll, function(v) Misc.AntiRagdoll = v end)
	AddToggle(MiscTab, "เก็บเฉพาะ Cursed Present (วาร์ปไปเปิดทั้งแมพ)", false, function(v) Collector.setCursed(v) end)
	AddSlider(MiscTab, "ระยะเก็บ Cursed Present (studs)", 50, 2000, 1000, function(v) Collector.setCursedRange(v) end)

	-- ---- Auto Skill (สกิล 1-7) ----
	local skillNames = {}
	for i = 1, 7 do skillNames[i] = "สกิล " .. i end
	local function applySkillSel(set)
		local sel = {}
		for n in pairs(set) do
			local i = tonumber(tostring(n):match("%d+"))
			if i and i >= 1 and i <= 7 then sel[i] = true end
		end
		AutoSkill.Selected = sel
	end
	AddMulti(MiscTab, "เลือกสกิลที่จะใช้ (1-7)", skillNames, { skillNames[1] }, applySkillSel)
	AddToggle(MiscTab, "Auto Skill (เปิด/ปิด)", false, function(v) setAutoSkill(v) end)
	AddSlider(MiscTab, "ความถี่ใช้สกิล (x0.05 วินาที ยิ่งน้อยยิ่งเร็ว)", 2, 40, math.floor(AutoSkill.Delay / 0.05 + 0.5), function(v) AutoSkill.Delay = v * 0.05 end)
	AddToggle(MiscTab, "โหมด Tool (แนะนำ: ใช้เฉพาะ Tool สกิล ไม่ยุ่งกับไอเทม) - ปิด = กดปุ่มเลข 1-7 ซึ่งอาจสลับไปถือไอเทม", AutoSkill.ToolMode, function(v) AutoSkill.ToolMode = v end)
	AddButton(MiscTab, "ปริ้นว่า สกิล 1-7 คืออะไร (F9)", skPrintMap)

	-- ---- Auto ตี DIEGO BRANDO ----
	AddToggle(MiscTab, "Auto ตี DIEGO BRANDO (ยืนพื้น + วาร์ปหลบสกิล)", false, function(v) setDiego(v) end)
	AddToggle(MiscTab, "หลบสกิลบอสอัตโนมัติ", DG.Dodge, function(v) DG.Dodge = v end)
	AddSlider(MiscTab, "ระยะยืนจากบอส (studs)", 3, 20, DG.Melee, function(v) DG.Melee = v; dgHold = nil end)
	AddSlider(MiscTab, "ระยะปลอดภัยจากสกิล (studs)", 3, 25, DG.Margin, function(v) DG.Margin = v end)
	AddSlider(MiscTab, "ล็อกจุดยืนใหม่เมื่อบอสเดินห่างเกิน (studs)", 4, 40, DG.Follow, function(v) DG.Follow = v end)
	AddSlider(MiscTab, "ความถี่ตี (x0.05 วินาที ยิ่งน้อยยิ่งเร็ว)", 1, 10, math.floor(DG.AttackDelay / 0.05 + 0.5), function(v) DG.AttackDelay = v * 0.05 end)
	AddToggle(MiscTab, "คลิกซ้ายจำลอง (ไม่แนะนำบนมือถือ: ทำให้กดหน้าจอเองไม่ได้)", DG.AlsoClick, function(v) DG.AlsoClick = v end)
	AddButton(MiscTab, "ปริ้นของอันตรายใกล้บอส (F9)", dgPrintThreats)
	AddSlider(MiscTab, "ถอยหนีบอสเมื่อเลือดต่ำกว่า (%) 0 = ปิด", 0, 90, DG.EscapeHP, function(v) DG.EscapeHP = v end)
	AddSlider(MiscTab, "ถอยห่างจากบอส (studs)", 30, 250, DG.EscapeDist, function(v) DG.EscapeDist = v end)
	AddToggle(MiscTab, "ล็อกเลือดเต็ม (ทดสอบ: ได้ผลเฉพาะถ้าเกมเช็กเลือดฝั่งเรา)", false, function(v) GodLock = v end)
	AddToggle(MiscTab, "Debug desync (ปริ้นลง F9 เมื่อตำแหน่งจริงไม่ตรงที่สั่ง)", Misc.DebugDesync, function(v)
		Misc.DebugDesync = v
		driftCount = 0
	end)

	-- ดักหน้า (ล็อกสกิลใส่มอน/บอส)
	AddToggle(MiscTab, "ดักหน้า: ล็อกสกิลใส่มอน/บอส", AimLock.On, function(v) if v then AimLock.On = true else AimLock.stop() end end)
	AddSlider(MiscTab, "ดักหน้า: ความเร็วกระสุน (0 = โดนทันที)", 0, 500, AimLock.ProjectileSpeed, function(v) AimLock.ProjectileSpeed = v end)
	AddSlider(MiscTab, "ดักหน้า: เวลาง้างสกิล (x0.1 วินาที)", 0, 20, 0, function(v) AimLock.CastDelay = v * 0.1 end)
	AddSlider(MiscTab, "ดักหน้า: ล็อกกล้องค้าง (x0.05 วินาที)", 2, 30, 7, function(v) AimLock.Hold = v * 0.05 end)
	AddSlider(MiscTab, "ดักหน้า: ระยะล็อกเป้า (studs)", 30, 500, AimLock.Range, function(v) AimLock.Range = v end)

	-- ESP
	AddToggle(MiscTab, "ESP ผู้เล่น (ชื่อ/เลือด/ระยะ)", false, function(v) UnitESP.Players = v end)
	AddToggle(MiscTab, "ESP บอส (ชื่อ/เลือด/ระยะ)", false, function(v) UnitESP.Boss = v end)
	AddSlider(MiscTab, "ESP: ระยะแสดงสูงสุด", 100, 5000, UnitESP.MaxDist, function(v) UnitESP.MaxDist = v end)

	-- แท็บ ตั้งค่า & Log
	AddButton(LogTab, "💾 บันทึกค่าตั้งค่า", function()
		print(saveConfig() and "[Kiro] บันทึกค่าแล้ว" or "[Kiro] บันทึกไม่ได้ (executor ไม่รองรับ writefile)")
	end)
	AddButton(LogTab, "📋 คัดลอก log ปุ่ม/สถานะห้อง", function()
		local text = table.concat(clickLog, "\n")
		if type(setclipboard) == "function" then
			setclipboard(text)
			print("[Kiro] คัดลอกแล้ว", #clickLog, "บรรทัด")
		elseif type(writefile) == "function" then
			pcall(writefile, "Kiro_Raid_log.txt", text)
			print("[Kiro] บันทึกไฟล์ Kiro_Raid_log.txt แล้ว")
		else
			print(text)
		end
	end)
	AddButton(LogTab, "ล้าง log", function() table.clear(clickLog) end)
	AddButton(LogTab, "❌ ปิดสคริปต์ (Unload)", Stop)

	-- แท็บ Craft
	local CraftTab = Window:Tab({ Title = "Craft" })
	Craft.Notify = function(title, text)
		pcall(function() WindUI:Notify({ Title = title, Content = text, Duration = 6 }) end)
	end
	local craftDD
	local function pickCraft(v)
		local chosen = type(v) == "table" and v[1] or v
		if type(chosen) == "string" and Craft.Map[chosen] then
			Craft.Sel = chosen
			print("[Kiro][Craft] " .. Craft.describe(Craft.Map[chosen]))
		end
	end
	pcall(function()
		CraftTab:Input({
			Title = "พิมพ์ชื่อค้นหาไอเทมที่จะคราฟ",
			Placeholder = "เช่น rune",
			Callback = function(text)
				local q = string.lower(tostring(text or ""))
				local list = {}
				for _, n in ipairs(Craft.Names) do
					if q == "" or string.find(string.lower(n), q, 1, true) then list[#list + 1] = n end
				end
				if #list == 0 then Craft.say("ค้นหา", "ไม่พบไอเทมชื่อ \"" .. q .. "\"") return end
				if craftDD then pcall(function() craftDD:Refresh(list) end) end
				if #list == 1 then
					pickCraft(list[1])
					if craftDD then pcall(function() craftDD:Select(list[1]) end) end
				end
			end,
		})
	end)
	local okCD = pcall(function()
		craftDD = CraftTab:Dropdown({
			Title = "เลือกไอเทมที่จะคราฟ",
			Values = #Craft.Names > 0 and Craft.Names or { "(ไม่พบสูตร)" },
			Value = Craft.Names[1],
			Callback = pickCraft,
		})
	end)
	if not okCD then warn("[Kiro] Dropdown คราฟใช้ไม่ได้") end
	pcall(function()
		CraftTab:Dropdown({
			Title = "จำนวนครั้งที่คราฟ",
			Values = { "1 ครั้ง", "10 ครั้ง" },
			Value = "1 ครั้ง",
			Callback = function(v)
				local c = type(v) == "table" and v[1] or v
				Craft.Times = (c == "10 ครั้ง") and 10 or 1
			end,
		})
	end)
	AddButton(CraftTab, "🔨 คราฟ (ตามจำนวนครั้งที่เลือก)", function() Craft.run() end)
	AddButton(CraftTab, "คราฟ 1 ครั้ง", function() Craft.run(1) end)
	AddButton(CraftTab, "คราฟ 10 ครั้ง", function() Craft.run(10) end)
	AddButton(CraftTab, "ดูวัตถุดิบที่ต้องใช้/ที่มี", function()
		local r = Craft.Sel and Craft.Map[Craft.Sel]
		Craft.say(r and r.disp or "คราฟ", Craft.describe(r))
	end)
	AddToggle(CraftTab, "ข้ามการเช็คของ (ใช้ถ้านับของผิด)", false, function(v) Craft.SkipCheck = v end)
	AddButton(CraftTab, "โหลดสูตรใหม่", function()
		Craft.load()
		if craftDD then pcall(function() craftDD:Refresh(Craft.Names) end) end
	end)
	AddButton(CraftTab, "ปริ้นสูตรดิบ/CraftClient (F9 + ไฟล์)", Craft.dumpRecipes)

	local okC, errC = pcall(function()
		Collector.buildUI(Window, { AddToggle = AddToggle, AddSlider = AddSlider, AddButton = AddButton, AddMulti = AddMulti })
	end)
	if not okC then warn("[Kiro] สร้างแท็บเก็บของไม่สำเร็จ:", errC) end
end)

if not okUI then
	warn("[Kiro] WindUI โหลดไม่สำเร็จ ใช้ปุ่มสำรองแทน")
	if WindowRef then
		pcall(function() WindowRef:Destroy() end)
		WindowRef = nil
	end
	buildFallbackRaidUI()
end
