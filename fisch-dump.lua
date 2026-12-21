--!nocheck
-- language: Luau (Roblox executor script)
-- game: Fisch - dump v2 (fokus event mancing; baseline bersih; tunggu loading selesai)
-- executor: Delta; tanpa hook/metatable; hanya baca instance + sinyal baca
-- pemakaian: di Fisch (sudah load penuh, rod terpasang) -> Execute -> cast manual 1x
--            -> selesaikan minigame -> Selesai & Simpan / F4 / tunggu 90 dtk.

local Players           = game:GetService("Players")
local UIS               = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

local LP = Players.LocalPlayer
local PG = LP:FindFirstChild("PlayerGui")

local CFG = {
    duration        = 90,
    loadTimeout     = 120,
    poll            = 0.12,
    nearRadius      = 300,
    maxEvents       = 350,
    maxSubtreeLines = 70,
    maxSubtrees     = 8,
    maxRemoteLines  = 80,
    maxList         = 90,
    wsHints = { "bobber", "float", "bite", "fish", "rod", "reel", "minigame", "bait", "hook", "cast", "waterlevel" },
    remoteHints = { "fishing", "rod", "bobber", "reel", "minigame", "catch", "cast", "shake", "hook", "bait" },
}

-- [1] UTIL --------------------------------------------------------------
local out, events, subtrees, conns = {}, {}, {}, {}

