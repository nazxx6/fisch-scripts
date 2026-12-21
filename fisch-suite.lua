--!nocheck
-- language: Luau (Roblox executor script)
-- game: Fisch (PlaceVersion 5350 / 1.83.0) — suite auto-fish tervalidasi dump live v2
-- executor: Delta (VIM untuk klik GUI & tahan reel, fallback mouse1press)
-- jejak: tanpa hook, tanpa edit metatable, tanpa CoreGui; GUI di PlayerGui nama generik
-- kalibrasi live:
--   rod    = Tool tag 'RodTool' / nama '... Rod' di Backpack atau Character
--   bobber = MeshPart tag 'BobberPart' (attr EquippedBobber=Stock)
--   shake  = ScreenGui 'shakeui' -> safezone.default (ImageButton, title "SHAKE")
--   reel   = ScreenGui 'reel' (attr reelstyle=default) -> bar.fish vs bar.playerbar
-- pemakaian: khusus akun alt. F1 toggle auto-fish, F2 sembunyikan/tampilkan GUI.

local Players            = game:GetService("Players")
local UIS                = game:GetService("UserInputService")
local TweenService       = game:GetService("TweenService")
local ReplicatedStorage  = game:GetService("ReplicatedStorage")
local CollectionService  = game:GetService("CollectionService")

local LP = Players.LocalPlayer
local PG = LP:WaitForChild("PlayerGui")

-- [1] KONFIGURASI -----------------------------------------------------
local CFG = {
    discovery       = true,

    preferVIM       = true,   -- klik & tahan lewat VirtualInputManager
    autoEquip       = true,   -- pilih rod dari tas otomatis
    humanize        = true,   -- jeda acak & sesekali meleset

    castHold        = { 0.42, 0.78 },
    castSettle      = { 0.85, 1.50 },
    castConfirm     = 3.0,    -- tunggu tag BobberPart muncul setelah cast
    biteTimeout     = 45,
    bitePoll        = { 0.07, 0.12 },

    autoShake       = true,   -- klik tombol SHAKE selama menunggu gigitan
    shakeGap        = { 0.28, 0.55 },
    shakeSkipChance = 0.12,   -- sesekali lewatkan 1 kesempatan (manusiawi)

    reelHoldMilli   = { 0.045, 0.085 }, -- periode update keputusan saat reel
    reelDeadzone    = 6,                -- px toleransi posisi playerbar vs fish
    reelMaxTime     = 32,
    missChance      = 0.05,

    idleEveryCycles = { 4, 9 },
    idlePause       = { 2.0, 8.0 },
    sessionSeconds  = { 18 * 60, 34 * 60 },
    breakSeconds    = { 2 * 60, 6 * 60 },
    maxFailures     = 6,

    rodHints        = { "rod" },
    bobberHints     = { "bobber" },
    minigameHints   = { "reel", "minigame", "fishgame", "reelbar" },
    biteTextHints   = { "click & hold", "tap & hold", "reel in" },
    remoteDumpLimit = 200,
}

local STATE = {
    enabled       = false,
    catches       = 0,
    sessionActive = false,
    sessionStart  = 0,
    armAt         = 0,
}

-- [2] UTIL & INPUT ----------------------------------------------------
local function new(className, props, parent)
    local o = Instance.new(className)
    for k, v in pairs(props) do o[k] = v end
    if parent then o.Parent = parent end
    return o
end

local function rng(a, b) return a + (b - a) * math.random() end
local function jit(a, b)
    if CFG.humanize then return rng(a, b) end
    return (a + b) * 0.5
end
local function jitT(t) return jit(t[1], t[2]) end

local function nameMatches(name, hints)
    local n = tostring(name):lower()
    for _, h in ipairs(hints) do
        if n:find(h, 1, true) then return true end
    end
    return false
end

local function hasTag(inst, tag)
    local ok, has = pcall(function() return CollectionService:HasTag(inst, tag) end)
    return ok and has
end

local function getRoot()
    local char = LP.Character
    if not char then return nil end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if not hum or hum.Health <= 0 then return nil end
    return char:FindFirstChild("HumanoidRootPart")
end

