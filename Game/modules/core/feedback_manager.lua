-- Game/lua/module/core/feedback_manager.lua
-- Agent E / Step 6.5 — Lua 表现层门面
--
-- 封装 C# 端 5 个全局函数（HitFeedback_Play / DamageNum_Spawn / VFX_Play / VFX_PlayOnUnit / Device_Vibrate）
-- 业务 Lua（gameplay / ui / managers）**只调 Feedback_*** 不直调底层 C# 名，方便未来重构。
--
-- xLua delegate userdata 坑（AGENTS.md §6）：
--   C# Action 注入 Lua 后是 userdata 而非 function。
--   判断可用性必须用 `if Feedback_State.fn ~= nil`，不能用 `if Feedback_State.fn then`。
--
-- 命名约定（AGENTS.md §6）：
--   - 全局 `Feedback_*` 函数（动词式：Feedback_Hit / Feedback_DamageNumber）
--   - 状态用 `Feedback_State = Feedback_State or {...}` 幂等 table（支持热重载）
--   - 不返回 module table（no `local M = {} / return M`）

Feedback_State = Feedback_State or {
    ready = false,
    -- 触觉震动总开关（2026-06-07）：微信 WebGL 包曾因缺 HapticBridge.jslib → 调 Device_Vibrate
    --   触发 Emscripten abort（missing function）→ WXUncaughtException → 点/拖卡片必崩。
    --   jslib 已补（Assets/Plugins/WebGL/HapticBridge.jslib），但需**重新出包**才生效。
    --   在重新出包前先置 false：走 Lua 热更绕过崩溃（震动暂时不响，不影响玩）。
    --   带 jslib 重新出包后把这里改回 true 即恢复真震动（纯 Lua 热更，无需再出包）。
    haptic_enabled    = false,
    -- 触觉震动 4 档时长（ms），与 GameConfig.txt haptic_* 同步
    haptic_pickup_ms  = 10,
    haptic_green_ms   = 15,
    haptic_success_ms = 25,
    haptic_red_ms     = 5,
    -- 屏幕震动(屏震)总开关（2026-06-07 排障）：用户要求关掉所有"震动/抖动反馈"做干净基线，
    --   确认"整屏拉大缩小"脉冲与震动无关（脉冲实为微信画布层重缩放，见 findings.md）。
    --   false = Boss入场/开波/拖红格/暴击 都不再抖相机。要恢复改回 true（纯 Lua 热更）。
    shake_enabled     = false,
}

-- 飘字 type 枚举（与 DamageNumberManager.cs 内部 type 对齐）
DAMAGE_TYPE_PHYS     = 0
DAMAGE_TYPE_MAGIC    = 1
DAMAGE_TYPE_CRIT     = 2
DAMAGE_TYPE_HEAL     = 3
DAMAGE_TYPE_MISS     = 4
DAMAGE_TYPE_FIRE     = 5
DAMAGE_TYPE_WATER    = 6
DAMAGE_TYPE_THUNDER  = 7
DAMAGE_TYPE_POISON   = 8
DAMAGE_TYPE_DEALT    = 9    -- 造成伤害方（绿字，测试用）
DAMAGE_TYPE_TAKEN    = 10   -- 被击方（红字，测试用）

-- HitFeedback type 枚举
HIT_TYPE_NORMAL          = 0
HIT_TYPE_CRIT            = 1
HIT_TYPE_DIE             = 2
HIT_TYPE_SCREEN_SHAKE    = 3

-- ============ 初始化 ============

function Feedback_Init()
    -- 检查 5 个 C# 端全局函数是否注入
    if HitFeedback_Play == nil then
        print("[feedback] HitFeedback_Play NOT injected — HitFeedback 调用将被静默忽略")
    end
    if DamageNum_Spawn == nil then
        print("[feedback] DamageNum_Spawn NOT injected — 飘字调用将被静默忽略")
    end
    if VFX_Play == nil then
        print("[feedback] VFX_Play NOT injected — VFX 调用将被静默忽略")
    end
    if VFX_PlayOnUnit == nil then
        print("[feedback] VFX_PlayOnUnit NOT injected")
    end
    if Device_Vibrate == nil then
        print("[feedback] Device_Vibrate NOT injected — 震动调用将被静默忽略")
    end
    Feedback_State.ready = true
    print("[feedback] init done")
end

-- ============ 打击四件套 ============

-- 命中反馈（unit 句柄 + 是否暴击 + 是否致死）
-- handle: long (Battle_SpawnUnit 返回)
function Feedback_Hit(handle, isCritical, isKill)
    if HitFeedback_Play == nil then return end
    local hit_type = HIT_TYPE_NORMAL
    if isKill then
        hit_type = HIT_TYPE_DIE
    elseif isCritical then
        -- shake 关闭时暴击降级为普通命中：C# 端 CRIT(type1) 会触发屏震+顿帧，NORMAL 只闪白
        hit_type = Feedback_State.shake_enabled and HIT_TYPE_CRIT or HIT_TYPE_NORMAL
    end
    HitFeedback_Play(handle, hit_type)
end