local function sect(title)
    out[#out + 1] = ""
    out[#out + 1] = "==== " .. title .. " ===="
end
local function line(s) out[#out + 1] = tostring(s) end

local function q(s)
    s = tostring(s):gsub("[\r\n\t]", " ")
    if #s > 80 then s = s:sub(1, 77) .. "..." end
    return '"' .. s .. '"'
end

local function bstr(b)
    if b == nil then return "?" end
    return tostring(b)
end

local function matchesAny(name, hints)
    local n = tostring(name):lower()
    for _, h in ipairs(hints) do
        if n:find(h, 1, true) then return true end
    end
    return false
end

local function tagsOf(inst)
    local ok, t = pcall(function() return CollectionService:GetTags(inst) end)
    if ok and type(t) == "table" and #t > 0 then return table.concat(t, ",") end
    return ""
end

local function attrsOf(inst)
    local ok, a = pcall(function() return inst:GetAttributes() end)
    if not ok or type(a) ~= "table" then return "" end
    local keys = {}
    for k in pairs(a) do keys[#keys + 1] = k end
    if #keys == 0 then return "" end
    table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
    local parts = {}
    for i = 1, math.min(#keys, 10) do
        local k = keys[i]
        parts[#parts + 1] = tostring(k) .. "=" .. tostring(a[k])
    end
    if #keys > 10 then parts[#parts + 1] = ("+%d lagi"):format(#keys - 10) end
    return table.concat(parts, "; ")
end

local function extraOf(inst)
    local t, a = tagsOf(inst), attrsOf(inst)
    if t ~= "" then t = " tags=[" .. t .. "]" end
    if a ~= "" then a = " attrs={" .. a .. "}" end
    return t .. a
end

local function textOf(obj)
    if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
        local ok, t = pcall(function() return obj.Text end)
        if ok and type(t) == "string" and t ~= "" then return t end
    end
    return nil
end

local function enabledOf(obj)
    if obj == nil then return nil end
    local ok, en = pcall(function() return obj.Enabled end)
    if ok then return en end
    return nil
end

local function guiSummary(obj)
    local ok, s = pcall(function()
        local size = obj.AbsoluteSize
        local pos = obj.AbsolutePosition
        local vis = obj.Visible
        local t = textOf(obj)
        local parts = {
            obj.ClassName,
            "'" .. tostring(obj.Name) .. "'",
            "vis=" .. tostring(vis),
            ("%dx%d"):format(math.floor(size.X), math.floor(size.Y)),
            ("@%d,%d"):format(math.floor(pos.X), math.floor(pos.Y)),
        }
        if t then parts[#parts + 1] = "text=" .. q(t) end
        return table.concat(parts, " ")
    end)
    if ok then return s end
    return obj.ClassName .. " '" .. tostring(obj.Name) .. "'"
end

local function getChar() return LP.Character end
local function getRoot()
    local c = getChar()
    if not c then return nil end
    return c:FindFirstChild("HumanoidRootPart")
end

-- [2] HUD + SKIP LIST ---------------------------------------------------
local function new(cls, props, parent)
    local o = Instance.new(cls)
    for k, v in pairs(props) do o[k] = v end
    if parent then o.Parent = parent end
    return o
end

local hudGui, statusLabel
local finishRequested = false
local skipGuis = {}

if PG then
    hudGui = new("ScreenGui", {
        Name = "FischDumpHUD",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        DisplayOrder = 100,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, PG)
    local frame = new("Frame", {
        Size = UDim2.fromOffset(330, 108),
        Position = UDim2.new(0, 20, 0, 20),
        BackgroundColor3 = Color3.fromRGB(16, 18, 24),
        BorderSizePixel = 0,
    }, hudGui)
    new("UICorner", { CornerRadius = UDim.new(0, 10) }, frame)
    new("UIStroke", { Color = Color3.fromRGB(255, 255, 255), Transparency = 0.9, Thickness = 1 }, frame)
    new("TextLabel", {
        Position = UDim2.fromOffset(12, 6),
        Size = UDim2.new(1, -24, 0, 16),
        BackgroundTransparency = 1,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextColor3 = Color3.fromRGB(235, 238, 245),
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "Fisch Dump v2",
    }, frame)
    new("TextLabel", {
        Position = UDim2.fromOffset(12, 24),
        Size = UDim2.new(1, -24, 0, 34),
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 10,
        TextColor3 = Color3.fromRGB(140, 146, 160),
        TextXAlignment = Enum.TextXAlignment.Left,
        TextWrapped = true,
        TextYAlignment = Enum.TextYAlignment.Top,
        Text = "Tunggu status siap -> cast manual 1x, selesaikan minigame sampai ikan masuk -> F4 atau tombol kanan.",
    }, frame)
    statusLabel = new("TextLabel", {
        Position = UDim2.fromOffset(12, 88),
        Size = UDim2.new(1, -136, 0, 14),
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 10,
        TextColor3 = Color3.fromRGB(140, 146, 160),
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "mulai...",
    }, frame)
    local btn = new("TextButton", {
        Position = UDim2.new(1, -124, 0, 76),
        Size = UDim2.fromOffset(112, 24),
        BackgroundColor3 = Color3.fromRGB(34, 38, 49),
        BorderSizePixel = 0,
        AutoButtonColor = false,
        Font = Enum.Font.GothamBold,
        TextSize = 10,
        TextColor3 = Color3.fromRGB(235, 238, 245),
        Text = "Selesai & Simpan",
    }, frame)
    new("UICorner", { CornerRadius = UDim.new(0, 7) }, btn)
    btn.MouseButton1Click:Connect(function() finishRequested = true end)
    skipGuis[#skipGuis + 1] = hudGui
end
if PG then
    local ft = PG:FindFirstChild("FishTools")
    if ft then skipGuis[#skipGuis + 1] = ft end
end

local function isSkipped(inst)
    for _, g in ipairs(skipGuis) do
        if inst == g or inst:IsDescendantOf(g) then return true end
    end
    return false
end

-- [3] STATIS RINGKAS ----------------------------------------------------
local pv = "?"
pcall(function() pv = tostring(game.PlaceVersion) end)

sect("HEADER")
line("waktu        : " .. os.date("%Y-%m-%d %H:%M:%S"))
line("PlaceId      : " .. tostring(game.PlaceId))
line("GameId       : " .. tostring(game.GameId))
line("PlaceVersion : " .. pv)
line("JobId        : " .. tostring(game.JobId))
line("LocalPlayer  : " .. LP.Name .. " (" .. tostring(LP.UserId) .. ")")

sect("REPLICATEDSTORAGE (anak langsung)")
do
    local n = 0
    for _, c in ipairs(ReplicatedStorage:GetChildren()) do
        if n >= CFG.maxList then break end
        n += 1
        line(("- %s '%s'%s"):format(c.ClassName, c.Name, extraOf(c)))
    end
end

sect("REMOTES (filter kata kunci mancing)")
do
    local total, shown = 0, 0
    local ok = pcall(function()
        for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
            if d:IsA("RemoteEvent") or d:IsA("RemoteFunction") or d:IsA("UnreliableRemoteEvent") then
                total += 1
                if shown < CFG.maxRemoteLines and matchesAny(d:GetFullName(), CFG.remoteHints) then
                    shown += 1
                    line(("%s %s%s"):format(d.ClassName, d:GetFullName(), extraOf(d)))
                end
            end
        end
    end)
    line(("total remote di ReplicatedStorage: %d | ditampilkan (cocok filter): %d%s"):format(total, shown, ok and "" or " (scan terputus)"))
end

sect("WORKSPACE (anak langsung)")
do
    local n = 0
    for _, c in ipairs(workspace:GetChildren()) do
        if n >= CFG.maxList then break end
        n += 1
        line(("- %s '%s'%s"):format(c.ClassName, c.Name, extraOf(c)))
    end
end

sect("KARAKTER, TOOL & BACKPACK")
do
    local char = getChar()
    if char then
        local names, equipped = {}, nil
        for _, c in ipairs(char:GetChildren()) do
            names[#names + 1] = c.ClassName .. ":" .. c.Name
            if c:IsA("Tool") then equipped = c end
        end
        if equipped then
            local okt, tip = pcall(function() return equipped.ToolTip end)
            line(("[equipped] Tool '%s' tip=%s%s"):format(equipped.Name, tostring(okt and tip or ""), extraOf(equipped)))
        else
            line("[equipped] (tidak ada Tool di karakter)")
        end
        line("char children: " .. table.concat(names, ", "))
    else
        line("karakter tidak ada")
    end
    local pack = LP:FindFirstChildOfClass("Backpack")
    if pack then
        local n = 0
        for _, c in ipairs(pack:GetChildren()) do
            if c:IsA("Tool") then
                n += 1
                local okt, tip = pcall(function() return c.ToolTip end)
                line(("[tas] Tool '%s' tip=%s%s"):format(c.Name, tostring(okt and tip or ""), extraOf(c)))
            end
        end
        line(("total tool di tas: %d"):format(n))
    else
        line("Backpack tidak ditemukan")
    end
end

sect("PLAYERGUI (ScreenGui level atas)")
do
    if PG then
        local n = 0
        for _, c in ipairs(PG:GetChildren()) do
            if n >= CFG.maxList then break end
            if not isSkipped(c) then
                n += 1
                line(("- %s '%s' enabled=%s%s"):format(c.ClassName, c.Name, bstr(enabledOf(c)), extraOf(c)))
            end
        end
        line(("total anak PlayerGui: %d"):format(#PG:GetChildren()))
    else
        line("PlayerGui tidak ditemukan")
    end
end

-- [4] BASELINE + EVENT DINAMIS -----------------------------------------
local evStart = os.clock()
local function ev(kind, msg)
    if #events >= CFG.maxEvents then return end
    events[#events + 1] = ("[%6.2fs] %-6s %s"):format(os.clock() - evStart, kind, msg)
end
local function track(c) conns[#conns + 1] = c end

local prevVisible, prevText = {}, {}

local function snapshotBaseline()
    prevVisible, prevText = {}, {}
    if not PG then return end
    for _, d in ipairs(PG:GetDescendants()) do
        if not isSkipped(d) and d:IsA("GuiObject") then
            local okv, vis = pcall(function() return d.Visible end)
            if okv and vis then
                prevVisible[d] = true
                if d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox") then
                    prevText[d] = textOf(d) or ""
                end
            end
        end
    end
end

local subtreeSeen = {}

local function capturable(obj)
    local ok, area = pcall(function() return obj.AbsoluteSize.X * obj.AbsoluteSize.Y end)
    if ok and area >= 2500 then return true end
    return matchesAny(tostring(obj.Name), CFG.wsHints)
end

local function captureSubtree(root)
    if root == nil or subtreeSeen[root] or #subtrees >= CFG.maxSubtrees then return end
    subtreeSeen[root] = true
    local lines, count = {}, 0
    local function rec(parent, depth)
        if count >= CFG.maxSubtreeLines then return end
        for _, c in ipairs(parent:GetChildren()) do
            if count >= CFG.maxSubtreeLines then return end
            if c:IsA("GuiObject") and not isSkipped(c) then
                count += 1
                subtreeSeen[c] = true
                lines[#lines + 1] = string.rep("  ", depth) .. guiSummary(c) .. extraOf(c)
                rec(c, depth + 1)
            end
        end
    end
    rec(root, 1)
    subtrees[#subtrees + 1] = {
        head = "### SUBTREE " .. root:GetFullName() .. " | " .. guiSummary(root) .. extraOf(root),
        lines = lines,
    }
end

track(UIS.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.F4 then finishRequested = true end
end))

local function isLoaded()
    if not PG then return false end
    local loading = PG:FindFirstChild("loading")
    if loading and loading:IsA("ScreenGui") and enabledOf(loading) == true then return false end
    local shutdown = PG:FindFirstChild("shutdown")
    if shutdown and shutdown:IsA("ScreenGui") and enabledOf(shutdown) == true then return false end
    local c = LP.Character
    if not c or not c:FindFirstChild("HumanoidRootPart") then return false end
    return true
end

-- [5] FINISH ------------------------------------------------------------
local function finish()
    if finishRequested == "done" then return end
    finishRequested = "done"

    for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    if hudGui then pcall(function() hudGui:Destroy() end) end

    local report = {}
    for _, l in ipairs(out) do report[#report + 1] = l end
    report[#report + 1] = ""
    report[#report + 1] = "==== EVENTS (hanya perubahan setelah baseline) ===="
    if #events == 0 then report[#report + 1] = "(tidak ada event)" end
    for _, l in ipairs(events) do report[#report + 1] = l end
    for _, st in ipairs(subtrees) do
        report[#report + 1] = ""
        report[#report + 1] = st.head
        for _, l in ipairs(st.lines) do report[#report + 1] = l end
    end

    report[#report + 1] = ""
    report[#report + 1] = "==== RINGKASAN NAMA UNIK (event) ===="
    local uniq, order = {}, {}
    for _, l in ipairs(events) do
        local kind = l:match("%]%s+(%S+)%s+")
        local nm = l:match("'([^']+)'")
        if kind and nm then
            local key = kind .. "|" .. nm
            if not uniq[key] then
                uniq[key] = true
                order[#order + 1] = key
            end
        end
    end
    table.sort(order)
    for _, k in ipairs(order) do report[#report + 1] = k end
    report[#report + 1] = ("total event: %d%s | total baris: %d | subtree: %d"):format(
        #events, #events >= CFG.maxEvents and " (terpotong)" or "", #report, #subtrees)

    local full = table.concat(report, "\n")
    local fname = "fisch-dump2-" .. os.date("%Y%m%d-%H%M%S") .. ".txt"
    local saved, clip = false, false
    if type(writefile) == "function" then
        saved = pcall(function() writefile(fname, full) end)
    end
    if type(setclipboard) == "function" then
        clip = pcall(function() setclipboard(full) end)
    end

    print(("==== [fisch-dump2] selesai: %d event, %d subtree, %d baris ===="):format(#events, #subtrees, #report))
    print("file     : " .. (saved and fname or "gagal tersimpan (writefile tidak tersedia)"))
    print("clipboard: " .. (clip and "ya (tempel ke chat / file)" or "tidak"))
    for _, l in ipairs(order) do print("[ringkas] " .. l) end
    if not saved and not clip then
        local chunk = 25
        for i = 1, #report, chunk do
            local last = math.min(i + chunk - 1, #report)
            print(("[dump %d-%d]\n%s"):format(i, last, table.concat(report, "\n", i, last)))
        end
    end
    print("[fisch-dump2] buka file di workspace Delta atau tempel clipboard ke chat.")
end

-- [6] RUNNER ------------------------------------------------------------
local loadStart = os.clock()
while not finishRequested do
    if isLoaded() then break end
    if (os.clock() - loadStart) >= CFG.loadTimeout then break end
    if statusLabel then
        statusLabel.Text = ("menunggu game siap... %ds | F4 = batal"):format(
            math.ceil(CFG.loadTimeout - (os.clock() - loadStart)))
    end
    task.wait(0.25)
end

if not finishRequested then
    task.wait(1.5)
    snapshotBaseline()

    if PG then
        track(PG.DescendantAdded:Connect(function(d)
            if isSkipped(d) then return end
            if d:IsA("GuiObject") then
                ev("+gui", guiSummary(d) .. extraOf(d) .. "  path=" .. d:GetFullName())
                if capturable(d) then captureSubtree(d) end
            elseif d:IsA("ScreenGui") or d:IsA("LayerCollector") then
                ev("+gui", ("%s '%s' enabled=%s%s path=%s"):format(
                    d.ClassName, d.Name, bstr(enabledOf(d)), extraOf(d), d:GetFullName()))
            end
        end))
    end

    do
        local wsEvCount = 0
        track(workspace.DescendantAdded:Connect(function(d)
            if wsEvCount >= 120 then return end
            if not (d:IsA("BasePart") or d:IsA("Model") or d:IsA("Tool")) then return end
            local hit = matchesAny(tostring(d.Name), CFG.wsHints)
            local pos
            if d:IsA("BasePart") then
                local okp, p = pcall(function() return d.Position end)
                if okp then pos = p end
            else
                local okp, p = pcall(function() return d:GetPivot().Position end)
                if okp then pos = p end
            end
            local r = getRoot()
            local dist
            if r and pos then dist = (pos - r.Position).Magnitude end
            if hit or (dist and dist <= CFG.nearRadius) then
                wsEvCount += 1
                ev("+ws", ("%s '%s'%s%s%s"):format(
                    d.ClassName, d.Name,
                    pos and (" pos=%d,%d,%d"):format(pos.X, pos.Y, pos.Z) or "",
                    dist and (" dist=%.0f"):format(dist) or "",
                    extraOf(d)))
            end
        end))
    end

    local lastEquipped = ""

    local function pollOnce()
        local char = getChar()
        local eq = ""
        if char then
            local t = char:FindFirstChildOfClass("Tool")
            eq = t and t.Name or ""
        end
        if eq ~= lastEquipped then
            lastEquipped = eq
            ev("tool", ("equipped '%s'"):format(eq == "" and "(kosong)" or eq))
        end
        if not PG then return end

        local seen, seenText = {}, {}
        local newlyVisible, textChanges = {}, {}
        for _, d in ipairs(PG:GetDescendants()) do
            if not isSkipped(d) and d:IsA("GuiObject") then
                local okv, vis = pcall(function() return d.Visible end)
                if okv and vis then
                    seen[d] = true
                    if not prevVisible[d] then
                        newlyVisible[d] = true
                    end
                    local isTxt = d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox")
                    if isTxt then
                        local t = textOf(d) or ""
                        seenText[d] = t
                        if prevVisible[d] and prevText[d] ~= nil and prevText[d] ~= t then
                            textChanges[#textChanges + 1] = { d, prevText[d], t }
                        end
                    end
                end
            end
        end

        local topNew = {}
        for d in pairs(newlyVisible) do
            local p = d.Parent
            if not (p and p:IsA("GuiObject") and newlyVisible[p]) then
                topNew[#topNew + 1] = d
            end
        end
        for _, d in ipairs(topNew) do
            ev("~vis", guiSummary(d) .. extraOf(d) .. "  path=" .. d:GetFullName())
            if capturable(d) then captureSubtree(d) end
        end
        for _, ch in ipairs(textChanges) do
            local d = ch[1]
            ev("txt", ("%s '%s' %s -> %s  path=%s"):format(
                d.ClassName, d.Name, q(ch[2]), q(ch[3]), d:GetFullName()))
        end

        for d in pairs(prevVisible) do
            if not seen[d] then
                local ok, area = pcall(function() return d.AbsoluteSize.X * d.AbsoluteSize.Y end)
                local named = matchesAny(tostring(d.Name), CFG.wsHints)
                if (ok and area > 12000) or named then
                    ev("~hid", guiSummary(d) .. "  path=" .. d:GetFullName())
                end
            end
        end

        prevVisible = seen
        prevText = seenText
    end

    local tDyn = os.clock()

    task.spawn(function()
        while not finishRequested do
            local ok, err = pcall(pollOnce)
            if not ok then ev("err", tostring(err)) end
            task.wait(CFG.poll)
        end
    end)

    task.spawn(function()
        while not finishRequested do
            if statusLabel then
                local left = math.max(0, CFG.duration - (os.clock() - tDyn))
                statusLabel.Text = ("SIAP: cast sekarang | event %d | sisa %ds"):format(#events, math.ceil(left))
            end
            if (os.clock() - tDyn) >= CFG.duration then finishRequested = true end
            task.wait(0.2)
        end
    end)

    while not finishRequested do task.wait(0.1) end
    task.wait(0.2)
end

finish()