local VIM = nil
pcall(function() VIM = game:GetService("VirtualInputManager") end)
local warnedInput = false

local function hasInput()
    if CFG.preferVIM and VIM then return true end
    if type(mouse1press) == "function" and type(mouse1release) == "function" then return true end
    if not warnedInput then
        warnedInput = true
        print("[fisch] tidak ada metode input yang tersedia di executor ini")
    end
    return false
end

local function vimEvent(isDown)
    if not VIM then return false end
    local cam = workspace.CurrentCamera
    if not cam then return false end
    local vp = cam.ViewportSize
    return pcall(function()
        VIM:SendMouseButtonEvent(vp.X * 0.5, vp.Y * 0.5, 0, isDown, game, 0)
    end)
end

local function mouseDown()
    if CFG.preferVIM and vimEvent(true) then return end
    if type(mouse1press) == "function" then mouse1press() end
end

local function mouseUp()
    if CFG.preferVIM and vimEvent(false) then return end
    if type(mouse1release) == "function" then mouse1release() end
end

-- klik kiri cepat di koordinat layar (untuk tombol SHAKE)
local function clickAt(x, y)
    if not (CFG.preferVIM and VIM) then return false end
    local cam = workspace.CurrentCamera
    if not cam then return false end
    local vp = cam.ViewportSize
    local cx = math.clamp(x, 1, vp.X - 1)
    local cy = math.clamp(y, 1, vp.Y - 1)
    local ok = pcall(function()
        VIM:SendMouseButtonEvent(cx, cy, 0, true, game, 0)
        task.wait(jit(0.035, 0.075))
        VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 0)
    end)
    return ok
end

-- [3] DISCOVERY & DUMP -----------------------------------------------
local remotesDumped = false
local function dumpRemotes()
    if remotesDumped then return end
    remotesDumped = true
    local n = 0
    for _, container in ipairs({ ReplicatedStorage, workspace }) do
        for _, d in ipairs(container:GetDescendants()) do
            if d:IsA("RemoteEvent") or d:IsA("RemoteFunction") or d:IsA("UnreliableRemoteEvent") then
                n += 1
                if n <= CFG.remoteDumpLimit then
                    print("[fisch] remote " .. d.ClassName .. " " .. d:GetFullName())
                end
            end
        end
    end
end

local function dumpUiVisible()
    local lines = 0
    local function walk(root, depth)
        if depth > 3 or lines >= 120 then return end
        for _, c in ipairs(root:GetChildren()) do
            if c:IsA("GuiObject") and c.Visible and c.AbsoluteSize.X > 0 then
                lines += 1
                if lines >= 120 then print("[fisch] ... (terpotong)") return end
                print(string.format("%s%s '%s' %dx%d",
                    string.rep("  ", depth), c.ClassName, c.Name,
                    math.floor(c.AbsoluteSize.X), math.floor(c.AbsoluteSize.Y)))
                walk(c, depth + 1)
            end
        end
    end
    for _, sg in ipairs(PG:GetChildren()) do
        if sg:IsA("ScreenGui") and sg.Enabled then
            print("[fisch] ScreenGui " .. sg.Name)
            walk(sg, 1)
        end
    end
end

-- [4] DETEKSI (terkalibrasi dari dump 1.83.0 / PlaceVersion 5350) -----
local function rodEquipped(tool)
    return tool ~= nil and (hasTag(tool, "RodTool") or nameMatches(tool.Name, CFG.rodHints))
end

local function reelRoot(sg)
    if not (sg and sg:IsA("ScreenGui") and sg.Enabled) then return false end
    if sg.Name == "reel" then return true end
    local ok, style = pcall(function() return sg:GetAttribute("reelstyle") end)
    if ok and style ~= nil then return true end
    return false
end

local function reelGui()
    for _, ch in ipairs(PG:GetChildren()) do
        if reelRoot(ch) then return ch end
    end
    return nil
end

local learnedMinigame = nil

