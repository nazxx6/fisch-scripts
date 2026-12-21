--!nocheck
-- language: Luau (Roblox executor script)
-- game: Fisch - dump diagnostik lengkap untuk kalibrasi hint
-- executor: Delta; tanpa hook/metatable/CoreGui; hanya baca instance + sinyal baca
-- pemakaian: tempel di Delta saat sudah masuk Fisch -> Execute -> cast manual 1x
--            sampai minigame selesai -> laporan otomatis keluar (90 dtk / F4 / tombol).

local Players           = game:GetService("Players")
local UIS               = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

local LP = Players.LocalPlayer
local PG = LP:FindFirstChild("PlayerGui")

local CFG = {
    duration     = 90,
    poll         = 0.15,
    nearRadius   = 260,
    maxGuiTree   = 260,
    maxTextIndex = 70,
    maxRemote    = 160,
    maxWsStatic  = 70,
    maxWsEvents  = 220,
    maxEvents    = 900,
    maxTreeLines = 90,
    wsHints      = { "bobber", "bob", "float", "bite", "fish", "rod", "reel", "minigame", "water", "bait" },
}

-- [1] BUFFER & UTIL ----------------------------------------------------
local out, events, conns = {}, {}, {}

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

-- [2] HUD + SKIP LIST --------------------------------------------------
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
        Text = "Fisch Dump",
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
        Text = "1) Cast manual 1x, selesaikan minigame sampai ikan masuk.\n2) F4 atau tombol kanan = cetak + simpan laporan.",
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

-- [3] DUMP STATIS ------------------------------------------------------
local pv = "?"
pcall(function() pv = tostring(game.PlaceVersion) end)

sect("HEADER")
line("waktu        : " .. os.date("%Y-%m-%d %H:%M:%S"))
line("PlaceId      : " .. tostring(game.PlaceId))
line("GameId       : " .. tostring(game.GameId))
line("PlaceVersion : " .. pv)
line("JobId        : " .. tostring(game.JobId))
line("LocalPlayer  : " .. LP.Name .. " (" .. tostring(LP.UserId) .. ")")
line("LP attrs     : " .. extraOf(LP))

sect("REPLICATEDSTORAGE TREE (depth<=3)")
do
    local count = 0
    local function rec(parent, depth)
        if count >= CFG.maxTreeLines then return end
        for _, c in ipairs(parent:GetChildren()) do
            if count >= CFG.maxTreeLines then return end
            count += 1
            line(string.rep("  ", depth - 1) .. c.ClassName .. " '" .. c.Name .. "'" .. extraOf(c))
            if depth < 3 and #c:GetChildren() > 0 then rec(c, depth + 1) end
        end
    end
    local ok = pcall(rec, ReplicatedStorage, 1)
    line(("ditampilkan: %d%s"):format(count, ok and "" or " (scan terputus)"))
end

sect("REMOTES")
do
    local total, shown = 0, 0
    local function scan(container, label)
        local ok = pcall(function()
            for _, d in ipairs(container:GetDescendants()) do
                if d:IsA("RemoteEvent") or d:IsA("RemoteFunction") or d:IsA("UnreliableRemoteEvent") then
                    total += 1
                    if shown < CFG.maxRemote then
                        shown += 1
                        line(("[%s] %s %s%s"):format(label, d.ClassName, d:GetFullName(), extraOf(d)))
                    end
                end
            end
        end)
        if not ok then line("gagal scan remote di " .. label) end
    end
    scan(ReplicatedStorage, "RS")
    scan(workspace, "WS")
    line(("total remote: %d (ditampilkan %d)"):format(total, shown))
end

