--!nocheck
-- language: Luau (Roblox executor script)
-- game: Fisch — suite auto-fish v4.5
-- executor: Delta (VIM key + klik koordinat; fallback mouse1press)
-- jejak: tanpa hook / metatable / UI inti; GUI di PlayerGui nama generik
-- kalibrasi live dump v2 + source client Fisch v608:
--   rod    = Tool tag 'RodTool' / nama '... Rod' di Backpack atau Character
--   bobber = MeshPart tag 'BobberPart' (attr EquippedBobber=Stock)
--   shake  = shakeui.safezone.default; Activated lewat firesignal/getconnections, lalu klik/Enter/remote.
--            Sukses hanya dicatat setelah ripple atau gerak tombol terdeteksi.
--   reel   = selesai lewat ReelController.ActiveReel:EndMinigame(true) (payload asli game),
--            fallback kontrol minigame normal.
-- pemakaian: khusus akun alt. F1 toggle auto-fish, F2 sembunyikan/tampilkan GUI.

local Players            = game:GetService("Players")
local UIS                = game:GetService("UserInputService")
local TweenService       = game:GetService("TweenService")
local ReplicatedStorage  = game:GetService("ReplicatedStorage")
local CollectionService  = game:GetService("CollectionService")
local GuiService         = game:GetService("GuiService")

local LP = Players.LocalPlayer
local PG = LP:WaitForChild("PlayerGui")

-- [1] KONFIGURASI -----------------------------------------------------
local CFG = {
    discovery       = true,

    preferVIM       = true,   -- input lewat VirtualInputManager
    autoEquip       = true,   -- pilih rod dari tas otomatis
    humanize        = true,   -- jeda acak & sesekali meleset

    castHold        = { 0.42, 0.78 },
    castSettle      = { 0.85, 1.50 },
    castConfirm     = 3.0,    -- tunggu tag BobberPart muncul setelah cast
    biteTimeout     = 45,
    bitePoll        = { 0.05, 0.09 },

    autoShake       = true,   -- shake otomatis selama menunggu gigitan
    shakeKey        = Enum.KeyCode.Return, -- ContextActionService LureShakeClick (Enter)
    shakeGap        = { 0.28, 0.34 },      -- di atas cooldown game 0.25/ShakeScale
    shakeRemoteLimit = 16,                 -- batas panggilan remote per satu shakeui
    shakeSkipChance = 0.12,                -- sesekali lewatkan 1 kesempatan (manusiawi)

    instantReel     = true,             -- selesaikan lewat ReelController (payload asli game)
    instantDelay    = { 0.25, 0.45 },   -- jeda setelah reel muncul sebelum EndMinigame
    instantVerify   = 2.5,             -- tunggu GUI reel hilang setelah EndMinigame

    autoReel        = true,             -- fallback kontrol minigame normal

    reelHoldMilli   = { 0.045, 0.085 }, -- periode update keputusan saat auto-reel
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

-- offset topbar: VIM pakai koordinat window, AbsolutePosition pakai koordinat GUI
local function guiInset()
    local ok, inset = pcall(function() return GuiService:GetGuiInset() end)
    if ok and typeof(inset) == "Vector2" then return inset.X, inset.Y end
    return 0, 0
end

-- klik kiri cepat di koordinat GUI (untuk fallback tombol SHAKE)
local function clickAt(x, y)
    if not (CFG.preferVIM and VIM) then return false end
    local cam = workspace.CurrentCamera
    if not cam then return false end
    local vp = cam.ViewportSize
    local ix, iy = guiInset()
    local cx = math.clamp(x + ix, 1, vp.X - 1)
    local cy = math.clamp(y + iy, 1, vp.Y - 1)
    local ok = pcall(function()
        VIM:SendMouseButtonEvent(cx, cy, 0, true, game, 0)
        task.wait(jit(0.035, 0.075))
        VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 0)
    end)
    return ok
end

local function sendKey(keyCode, isDown)
    if not VIM then return false end
    return pcall(function()
        VIM:SendKeyEvent(isDown, keyCode, false, game)
    end)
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

-- [4] DETEKSI (live 1.83.0 / PlaceVersion 5350) -----------------------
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

-- SHAKE: tombol = GuiButton di shakeui.safezone (ImageButton 'default' / ButtonName lain).
-- Tombol pindah posisi tiap shake; ripple hanya efek. Utamakan tombol Enter (CAS), fallback klik.
local function shakeGui()
    local sg = PG:FindFirstChild("shakeui")
    if sg and sg:IsA("ScreenGui") and sg.Enabled then return sg end
    return nil