local function findMinigame()
    local r = reelGui()
    if r then
        learnedMinigame = r
        return r
    end
    if learnedMinigame and learnedMinigame.Parent and learnedMinigame.Enabled then
        return learnedMinigame
    end
    learnedMinigame = nil
    for _, ch in ipairs(PG:GetChildren()) do
        if ch:IsA("ScreenGui") and ch.Enabled and nameMatches(ch.Name, CFG.minigameHints) then
            learnedMinigame = ch
            print("[fisch] minigame terdeteksi (petunjuk):", ch:GetFullName())
            return ch
        end
    end
    return nil
end

local function bitePrompt()
    for _, d in ipairs(PG:GetDescendants()) do
        if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Visible
            and d.AbsoluteSize.X > 0 then
            local t = (d.Text or ""):lower()
            for _, h in ipairs(CFG.biteTextHints) do
                if t == h or t:find(h, 1, true) then return true end
            end
        end
    end
    return false
end

local function bobberPresent()
    local ok, list = pcall(function() return CollectionService:GetTagged("BobberPart") end)
    if not ok or type(list) ~= "table" then return false end
    local root = getRoot()
    for _, d in ipairs(list) do
        if d and d:IsA("BasePart") and d.Parent then
            if root then
                local okp, pos = pcall(function() return d.Position end)
                if okp and (pos - root.Position).Magnitude < 260 then return true end
            else
                return true
            end
        end
    end
    return false
end

-- cari tombol SHAKE yang sedang tampil (shakeui.safezone.default)
local function findShakeButton()
    local sg = PG:FindFirstChild("shakeui")
    if not (sg and sg:IsA("ScreenGui") and sg.Enabled) then return nil end
    local fallback
    for _, d in ipairs(sg:GetDescendants()) do
        if d:IsA("GuiButton") and d.Visible then
            if d.Name == "default" then return d end
            fallback = fallback or d
        end
    end
    return fallback
end

-- posisi x tengah fish & playerbar di layar (untuk kendali reel)
local function readReel(r)
    if not r then return nil end
    local bar = r:FindFirstChild("bar") or r:FindFirstChild("bar", true)
    if not bar then return nil end
    local fish = bar:FindFirstChild("fish") or bar:FindFirstChild("fish", true)
    local pbar = bar:FindFirstChild("playerbar") or bar:FindFirstChild("playerbar", true)
    if not (fish and pbar) then return nil end
    local ok, fx, px = pcall(function()
        return fish.AbsolutePosition.X + fish.AbsoluteSize.X * 0.5,
               pbar.AbsolutePosition.X + pbar.AbsoluteSize.X * 0.5
    end)
    if not ok or type(fx) ~= "number" or type(px) ~= "number" then return nil end
    return fx, px
end

-- [5] GUI -------------------------------------------------------------
local BG       = Color3.fromRGB(16, 18, 24)
local PANEL    = Color3.fromRGB(25, 28, 36)
local PANEL_HI = Color3.fromRGB(34, 38, 49)
local TEXT     = Color3.fromRGB(235, 238, 245)
local MUTED    = Color3.fromRGB(140, 146, 160)
local GREEN    = Color3.fromRGB(72, 199, 116)
local GREY     = Color3.fromRGB(74, 78, 92)

