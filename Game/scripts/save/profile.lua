-- ============================================================
-- profile.lua — 存盘对象（五层重组 v3 阶段 B·2026-06-18）
-- ≈BHQSL `module:RegisterSavedData`：单机本地玩家档。各模块注册"持久块"，
-- Profile 负责 版本迁移 + 序列化 + 落 Save_* KV（后端 SaveManager·可换 本地/抖音云/自建服务器·见 ISaveBackend）。
--
-- 用法（模块加载时注册 → 运行时读写 → 存盘点保存）：
--   Profile_RegisterSaved("shop", { version=1, default=function() return {refresh_count=0} end,
--                                    migrate=function(old, oldVer) return old end })
--   local d = Profile_Get("shop")        -- 取活表（首取惰性加载+迁移；之后直接返回）
--   d.refresh_count = d.refresh_count + 1 -- 直接改活表
--   Profile_Save()                        -- 存盘点（局结算/暂停/退出）→ 全部已加载块落盘
--   -- 模块可 Event_On("ON_PROFILE_SAVE", fn) 在保存前把运行时状态刷进自己的块；ON_PROFILE_LOAD 同理
--
-- 全局函数风格（无 local M）；状态走幂等 table（AGENTS.md §6）。无 json 依赖，自带 Lua 字面量序列化。
-- ============================================================

Profile_State = Profile_State or {
    registry = {},   -- key -> { version, default(fn), migrate(fn) }
    data     = {},   -- key -> 活表（已加载/迁移后）
    loaded   = {},   -- key -> true（已从盘加载过，避免重复读）
}

local SAVE_PREFIX = "profile."   -- Save_ KV key 前缀（与现有扁平 KV 隔离，不撞 level_cleared_ids 等）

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