end

local function findShakeButton(sg)
    sg = sg or shakeGui()
    if not sg then return nil end
    local zone = sg:FindFirstChild("safezone")
    local root = zone or sg
    local fallback
    for _, d in ipairs(root:GetDescendants()) do
        if d:IsA("GuiButton") and d.Visible then
            if d.Name == "default" then return d end
            fallback = fallback or d
        end
    end
    return fallback
end

local function buttonCenter(btn)
    if not (btn and btn.Parent) then return nil end
    local ok, pos, size = pcall(function() return btn.AbsolutePosition, btn.AbsoluteSize end)
    if not ok or not pos then return nil end
    if size and size.X >= 2 and size.Y >= 2 then
        return pos.X + size.X * 0.5, pos.Y + size.Y * 0.5
    end
    return pos.X, pos.Y -- scale 0: pos = titik anchor (tengah tombol)
end

local function rippleSet(zone)
    local set = {}
    if not zone then return set end
    for _, c in ipairs(zone:GetChildren()) do
        if c.Name == "ripple" then set[c] = true end
    end
    return set
end

local shakeRuntime = {
    mode = nil,
    warned = false,
    remoteLogged = false,
    inputLogged = false,
    limitLogged = false,
    remoteGui = nil,
    remoteCalls = 0,
}

local shakeRemote = nil

local function getShakeRemote()
    if shakeRemote and shakeRemote.Parent then return shakeRemote end
    shakeRemote = nil
    local packages = ReplicatedStorage:FindFirstChild("packages")
    local net = packages and packages:FindFirstChild("Net")
    local remote = net and net:FindFirstChild("RE/LureShake/Shake")
    if remote and remote:IsA("RemoteEvent") then
        shakeRemote = remote
        return remote
    end
    for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
        if d:IsA("RemoteEvent") and (d.Name == "RE/LureShake/Shake" or d.Name == "LureShake/Shake") then
            shakeRemote = d
            return d
        end
    end
    return nil
end

-- Aktifkan tombol shake tanpa koordinat: firesignal(Activated), lalu getconnections.
local function activateButton(btn)
    if not (btn and btn.Parent) then return false end
    local fired = false
    if type(firesignal) == "function" then
        if pcall(function() firesignal(btn.Activated) end) then fired = true end
    end
    if not fired and type(getconnections) == "function" then
        local ok, conns = pcall(getconnections, btn.Activated)
        if ok and type(conns) == "table" then
            for _, c in ipairs(conns) do
                if pcall(function() c:Fire() end) then fired = true end
            end
        end
    end
    return fired
end

-- signal = Activated langsung; click/Enter memicu onShake lewat UI; remote tanpa efek lokal.
local function shakeInput(mode, sg)
    if mode == "signal" then
        return activateButton(findShakeButton(sg))
    elseif mode == "key" then
        if not (CFG.preferVIM and VIM) then return false end
        local ok = sendKey(CFG.shakeKey, true)
        task.wait(jit(0.022, 0.042))
        sendKey(CFG.shakeKey, false)
        return ok
    elseif mode == "click" then
        local btn = findShakeButton(sg)
        if not btn then return false end
        local readyAt = os.clock() + 0.45
        while btn.Parent and os.clock() < readyAt do
            local size = btn.AbsoluteSize
            if size.X > 4 and size.Y > 4 then break end
            task.wait(0.025)
        end
        local size = btn.AbsoluteSize
        if size.X <= 4 or size.Y <= 4 then return false end
        local cx, cy = buttonCenter(btn)
        if not cx then return false end
        return clickAt(cx, cy)
    elseif mode == "remote" then
        if shakeRuntime.remoteCalls >= CFG.shakeRemoteLimit then
            if not shakeRuntime.limitLogged then
                shakeRuntime.limitLogged = true
                print("[fisch] batas panggilan remote shake tercapai")
            end
            return false
        end
        local remote = getShakeRemote()
        if not remote then return false end
        local ok, err = pcall(function() remote:FireServer() end)
        if not ok then
            print("[fisch] remote shake error:", tostring(err))
            shakeRemote = nil
            return false
        end
        shakeRuntime.remoteCalls = shakeRuntime.remoteCalls + 1
        if not shakeRuntime.remoteLogged then
            shakeRuntime.remoteLogged = true
            print("[fisch] shake remote dipanggil (fallback terakhir)")
        end
        return true
    end
    return false
end