local gui = new("ScreenGui", {
    Name           = "FishTools",
    ResetOnSpawn   = false,
    IgnoreGuiInset = true,
    DisplayOrder   = 50,
    Enabled        = true,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, PG)

-- sembunyikan = lepas total dari PlayerGui (bukan cuma Enabled=false)
local function setGuiVisible(v)
    if v then
        if not gui.Parent then gui.Parent = PG end
        gui.Enabled = true
    else
        gui.Parent = nil
    end
end

local main = new("Frame", {
    Name             = "Panel",
    Size             = UDim2.fromOffset(280, 328),
    Position         = UDim2.new(0, 24, 0, 24),
    BackgroundColor3 = BG,
    BorderSizePixel  = 0,
}, gui)
new("UICorner", { CornerRadius = UDim.new(0, 12) }, main)
new("UIStroke", { Color = Color3.fromRGB(255, 255, 255), Transparency = 0.9, Thickness = 1 }, main)

local header = new("Frame", {
    Name             = "Header",
    Size             = UDim2.new(1, 0, 0, 38),
    BackgroundColor3 = BG,
    BorderSizePixel  = 0,
    Active           = true,
}, main)
new("UICorner", { CornerRadius = UDim.new(0, 12) }, header)

new("TextLabel", {
    Name                   = "Title",
    Position               = UDim2.fromOffset(14, 0),
    Size                   = UDim2.new(1, -52, 1, 0),
    BackgroundTransparency = 1,
    Font                   = Enum.Font.GothamBold,
    TextSize               = 14,
    TextColor3             = TEXT,
    TextXAlignment         = Enum.TextXAlignment.Left,
    Text                   = "Fisch — Suite",
}, header)

local minBtn = new("TextButton", {
    Name             = "Minimize",
    Position         = UDim2.new(1, -34, 0, 6),
    Size             = UDim2.fromOffset(26, 26),
    BackgroundColor3 = PANEL_HI,
    BorderSizePixel  = 0,
    AutoButtonColor  = false,
    Font             = Enum.Font.GothamBold,
    TextSize         = 16,
    TextColor3       = TEXT,
    Text             = "–",
}, header)
new("UICorner", { CornerRadius = UDim.new(0, 7) }, minBtn)

local function makeRow(y, titleText, hintText)
    local row = new("Frame", {
        Name             = "Row_" .. titleText,
        Position         = UDim2.fromOffset(14, y),
        Size             = UDim2.fromOffset(252, 40),
        BackgroundColor3 = PANEL,
        BorderSizePixel  = 0,
    }, main)
    new("UICorner", { CornerRadius = UDim.new(0, 10) }, row)
    new("UIStroke", { Color = Color3.fromRGB(255, 255, 255), Transparency = 0.94, Thickness = 1 }, row)

    new("TextLabel", {
        Position               = UDim2.fromOffset(12, 5),
        Size                   = UDim2.fromOffset(170, 16),
        BackgroundTransparency = 1,
        Font                   = Enum.Font.GothamBold,
        TextSize               = 13,
        TextColor3             = TEXT,
        TextXAlignment         = Enum.TextXAlignment.Left,
        Text                   = titleText,
    }, row)

    new("TextLabel", {
        Position               = UDim2.fromOffset(12, 21),
        Size                   = UDim2.fromOffset(180, 12),
        BackgroundTransparency = 1,
        Font                   = Enum.Font.Gotham,
        TextSize               = 10,
        TextColor3             = MUTED,
        TextXAlignment         = Enum.TextXAlignment.Left,
        Text                   = hintText,
    }, row)

    local btn = new("TextButton", {
        Position         = UDim2.new(1, -58, 0, 8),
        Size             = UDim2.fromOffset(46, 24),
        BackgroundColor3 = GREY,
        BorderSizePixel  = 0,
        AutoButtonColor  = false,
        Text             = "",
    }, row)
    new("UICorner", { CornerRadius = UDim.new(0, 12) }, btn)

    local knob = new("Frame", {
        Position         = UDim2.new(0, 3, 0, 3),
        Size             = UDim2.fromOffset(18, 18),
        BackgroundColor3 = Color3.fromRGB(245, 247, 250),
        BorderSizePixel  = 0,
    }, btn)
    new("UICorner", { CornerRadius = UDim.new(0, 9) }, knob)

    return { btn = btn, knob = knob }
end

local rowAuto  = makeRow(46,  "Auto-Fish",       "Cast, shake, reel otomatis")
local rowEquip = makeRow(90,  "Auto-Equip Rod",  "Pilih rod dari tas")
local rowHuman = makeRow(134, "Mode Manusiawi",  "Jeda acak & sesekali meleset")

local function makeButton(x, w, text, onClick)
    local b = new("TextButton", {
        Position         = UDim2.fromOffset(x, 182),
        Size             = UDim2.fromOffset(w, 28),
        BackgroundColor3 = PANEL_HI,
        BorderSizePixel  = 0,
        AutoButtonColor  = false,
        Font             = Enum.Font.GothamBold,
        TextSize         = 11,
        TextColor3       = TEXT,
        Text             = text,
    }, main)
    new("UICorner", { CornerRadius = UDim.new(0, 8) }, b)
    new("UIStroke", { Color = Color3.fromRGB(255, 255, 255), Transparency = 0.94, Thickness = 1 }, b)
    b.MouseButton1Click:Connect(onClick)
    return b
end

makeButton(14, 122, "Dump Remote", function()
    remotesDumped = false
    dumpRemotes()
end)
makeButton(144, 122, "Dump UI", function()
    dumpUiVisible()
end)

local statusLabel = new("TextLabel", {
    Name                   = "Status",
    Position               = UDim2.fromOffset(14, 220),
    Size                   = UDim2.fromOffset(252, 14),
    BackgroundTransparency = 1,
    Font                   = Enum.Font.Gotham,
    TextSize               = 11,
    TextColor3             = MUTED,
    TextXAlignment         = Enum.TextXAlignment.Left,
    Text                   = "Status: Diam",
}, main)

local statsLabel = new("TextLabel", {
    Name                   = "Stats",
    Position               = UDim2.fromOffset(14, 238),
    Size                   = UDim2.fromOffset(120, 16),
    BackgroundTransparency = 1,
    Font                   = Enum.Font.GothamBold,
    TextSize               = 12,
    TextColor3             = TEXT,
    TextXAlignment         = Enum.TextXAlignment.Left,
    Text                   = "Tangkapan: 0",
}, main)

local sessionLabel = new("TextLabel", {
    Name                   = "Session",
    Position               = UDim2.new(1, -134, 0, 238),
    Size                   = UDim2.fromOffset(120, 16),
    BackgroundTransparency = 1,
    Font                   = Enum.Font.Gotham,
    TextSize               = 12,
    TextColor3             = MUTED,
    TextXAlignment         = Enum.TextXAlignment.Right,
    Text                   = "Sesi: —",
}, main)

new("TextLabel", {
    Name                   = "Footer",
    Position               = UDim2.fromOffset(14, 262),
    Size                   = UDim2.fromOffset(252, 52),
    BackgroundTransparency = 1,
    Font                   = Enum.Font.Gotham,
    TextSize               = 10,
    TextColor3             = MUTED,
    TextWrapped            = true,
    TextXAlignment         = Enum.TextXAlignment.Left,
    TextYAlignment         = Enum.TextYAlignment.Top,
    Text                   = "F1 = toggle auto-fish · F2 = sembunyikan/tampilkan GUI\nShake: klik shakeui.default · Reel: tahan saat fish di kanan playerbar.\nKalibrasi ulang via Dump Remote/UI tiap update.",
}, main)

-- drag window lewat header
local dragging, dragStart, startPos = false, nil, nil
header.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging, dragStart, startPos = true, input.Position, main.Position
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then dragging = false end
        end)
    end