-- 屏震（全局，无需 unit；用于拖拽红色态、Boss 入场、大招等）
function Feedback_ScreenShakeGlobal()
    if not Feedback_State.shake_enabled then return end  -- 见 Feedback_State.shake_enabled（排障期关屏震）
    if HitFeedback_Play == nil then return end
    HitFeedback_Play(0, HIT_TYPE_SCREEN_SHAKE)
end

-- ============ 飘字 ============

-- 通用飘字 spawn
-- worldX/worldY: world 坐标（业务通过 Battle_CellToWorldX/Y 拿到）
-- value: 整数（KMB 格式化由 C# 端处理）
-- damageType: DAMAGE_TYPE_* 枚举
function Feedback_DamageNumber(worldX, worldY, value, damageType)
    if DamageNum_Spawn == nil then return end
    DamageNum_Spawn(worldX, worldY, value, damageType or DAMAGE_TYPE_PHYS)
end

-- 便捷接口：物理伤害
function Feedback_DamagePhys(worldX, worldY, value)
    Feedback_DamageNumber(worldX, worldY, value, DAMAGE_TYPE_PHYS)
end

-- 便捷接口：暴击
function Feedback_DamageCrit(worldX, worldY, value)
    Feedback_DamageNumber(worldX, worldY, value, DAMAGE_TYPE_CRIT)
end

-- 便捷接口：治疗
function Feedback_Heal(worldX, worldY, value)
    Feedback_DamageNumber(worldX, worldY, value, DAMAGE_TYPE_HEAL)
end

-- 便捷接口：MISS
function Feedback_Miss(worldX, worldY)
    Feedback_DamageNumber(worldX, worldY, 0, DAMAGE_TYPE_MISS)
end

-- 便捷接口：造成伤害方飘绿字（测试观察用 —— 攻击者自身位置）
function Feedback_DamageDealt(worldX, worldY, value)
    Feedback_DamageNumber(worldX, worldY, value, DAMAGE_TYPE_DEALT)
end

-- 便捷接口：被击方飘红字（测试观察用 —— 受击者自身位置）
function Feedback_DamageTaken(worldX, worldY, value)
    Feedback_DamageNumber(worldX, worldY, value, DAMAGE_TYPE_TAKEN)
end

-- 便捷接口：元素伤害（element_id 对应 enum_def）
-- element_id: 1=fire 2=water 3=thunder 4=poison（与 element_resist.txt 对齐）
function Feedback_DamageElement(worldX, worldY, value, element_id)
    local map = { [1] = DAMAGE_TYPE_FIRE, [2] = DAMAGE_TYPE_WATER, [3] = DAMAGE_TYPE_THUNDER, [4] = DAMAGE_TYPE_POISON }
    local t = map[element_id] or DAMAGE_TYPE_PHYS
    Feedback_DamageNumber(worldX, worldY, value, t)
end

-- ============ VFX ============

-- 固定位置播放 vfx（worldX/Y 来自 Battle_CellToWorldX/Y 等）
-- vfxKey: vfx.txt 的 id 字段（如 "hit_white" / "vfx_qinglong_yanyue"）
-- duration: 可选，0 = 走 vfx.txt 配置的 duration
function Feedback_VFX(vfxKey, worldX, worldY, duration)
    if VFX_Play == nil then return end
    VFX_Play(vfxKey, worldX, worldY, duration or 0)
end

-- 跟随单位播放 vfx（如 buff aura / debuff dot）
function Feedback_VFXOnUnit(handle, vfxKey)
    if VFX_PlayOnUnit == nil then return end
    VFX_PlayOnUnit(handle, vfxKey)
end

-- ============ 触觉震动（4 档） ============

-- 通用接口（ms 由业务定）
function Feedback_Vibrate(ms)
    if not Feedback_State.haptic_enabled then return end  -- 见 Feedback_State.haptic_enabled 注释：缺 jslib 时绕过崩溃
    if Device_Vibrate == nil then return end
    Device_Vibrate(ms or 15)
end

-- 拖拽起手（最轻 10ms）
function Feedback_VibratePickup()
    Feedback_Vibrate(Feedback_State.haptic_pickup_ms)
end

-- 拖拽绿色态（可放下，15ms）
function Feedback_VibrateGreen()
    Feedback_Vibrate(Feedback_State.haptic_green_ms)
end

-- 拖拽成功 / 合成完成（最强 25ms）
function Feedback_VibrateSuccess()
    Feedback_Vibrate(Feedback_State.haptic_success_ms)
end

-- 拖拽红色态（不可放，最轻 5ms 警示）
function Feedback_VibrateRed()
    Feedback_Vibrate(Feedback_State.haptic_red_ms)
end

-- ============ 组合便捷接口 ============

-- 红色态完整反馈：触觉 + 屏震
function Feedback_RedDenied()
    Feedback_VibrateRed()
    Feedback_ScreenShakeGlobal()
end

-- 合成 / 升级成功完整反馈：触觉 + vfx + 飘字（业务在合适位置调）
function Feedback_SynthSuccess(worldX, worldY)
    Feedback_VibrateSuccess()
    Feedback_VFX("synth_uplight", worldX, worldY, 0)
end

-- 单位升级闪光
function Feedback_LevelUp(worldX, worldY)
    Feedback_VibrateSuccess()
    Feedback_VFX("levelup_aura", worldX, worldY, 0)
end