local function tryShakeMode(mode, sg)
    local zone = sg:FindFirstChild("safezone") or sg
    local btn = findShakeButton(sg)
    local beforeX, beforeY = buttonCenter(btn)
    local beforeRipples = rippleSet(zone)
    if not shakeInput(mode, sg) then return false end
    if mode == "remote" then return true end

    local t0 = os.clock()
    repeat
        task.wait(0.035)
        local nowRipples = rippleSet(zone)
        for r in pairs(nowRipples) do
            if not beforeRipples[r] then return true end
        end
        local cX, cY = buttonCenter(btn)
        if beforeX and cX and (math.abs(cX - beforeX) > 2.5 or math.abs(cY - beforeY) > 2.5) then
            return true
        end
        if btn and btn.Parent == nil then return true end
    until os.clock() - t0 >= 0.22
    return false
end

local function doShake()
    local sg = shakeGui()
    if not sg then return false end

    if shakeRuntime.remoteGui ~= sg then
        shakeRuntime.remoteGui = sg
        shakeRuntime.remoteCalls = 0
        shakeRuntime.mode = nil
        shakeRuntime.limitLogged = false
    end

    local attempted = {}
    if shakeRuntime.mode then
        attempted[shakeRuntime.mode] = true
        if tryShakeMode(shakeRuntime.mode, sg) then return true end
        shakeRuntime.mode = nil
    end
    for _, mode in ipairs({ "signal", "click", "key", "remote" }) do
        if not attempted[mode] then
            if not STATE.enabled or not shakeGui() then return false end
            if tryShakeMode(mode, sg) then
                shakeRuntime.mode = mode
                if not shakeRuntime.inputLogged then
                    shakeRuntime.inputLogged = true
                    local labels = { signal = "signal Activated", click = "klik tombol", key = "Enter (CAS)", remote = "remote" }
                    print("[fisch] shake mode terpilih: " .. labels[mode])
                end
                return true
            end
        end
    end
    if not shakeRuntime.warned then
        shakeRuntime.warned = true
        print("[fisch] shake belum terverifikasi — signal/klik/Enter/remote tidak menggerakkan tombol")
    end
    return false
end

-- posisi x tengah fish & playerbar di layar untuk mengendalikan minigame normal.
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

-- [5] INSTANT REEL lewat controller game (payload asli dari EndMinigame)
local reelController = nil

local function getReelController()
    if reelController then return reelController end
    local ok, rc = pcall(function()
        local client = ReplicatedStorage:FindFirstChild("client")
        local legacy = client and client:FindFirstChild("legacyControllers")
        local mod = legacy and legacy:FindFirstChild("ReelController")
        return mod and require(mod)
    end)
    if ok and type(rc) == "table" then reelController = rc end
    return reelController
end

local function finishActiveReel()
    local rc = getReelController()
    if not rc then return false, "controller tidak ditemukan" end
    local t0 = os.clock()
    local rr = rc.ActiveReel
    while not rr and os.clock() - t0 < 2.0 do
        task.wait(0.05)
        rr = rc.ActiveReel
    end
    if not rr then return false, "ActiveReel kosong" end
    while not rr.ready and os.clock() - t0 < 3.0 do task.wait(0.05) end
    local ok, err = pcall(function()
        rr.progress = 100
        rr.perfect = true
        rr.active = true
        rr.ready = true
        if type(rr.EndMinigame) == "function" then
            rr:EndMinigame(true)
        elseif type(rr.Finish) == "function" then
            rr:Finish(true)
        else
            error("tidak ada EndMinigame/Finish")
        end
    end)
    if not ok then return false, tostring(err) end
    local deadline = os.clock() + CFG.instantVerify
    while reelGui() and os.clock() < deadline do task.wait(0.05) end
    return not reelGui(), "verifikasi"
end

-- [6] GUI -------------------------------------------------------------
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
    Size             = UDim2.fromOffset(280, 376),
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

local rowAuto    = makeRow(46,  "Auto-Fish",      "Cast, shake, reel otomatis")
local rowEquip   = makeRow(90,  "Auto-Equip Rod", "Pilih rod dari tas")
local rowHuman   = makeRow(134, "Mode Manusiawi", "Jeda acak & sesekali meleset")
local rowInstant = makeRow(178, "Instant Reel",   "Controller Finish → fallback auto-reel")