end)
UIS.InputChanged:Connect(function(input)
    if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
        local d = input.Position - dragStart
        main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X,
                                  startPos.Y.Scale, startPos.Y.Offset + d.Y)
    end
end)
minBtn.MouseButton1Click:Connect(function()
    setGuiVisible(false)
end)

local function setToggleVisual(handle, on)
    handle.btn.BackgroundColor3 = on and GREEN or GREY
    local goal = on and UDim2.new(1, -21, 0, 3) or UDim2.new(0, 3, 0, 3)
    TweenService:Create(handle.knob, TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
        { Position = goal }):Play()
end
local function setStatus(text) statusLabel.Text = "Status: " .. text end
local function setCatches(n) statsLabel.Text = ("Tangkapan: %d"):format(n) end

local function setAuto(on)
    STATE.enabled = on
    setToggleVisual(rowAuto, on)
    if on then
        STATE.armAt = os.clock() + 1.5
        setStatus("Menunggu...")
        print("[fisch] auto-fish AKTIF")
    else
        mouseUp()
        setStatus("Diam")
        print("[fisch] auto-fish MATI")
    end
end

rowAuto.btn.MouseButton1Click:Connect(function()
    setAuto(not STATE.enabled)
end)
rowEquip.btn.MouseButton1Click:Connect(function()
    CFG.autoEquip = not CFG.autoEquip
    setToggleVisual(rowEquip, CFG.autoEquip)
    print("[fisch] auto-equip rod", CFG.autoEquip and "AKTIF" or "MATI")
end)
rowHuman.btn.MouseButton1Click:Connect(function()
    CFG.humanize = not CFG.humanize
    setToggleVisual(rowHuman, CFG.humanize)
    print("[fisch] mode manusiawi", CFG.humanize and "AKTIF" or "MATI")
end)

