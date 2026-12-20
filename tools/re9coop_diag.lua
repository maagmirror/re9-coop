-- re9coop_diag.lua (modified build, diagnostic only)
-- Maps the code addresses from the crash call stacks in re2_framework_log.txt to the game methods that
-- contain them, using the game's own type database. Runs once a few seconds after the game starts and
-- writes reframework/data/re9coop_addrmap.txt. Changes nothing in the game. Delete it once that file
-- exists.

local TARGETS = {
    -- in-game crashes (2026-12-19 21:13 / 21:33): RIP, callers
    0x14558f868, 0x14558f799, 0x14558f89a, 0x145556331, 0x140017c04, 0x1456465ca, 0x14006e9dd, 0x14006e7a1, 0x140af4048,
    -- title-menu crashes (21:01 / 21:20)
    0x1455596f1, 0x145559709, 0x145567a04, 0x145553eda, 0x145553b87, 0x14020bbe2, 0x14020baef,
}
local OUT = "re9coop_addrmap.txt"

local function to_addr(p)
    if p == nil then return nil end
    if type(p) == "number" then return p end
    local ok, v = pcall(sdk.to_int64, p)
    if ok and type(v) == "number" then return v end
    ok, v = pcall(tonumber, tostring(p):match("0x%x+"))
    return ok and v or nil
end

local function run()
    local tdb = sdk.get_tdb()
    local n = tdb:get_num_methods()
    -- best[i] = { addr, name } of the method with the highest start <= target i
    local best, nxt = {}, {}
    for i = 0, n - 1 do
        local ok, m = pcall(tdb.get_method, tdb, i)
        if ok and m then
            local okf, f = pcall(m.get_function, m)
            local a = okf and to_addr(f)
            if a and a > 0x140000000 then
                for k, t in ipairs(TARGETS) do
                    if a <= t then
                        if best[k] == nil or a > best[k][1] then best[k] = { a, m } end
                    elseif nxt[k] == nil or a < nxt[k][1] then
                        nxt[k] = { a, m }
                    end
                end
            end
        end
    end
    local function name_of(m)
        local ok, s = pcall(function()
            return m:get_declaring_type():get_full_name() .. "." .. m:get_name()
        end)
        return ok and s or "?"
    end
    local lines = { "re9coop address map (" .. n .. " methods)" }
    for k, t in ipairs(TARGETS) do
        local b, x = best[k], nxt[k]
        lines[#lines + 1] = string.format("0x%x  in/after %s +0x%x   (next: %s at +0x%x)", t,
            b and name_of(b[2]) or "-", b and (t - b[1]) or 0,
            x and name_of(x[2]) or "-", x and (x[1] - t) or 0)
    end
    fs.write(OUT, table.concat(lines, "\n") .. "\n")
    log.info("[re9coop_diag] wrote reframework/data/" .. OUT)
end

local start = os.clock()
local done = false
re.on_frame(function()
    if done or os.clock() - start < 5 then return end
    done = true
    local ok, err = pcall(run)
    if not ok then
        fs.write(OUT, "failed: " .. tostring(err) .. "\n")
        log.info("[re9coop_diag] failed: " .. tostring(err))
    end
end)
