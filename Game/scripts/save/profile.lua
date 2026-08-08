-- 单机玩家档持久块注册、迁移、序列化和 Save_* 桥接。
-- 模块注册示例：
--   Profile_RegisterSaved("match_player", {
--       version = 1,
--       default = function() return { match_sequence = 0 } end,
--       migrate = function(old) return old end,
--   })
--   local data = Profile_Get("match_player")
--   Profile_SaveKey("match_player")

Profile_State = Profile_State or {
    registry = {},   -- key -> { version, default(fn), migrate(fn) }
    data     = {},   -- key -> 活表（已加载/迁移后）
    loaded   = {},   -- key -> true（已从盘加载过，避免重复读）
}

local SAVE_PREFIX = "profile."

-- ---------- 序列化：Lua 表 ⇄ 字面量字符串（无 json 依赖）----------
local function ser(v, out)
    local t = type(v)
    if t == "number" or t == "boolean" then
        out[#out + 1] = tostring(v)
    elseif t == "string" then
        out[#out + 1] = string.format("%q", v)
    elseif t == "table" then
        out[#out + 1] = "{"
        local n = 0
        for i, item in ipairs(v) do
            ser(item, out); out[#out + 1] = ","
            n = i
        end
        for k, val in pairs(v) do
            local is_arr_idx = (type(k) == "number" and k == math.floor(k) and k >= 1 and k <= n)
            if not is_arr_idx then
                if type(k) == "string" then
                    out[#out + 1] = "[" .. string.format("%q", k) .. "]="
                elseif type(k) == "number" then
                    out[#out + 1] = "[" .. tostring(k) .. "]="
                else
                    is_arr_idx = true   -- 非 string/number 键跳过（不可序列化）
                end
                if not is_arr_idx then ser(val, out); out[#out + 1] = "," end
            end
        end
        out[#out + 1] = "}"
    else
        out[#out + 1] = "nil"   -- function/userdata/nil 不存
    end
end

function Profile_Serialize(tbl)
    local out = {}
    ser(tbl, out)
    return table.concat(out)
end

function Profile_Deserialize(str)
    if not str or str == "" then return nil end
    local chunk = load("return " .. str)   -- xLua = Lua 5.3
    if not chunk then return nil end
    local ok, val = pcall(chunk)
    if ok and type(val) == "table" then return val end
    return nil
end

-- ---------- 注册 / 读 / 存 / 载 ----------
function Profile_RegisterSaved(key, opts)
    if type(key) ~= "string" or key == "" then return end
    opts = opts or {}
    Profile_State.registry[key] = {
        version = opts.version or 1,
        default = opts.default,   -- fn() -> table
        migrate = opts.migrate,   -- fn(oldData, oldVer) -> newData
    }
end

local function make_default(reg)
    if reg and reg.default then
        local ok, d = pcall(reg.default)
        if ok and type(d) == "table" then return d end
    end
    return {}
end

local function load_one(key)
    local reg = Profile_State.registry[key]
    if not reg then return {} end
    local box = Profile_Deserialize(Save_GetString(SAVE_PREFIX .. key, ""))   -- { v=版本, d=数据 }
    local data
    if box and type(box.d) == "table" then
        data = box.d
        local old_ver = box.v or 1
        if old_ver ~= reg.version and reg.migrate then
            local ok, nd = pcall(reg.migrate, data, old_ver)
            if ok and type(nd) == "table" then data = nd end
        end
    else
        data = make_default(reg)
    end
    Profile_State.data[key] = data
    Profile_State.loaded[key] = true
    return data
end

-- 取某块活表（首次访问惰性加载+迁移；之后直接返回同一实例，可原地改）
function Profile_Get(key)
    if Profile_State.loaded[key] then return Profile_State.data[key] end
    return load_one(key)
end

-- 单块落盘（带版本盒 { v, d }）
function Profile_SaveKey(key)
    local reg = Profile_State.registry[key]
    local data = Profile_State.data[key]
    if not reg or type(data) ~= "table" then return end
    Save_SetString(SAVE_PREFIX .. key, Profile_Serialize({ v = reg.version, d = data }))
end

-- 存盘点：先发 ON_PROFILE_SAVE（模块刷运行时→块），再落全部已加载块
function Profile_Save()
    if Event_Emit then Event_Emit("ON_PROFILE_SAVE") end
    for key in pairs(Profile_State.registry) do
        if Profile_State.loaded[key] then Profile_SaveKey(key) end
    end
end

-- 批量加载全部已注册块（一般在所有模块注册完后调一次；不调也行，Profile_Get 惰性加载）
function Profile_Load()
    for key in pairs(Profile_State.registry) do load_one(key) end
    if Event_Emit then Event_Emit("ON_PROFILE_LOAD") end
end

print("[profile] loaded - 存盘对象就绪（RegisterSaved/Get/Save/Load + 版本迁移）")