-- [6] AKSI ------------------------------------------------------------
local function ensureRod()
    local char = LP.Character
    if not char then return false end
    local held = char:FindFirstChildOfClass("Tool")
    if rodEquipped(held) then return true end
    if not CFG.autoEquip then return rodEquipped(held) end
    local pack = LP:FindFirstChildOfClass("Backpack")
    if pack then
        for _, tool in ipairs(pack:GetChildren()) do
            if tool:IsA("Tool") and rodEquipped(tool) then
                local hum = char:FindFirstChildOfClass("Humanoid")
                if hum then hum:EquipTool(tool) end
                task.wait(jit(0.18, 0.35))
                return true
            end
        end
    end
    return rodEquipped(char:FindFirstChildOfClass("Tool"))
end

local function reel()
    local t0 = os.clock()
    local held = false
    local function setHold(on)
        if on == held then return end
        held = on
        if on then mouseDown() else mouseUp() end
    end

    -- kalibrasi arah: tahan sebentar, lihat playerbar bergerak ke kanan atau kiri.
    -- default +1 (tahan = playerbar ke kanan) sesuai mekanik Fisch.
    local sign = 1
    do
        task.wait(jit(0.25, 0.45))
        local r0 = reelGui()
        local fx0, px0 = readReel(r0)
        if fx0 and px0 then
            setHold(true)
            task.wait(jit(0.20, 0.28))
            local _, px1 = readReel(reelGui())
            setHold(false)
            if px1 and math.abs(px1 - px0) >= 2 then
                sign = (px1 > px0) and 1 or -1
            end
            task.wait(jit(0.07, 0.14))
        end
    end

    while STATE.enabled and (os.clock() - t0) < CFG.reelMaxTime do
        local r = reelGui()
        if not r then
            task.wait(jit(0.07, 0.13))
            if not reelGui() then
                setHold(false)
                return "closed"
            end
            r = reelGui()
        end

        local fx, px = readReel(r)
        local want
        if fx and px then
            local delta = (fx - px) * sign
            if math.abs(delta) <= CFG.reelDeadzone then
                want = held -- tetap tahan: playerbar punya drift alami ke kiri
            else
                want = delta > 0
            end
        else
            want = math.random() < 0.55
        end

        if CFG.humanize and math.random() < CFG.missChance then
            want = not want
            task.wait(jit(0.05, 0.14))
        end

        setHold(want)
        task.wait(jitT(CFG.reelHoldMilli))
    end

    setHold(false)
    if not STATE.enabled then return "cancelled" end
    return "timeout"
end

local function tryShake(lastShakeAt, nextGap)
    if not CFG.autoShake then return lastShakeAt, nextGap end
    local now = os.clock()
    if now - lastShakeAt < nextGap then return lastShakeAt, nextGap end
    if CFG.humanize and math.random() < CFG.shakeSkipChance then
        return now - nextGap + jit(0.09, 0.16), nextGap -- tunda sebentar, tidak reset penuh
    end
    local btn = findShakeButton()
    if not btn then return lastShakeAt, nextGap end
    local ok, pos, size = pcall(function() return btn.AbsolutePosition, btn.AbsoluteSize end)
    if not ok or not pos then return lastShakeAt, nextGap end
    local x, y
    if size and size.X >= 2 and size.Y >= 2 then
        x, y = pos.X + size.X * 0.5, pos.Y + size.Y * 0.5
    else
        x, y = pos.X, pos.Y -- default 0x0 berposisi di titik tengah tombol
    end
    clickAt(x, y)
    return now, jitT(CFG.shakeGap)
end

