-- ============================================================
-- config_row.lua - Dictionary<string,object> 行透明访问助手
-- xLua 在 generic Dictionary 上不路由 [] / . 到 get_Item，
-- 走 ConfigBridge 提供的强类型 helper 拿值。
-- ============================================================

local _cfg_module = nil
local function _bridge()
    if _cfg_module == nil and CS and CS.HeroDefense and CS.HeroDefense.Config then
        _cfg_module = CS.HeroDefense.Config.ConfigBridge
    end
    return _cfg_module
end

function Row_GetRaw(row, key)
    if row == nil or key == nil then return nil end
    local b = _bridge(); if b == nil then return nil end
    return b.GetFieldRaw(row, key)
end

function Row_GetInt(row, key, default)
    if row == nil or key == nil then return default or 0 end
    local b = _bridge(); if b == nil then return default or 0 end
    return b.GetFieldInt(row, key, default or 0)
end

function Row_GetFloat(row, key, default)
    if row == nil or key == nil then return default or 0.0 end
    local b = _bridge(); if b == nil then return default or 0.0 end
    return b.GetFieldFloat(row, key, default or 0.0)
end

function Row_GetString(row, key, default)
    if row == nil or key == nil then return default or "" end
    local b = _bridge(); if b == nil then return default or "" end
    return b.GetFieldString(row, key, default or "")
end

function Row_GetBool(row, key, default)
    if row == nil or key == nil then return default == true end
    local b = _bridge(); if b == nil then return default == true end
    return b.GetFieldBool(row, key, default == true)
end

-- 读 int[] 字段 → Lua array（{1,2,3}），字段缺失/空数组返回 {}
-- C# 返回 List<int>，本函数转为 Lua 顺序表
function Row_GetIntArray(row, key)
    local result = {}
    if row == nil or key == nil then return result end
    local b = _bridge(); if b == nil then return result end
    local ilist = b.GetFieldIntArray(row, key)
    if ilist == nil then return result end
    if ilist.Count ~= nil then
        for i = 0, ilist.Count - 1 do result[#result+1] = ilist[i] end
    else
        for _, v in ipairs(ilist) do result[#result+1] = v end
    end
    return result
end

-- Phase 2.5 — 读 json 列（嵌套数组，如 occupy.shape_mask = "[[1,0],[1,1]]"）
-- C# ConfigBridge.GetFieldTable 返回 List<object>（顶层）+ 嵌套 List<object> 或 int 元素
-- xLua 把 List<object> 当 IList 处理，本函数递归转 Lua sequence
function Row_GetTable(row, key)
    if row == nil or key == nil then return nil end
    local b = _bridge(); if b == nil then return nil end
    local raw = b.GetFieldTable(row, key)
    if raw == nil then return nil end
    return _convert_clr_list(raw)
end

-- 把 C# List<object> / object[] 递归转 Lua 顺序表
function _convert_clr_list(v)
    if v == nil then return nil end
    -- 基础类型直接返回
    local t = type(v)
    if t == "number" or t == "string" or t == "boolean" then return v end
    -- 已是 Lua table（嵌套时本函数返回过）
    if t == "table" then
        local result = {}
        for i = 1, #v do
            result[i] = _convert_clr_list(v[i])
        end
        return result
    end
    -- xLua userdata：尝试 .Count（IList） + 下标
    if t == "userdata" then
        if v.Count ~= nil then
            local result = {}
            for i = 0, v.Count - 1 do
                result[i + 1] = _convert_clr_list(v[i])
            end
            return result
        end
        -- 不是 list，可能是单值（int 装箱）：尝试 tostring + tonumber
        local s = tostring(v)
        local n = tonumber(s)
        if n ~= nil then return n end
        return s
    end
    return v
end

-- Dictionary IList<row> → Lua array（xLua 不能 ipairs 直接遍历 List）
function Row_ListToArray(ilist)
    local result = {}
    if ilist == nil then return result end
    if ilist.Count ~= nil then
        for i = 0, ilist.Count - 1 do result[#result+1] = ilist[i] end
    else
        for _, v in ipairs(ilist) do result[#result+1] = v end
    end
    return result
end