local function makeButton(x, w, text, onClick)
    local b = new("TextButton", {
        Position         = UDim2.fromOffset(x, 226),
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
    Position               = UDim2.fromOffset(14, 264),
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
    Position               = UDim2.fromOffset(14, 282),
    Size                   = UDim2.fromOffset(120, 16),
    BackgroundTransparency = 1,
    Font                   = Enum.Font.GothamBold,
    TextSize               = 12,
    TextColor3             = TEXT,
    TextXAlignment         = Enum.TextXAlignment.Left,
    Text                   = "Reel selesai: 0",
}, main)

local sessionLabel = new("TextLabel", {
    Name                   = "Session",
    Position               = UDim2.new(1, -134, 0, 282),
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
    Position               = UDim2.fromOffset(14, 306),
    Size                   = UDim2.fromOffset(252, 58),
    BackgroundTransparency = 1,
    Font                   = Enum.Font.Gotham,
    TextSize               = 10,
    TextColor3             = MUTED,
    TextWrapped            = true,
    TextXAlignment         = Enum.TextXAlignment.Left,
    TextYAlignment         = Enum.TextYAlignment.Top,
    Text                   = "F1 = toggle auto-fish · F2 = sembunyikan/tampilkan GUI\nShake: Activated (firesignal) → klik → Enter → remote.\nInstant Reel: EndMinigame(true) lewat controller; fallback auto-reel.",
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
local function setCatches(n) statsLabel.Text = ("Reel selesai: %d"):format(n) end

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
rowInstant.btn.MouseButton1Click:Connect(function()
    CFG.instantReel = not CFG.instantReel
    setToggleVisual(rowInstant, CFG.instantReel)
    print("[fisch] instant reel", CFG.instantReel and "AKTIF" or "MATI")
end)

-- [7] AKSI ------------------------------------------------------------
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

-- auto-reel lewat input minigame normal; tidak mengirim payload finish buatan.
local function reel()
    local t0 = os.clock()
    local held = false
    local function setHold(on)
        if on == held then return end
        held = on
        if on then mouseDown() else mouseUp() end
    end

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
                want = held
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

local function runCycle()
    if not getRoot() then return "fail" end
    if not ensureRod() then return "fail" end

    -- sisa reel dari siklus sebelumnya harus tutup dulu sebelum cast baru
    if reelGui() then
        local t0 = os.clock()
        while STATE.enabled and reelGui() and (os.clock() - t0) < CFG.reelMaxTime do
            task.wait(0.1)
        end
        if reelGui() then return "fail" end
    end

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
    local nextShakeAt = 0
    while STATE.enabled and (os.clock() - started) < CFG.biteTimeout do
        if findMinigame() or bitePrompt() then
            bitten = true
            break
        end
        local now = os.clock()
        if CFG.autoShake and now >= nextShakeAt and shakeGui() then
            if CFG.humanize and math.random() < CFG.shakeSkipChance then
                nextShakeAt = now + jit(0.07, 0.14)
            else
                local t0 = now
                doShake()
                nextShakeAt = math.max(os.clock(), t0 + jitT(CFG.shakeGap))
            end
        end
        task.wait(jitT(CFG.bitePoll))
    end
    if not bitten or not STATE.enabled then return "fail" end

    if CFG.instantReel then
        setStatus("Menyelesaikan reel...")
        task.wait(jitT(CFG.instantDelay))
        local okInstant, why = finishActiveReel()
        if okInstant then
            setStatus("Reel selesai")
            return "done"
        end
        print("[fisch] instant reel gagal (" .. tostring(why) .. ") — lanjut auto-reel")
    end

    if CFG.autoReel then
        setStatus("Auto-reel via input...")
        local res = reel()
        if res == "closed" then
            setStatus("Minigame selesai")
            return "done"
        end
        if res ~= "cancelled" then
            print("[fisch] auto-reel tidak menutup minigame (hasil=" .. tostring(res) .. ")")
        end
        return "fail"
    end

    setStatus("Menunggu reel manual...")
    local waitStart = os.clock()
    while STATE.enabled and reelGui() and (os.clock() - waitStart) < CFG.reelMaxTime do
        task.wait(0.1)
    end
    if not reelGui() then
        setStatus("Minigame selesai")
        return "done"
    end
    return "fail"
end

-- [8] SESI -----------------------------------------------------------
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
    print(("[fisch] sesi selesai — reel selesai=%d"):format(STATE.catches))
end

-- [9] EVENT & RUNNER -------------------------------------------------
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
setToggleVisual(rowInstant, CFG.instantReel)
setToggleVisual(rowAuto, false)
print("[fisch] suite v4.5 dimuat (shake signal/klik/Enter/remote, instant reel via controller) — F1 toggle, F2 sembunyikan GUI")