local function runCycle()
    if not getRoot() then return "fail" end
    if not ensureRod() then return "fail" end

    setStatus("Memancing...")
    mouseDown()
    task.wait(jitT(CFG.castHold))
    mouseUp()
    task.wait(jitT(CFG.castSettle))

    -- pastikan cast berhasil: tag BobberPart muncul di sekitar karakter
    local castWait = os.clock()
    while STATE.enabled and not bobberPresent() and (os.clock() - castWait) < CFG.castConfirm do
        task.wait(jit(0.08, 0.14))
    end
    if not STATE.enabled then return "fail" end
    if not bobberPresent() then return "fail" end

    setStatus("Menunggu gigitan...")
    local started, bitten = os.clock(), false
    local lastShakeAt, nextShakeGap = 0, 0
    while STATE.enabled and (os.clock() - started) < CFG.biteTimeout do
        if findMinigame() or bitePrompt() then
            bitten = true
            break
        end
        lastShakeAt, nextShakeGap = tryShake(lastShakeAt, nextShakeGap)
        task.wait(jitT(CFG.bitePoll))
    end
    if not bitten or not STATE.enabled then return "fail" end

    setStatus("Melepas kail...")
    local res = reel()
    if res == "closed" then
        setStatus("Tangkapan masuk")
        return "done"
    end
    return "fail"
end

-- [7] SESI -----------------------------------------------------------
local function runSession()
    STATE.sessionStart  = os.clock()
    STATE.sessionActive = true
    local sessionEnd    = STATE.sessionStart + jitT(CFG.sessionSeconds)
    local failures, cycles = 0, 0
    local nextIdle = math.random(CFG.idleEveryCycles[1], CFG.idleEveryCycles[2])

    print("[fisch] sesi mulai (khusus akun alt)")

    while STATE.enabled and os.clock() < sessionEnd do
        local ok, result = pcall(runCycle)
        if ok and result == "done" then
            STATE.catches += 1
            setCatches(STATE.catches)
            failures = 0
        else
            failures += 1
        end
        cycles += 1

        if failures >= CFG.maxFailures then
            print("[fisch] terlalu banyak gagal — berhenti")
            setAuto(false)
            break
        end

        if STATE.enabled then
            if cycles >= nextIdle then
                cycles = 0
                nextIdle = math.random(CFG.idleEveryCycles[1], CFG.idleEveryCycles[2])
                setStatus("Istirahat sebentar")
                task.wait(jitT(CFG.idlePause))
            else
                task.wait(jit(0.22, 0.75))
            end
        end
    end

    STATE.sessionActive = false
    print(("[fisch] sesi selesai — tangkapan=%d"):format(STATE.catches))
end

-- [8] EVENT & RUNNER -------------------------------------------------
UIS.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.F1 then
        setAuto(not STATE.enabled)
    elseif input.KeyCode == Enum.KeyCode.F2 then
        setGuiVisible(not gui.Parent)
    end
end)

task.spawn(function()
    while true do
        if STATE.sessionActive then
            local s = math.max(0, math.floor(os.clock() - STATE.sessionStart))
            sessionLabel.Text = string.format("Sesi: %02d:%02d", s // 60, s % 60)
        else
            sessionLabel.Text = "Sesi: —"
        end
        task.wait(1)
    end
end)

task.spawn(function()
    local didRemoteDump = false
    while true do
        if STATE.enabled and hasInput() then
            while STATE.enabled and os.clock() < STATE.armAt do task.wait(0.1) end
            if STATE.enabled then
                if not didRemoteDump then
                    didRemoteDump = true
                    dumpRemotes()
                end
                runSession()
                if STATE.enabled then
                    setStatus("Istirahat")
                    print("[fisch] istirahat")
                    local t0, dur = os.clock(), jitT(CFG.breakSeconds)
                    while STATE.enabled and (os.clock() - t0) < dur do task.wait(1) end
                end
            end
        end
        task.wait(0.25)
    end
end)

setToggleVisual(rowEquip, CFG.autoEquip)
setToggleVisual(rowHuman, CFG.humanize)
setToggleVisual(rowAuto, false)
print("[fisch] suite v3 dimuat (kalibrasi dump v2: shakeui + reel) — F1 toggle, F2 sembunyikan GUI")
