-- ============================================================
-- class.lua - Lua OOP 基础类系统
-- 提供类定义、继承、实例化功能（全局 Class 函数）
-- ============================================================

---@param className string 类名
---@param super table 父类（可选）
---@return table 新类
function Class(className, super)
    local cls = {}
    cls.__className = className
    cls.__index = cls

    if super then
        setmetatable(cls, { __index = super })
        cls.super = super
    end

    --- 创建类实例
    function cls:New(...)
        local instance = setmetatable({}, cls)
        if instance.Ctor then
            instance:Ctor(...)
        end
        return instance
    end

    return cls
end