sect("WORKSPACE")
do
    local ok = pcall(function()
        local top = workspace:GetChildren()
        line(("jumlah anak langsung: %d"):format(#top))
        for i = 1, math.min(#top, 35) do
            local c = top[i]
            line(("- %s '%s'%s"):format(c.ClassName, c.Name, extraOf(c)))
        end
        if #top > 35 then line(("... +%d lainnya"):format(#top - 35)) end

        local root = getRoot()
        local matched, near = 0, 0
        local mlines, nlines = {}, {}
        for _, d in ipairs(workspace:GetDescendants()) do
            if d:IsA("BasePart") or d:IsA("Model") then
                local n = d.Name:lower()
                local hit = false
                for _, h in ipairs(CFG.wsHints) do
                    if n:find(h, 1, true) then
                        hit = true
                        break
                    end
                end
                local pos
                if d:IsA("BasePart") then
                    local okp, p = pcall(function() return d.Position end)
                    if okp then pos = p end
                else
                    local okp, p = pcall(function() return d:GetPivot().Position end)
                    if okp then pos = p end
                end
                if hit and matched < CFG.maxWsStatic then
                    matched += 1
                    mlines[#mlines + 1] = ("- %s '%s'%s%s"):format(d.ClassName, d.Name,
                        pos and (" pos=%d,%d,%d"):format(pos.X, pos.Y, pos.Z) or "", extraOf(d))
                elseif root and pos and (pos - root.Position).Magnitude <= CFG.nearRadius and near < 28 then
                    near += 1
                    nlines[#nlines + 1] = ("- %s '%s' dist=%.0f%s"):format(d.ClassName, d.Name,
                        (pos - root.Position).Magnitude, extraOf(d))
                end
            end
        end
        line("-- kandidat nama cocok hint --")
        for _, l in ipairs(mlines) do line(l) end
        line("-- part/model dalam radius " .. CFG.nearRadius .. " dari root --")
        for _, l in ipairs(nlines) do line(l) end
    end)
    if not ok then line("scan workspace gagal sebagian") end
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

sect("PLAYERSCRIPTS & PLAYERGUI (level atas)")
do
    local ps = LP:FindFirstChild("PlayerScripts")
    if ps then
        local n = 0
        for _, c in ipairs(ps:GetChildren()) do
            if n >= 40 then break end
            n += 1
            line(("- PlayerScripts/%s (%s)"):format(c.Name, c.ClassName))
            for _, g in ipairs(c:GetChildren()) do
                if n >= 40 then break end
                if g:IsA("LuaSourceContainer") or g:IsA("Folder") then
                    n += 1
                    line(("    %s/%s (%s)"):format(c.Name, g.Name, g.ClassName))
                end
            end
        end
    else
        line("PlayerScripts tidak ditemukan")
    end
    if PG then
        for _, c in ipairs(PG:GetChildren()) do
            if not isSkipped(c) then
                line(("- PlayerGui/%s (%s)%s"):format(c.Name, c.ClassName, extraOf(c)))
            end
        end
    else
        line("PlayerGui tidak ditemukan")
    end
end

sect("PLAYERGUI TREE")
do
    if PG then
        local guiCount = 0
        local function recGui(parent, depth)
            if guiCount >= CFG.maxGuiTree then return end
            for _, c in ipairs(parent:GetChildren()) do
                if guiCount >= CFG.maxGuiTree then return end
                if not isSkipped(c) then
                    if c:IsA("ScreenGui") or c:IsA("LayerCollector") then
                        guiCount += 1
                        local ok, en = pcall(function() return c.Enabled end)
                        line(string.rep("  ", depth - 1) .. ("%s '%s' enabled=%s%s"):format(
                            c.ClassName, c.Name, tostring(ok and en or "?"), extraOf(c)))
                    elseif c:IsA("GuiObject") then
                        guiCount += 1
                        line(string.rep("  ", depth - 1) .. guiSummary(c) .. extraOf(c))
                    end
                    if depth < 6 and #c:GetChildren() > 0 then
                        recGui(c, depth + 1)
                    end
                end
            end
        end
        local ok = pcall(recGui, PG, 1)
        line(("ditampilkan: %d%s"):format(guiCount, ok and "" or " (scan terputus)"))
    else
        line("PlayerGui tidak ditemukan")
    end
end

sect("TEKS VISIBEL (TextLabel/TextButton/TextBox)")
do
    if PG then
        local tcount = 0
        local ok = pcall(function()
            for _, d in ipairs(PG:GetDescendants()) do
                if tcount >= CFG.maxTextIndex then break end
                if not isSkipped(d) and (d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox")) then
                    local t = textOf(d)
                    if t then
                        local okv, vis = pcall(function() return d.Visible end)
                        if okv and vis then
                            tcount += 1
                            line(("- %s '%s' text=%s"):format(d.ClassName, d.Name, q(t)))
                        end
                    end
                end
            end
        end)
        if not ok then line("scan teks terputus") end
        line(("ditampilkan: %d"):format(tcount))
    end
end

-- [4] EVENT DINAMIS ----------------------------------------------------
local evStart = os.clock()
local function ev(kind, msg)
    if #events >= CFG.maxEvents then return end
    events[#events + 1] = ("[%6.2fs] %-6s %s"):format(os.clock() - evStart, kind, msg)
end
local function track(c) conns[#conns + 1] = c end

if PG then
    track(PG.DescendantAdded:Connect(function(d)
        if isSkipped(d) then return end
        if d:IsA("GuiObject") then
            ev("+gui", guiSummary(d) .. extraOf(d) .. "  path=" .. d:GetFullName())
        elseif d:IsA("ScreenGui") or d:IsA("LayerCollector") then
            local ok, en = pcall(function() return d.Enabled end)
            ev("+gui", ("%s '%s' enabled=%s%s path=%s"):format(
                d.ClassName, d.Name, tostring(ok and en or "?"), extraOf(d), d:GetFullName()))
        end
    end))
end

do
    local wsEvCount = 0
    track(workspace.DescendantAdded:Connect(function(d)
        if wsEvCount >= CFG.maxWsEvents then return end
        if not (d:IsA("BasePart") or d:IsA("Model") or d:IsA("Tool")) then return end
        local n = d.Name:lower()
        local hit = false
        for _, h in ipairs(CFG.wsHints) do
            if n:find(h, 1, true) then
                hit = true
                break
            end
        end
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

track(UIS.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.F4 then finishRequested = true end
end))

local prevVisible, prevText = {}, {}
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
    for _, d in ipairs(PG:GetDescendants()) do
        if not isSkipped(d) and d:IsA("GuiObject") then
            local okv, vis = pcall(function() return d.Visible end)
            if okv and vis then
                seen[d] = true
                if not prevVisible[d] then
                    ev("~vis", guiSummary(d) .. extraOf(d) .. "  path=" .. d:GetFullName())
                end
                local isTxt = d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox")
                if isTxt then
                    local t = textOf(d) or ""
                    seenText[d] = t
                    if prevVisible[d] and prevText[d] ~= nil and prevText[d] ~= t then
                        ev("txt", ("%s '%s' %s -> %s  path=%s"):format(
                            d.ClassName, d.Name, q(prevText[d]), q(t), d:GetFullName()))
                    end
                end
            end
        end
    end

    for d in pairs(prevVisible) do
        if not seen[d] then
            local ok, area = pcall(function()
                return d.AbsoluteSize.X * d.AbsoluteSize.Y
            end)
            local nm = tostring(d.Name):lower()
            local named = false
            for _, h in ipairs(CFG.wsHints) do
                if nm:find(h, 1, true) then
                    named = true
                    break
                end
            end
            if (ok and area > 8000) or named then
                ev("~hid", guiSummary(d) .. "  path=" .. d:GetFullName())
            end
        end
    end

    prevVisible = seen
    prevText = seenText
end

local tDyn = os.clock()

if PG then
    task.spawn(function()
        while not finishRequested do
            local ok, err = pcall(pollOnce)
            if not ok then ev("err", tostring(err)) end
            task.wait(CFG.poll)
        end
    end)
end

task.spawn(function()
    while not finishRequested do
        if statusLabel then
            local left = math.max(0, CFG.duration - (os.clock() - tDyn))
            statusLabel.Text = ("event: %d | sisa %ds | F4 = selesai"):format(#events, math.ceil(left))
        end
        if (os.clock() - tDyn) >= CFG.duration then finishRequested = true end
        task.wait(0.2)
    end
end)

-- [5] FINISH & LAPORAN -------------------------------------------------
local function finish()
    if finishRequested == "done" then return end
    finishRequested = "done"

    for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    if hudGui then pcall(function() hudGui:Destroy() end) end

    local report = {}
    for _, l in ipairs(out) do report[#report + 1] = l end
    report[#report + 1] = ""
    report[#report + 1] = "==== EVENT DINAMIS (urutan waktu) ===="
    if #events == 0 then report[#report + 1] = "(tidak ada event tertangkap)" end
    for _, l in ipairs(events) do report[#report + 1] = l end

    report[#report + 1] = ""
    report[#report + 1] = "==== RINGKASAN NAMA UNIK DI EVENT ===="
    local uniq, order = {}, {}
    for _, l in ipairs(events) do
        local rest = l:match("%]%s+%S+%s+(.*)$")
        if rest then
            local nm = rest:match("'([^']+)'")
            local kind = l:match("%]%s+(%S+)%s+")
            if nm and kind then
                local key = kind .. "|" .. nm
                if not uniq[key] then
                    uniq[key] = true
                    order[#order + 1] = key
                end
            end
        end
    end
    table.sort(order)
    for _, k in ipairs(order) do report[#report + 1] = k end
    report[#report + 1] = ("total event: %d%s | total baris: %d"):format(
        #events, #events >= CFG.maxEvents and " (terpotong)" or "", #report)

    local full = table.concat(report, "\n")

    local fname = "fisch-dump-" .. os.date("%Y%m%d-%H%M%S") .. ".txt"
    local saved, clip = false, false
    if type(writefile) == "function" then
        saved = pcall(function() writefile(fname, full) end)
    end
    if type(setclipboard) == "function" then
        clip = pcall(function() setclipboard(full) end)
    end

    print(("==== [fisch-dump] selesai: %d baris, %d event ===="):format(#report, #events))
    print("file     : " .. (saved and (fname .. " (workspace Delta)") or "tidak tersimpan (writefile tidak tersedia)"))
    print("clipboard: " .. (clip and "ya (tempel ke chat / file)" or "tidak"))

    local chunk = 25
    for i = 1, #report, chunk do
        local last = math.min(i + chunk - 1, #report)
        print(("[dump %d-%d]\n%s"):format(i, last, table.concat(report, "\n", i, last)))
    end
    print("[fisch-dump] selesai. Salin file/clipboard dan kirim ke chat.")
end

while not finishRequested do task.wait(0.1) end
task.wait(0.2)
finish()
