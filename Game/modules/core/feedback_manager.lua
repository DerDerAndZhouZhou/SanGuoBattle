Feedback_State = Feedback_State or {
    ready = false,
    haptic_enabled = false,
    shake_enabled = false,
    haptic_pickup_ms = 10,
    haptic_green_ms = 15,
    haptic_success_ms = 25,
    haptic_red_ms = 5,
}

DAMAGE_TYPE_PHYS = 0
DAMAGE_TYPE_MAGIC = 1
DAMAGE_TYPE_CRIT = 2
DAMAGE_TYPE_HEAL = 3
DAMAGE_TYPE_MISS = 4
DAMAGE_TYPE_FIRE = 5
DAMAGE_TYPE_WATER = 6
DAMAGE_TYPE_THUNDER = 7
DAMAGE_TYPE_POISON = 8
DAMAGE_TYPE_DEALT = 9
DAMAGE_TYPE_TAKEN = 10

HIT_TYPE_NORMAL = 0
HIT_TYPE_CRIT = 1
HIT_TYPE_DIE = 2
HIT_TYPE_SCREEN_SHAKE = 3

local function feedback_config_int(
        key, default_value)
    local bridge = CS
        and CS.HeroDefense
        and CS.HeroDefense.Config
        and CS.HeroDefense.Config.ConfigBridge
        or nil
    if bridge == nil or Row_GetInt == nil then
        return default_value
    end
    local row = bridge.GetTableInfo(
        "GameConfig", "key", key)
    if row == nil then
        return default_value
    end
    return Row_GetInt(
        row, "value", default_value)
end

function Feedback_Init()
    Feedback_State.haptic_pickup_ms =
        feedback_config_int(
            "haptic_pickup_ms", 10)
    Feedback_State.haptic_green_ms =
        feedback_config_int(
            "haptic_green_ms", 15)
    Feedback_State.haptic_success_ms =
        feedback_config_int(
            "haptic_success_ms", 25)
    Feedback_State.haptic_red_ms =
        feedback_config_int(
            "haptic_red_ms", 5)
    Feedback_State.ready = true
    return true
end

function Feedback_Hit(
        handle, is_critical, is_kill)
    if HitFeedback_Play == nil then
        return
    end
    local hit_type = HIT_TYPE_NORMAL
    if is_kill then
        hit_type = HIT_TYPE_DIE
    elseif is_critical
            and Feedback_State.shake_enabled then
        hit_type = HIT_TYPE_CRIT
    end
    HitFeedback_Play(handle, hit_type)
end

function Feedback_ScreenShakeGlobal()
    if Feedback_State.shake_enabled
            and HitFeedback_Play ~= nil then
        HitFeedback_Play(
            0, HIT_TYPE_SCREEN_SHAKE)
    end
end

function Feedback_DamageNumber(
        world_x, world_y, value, damage_type)
    if DamageNum_Spawn ~= nil then
        DamageNum_Spawn(
            world_x,
            world_y,
            value,
            damage_type or DAMAGE_TYPE_PHYS)
    end
end

function Feedback_DamagePhys(
        world_x, world_y, value)
    Feedback_DamageNumber(
        world_x, world_y, value,
        DAMAGE_TYPE_PHYS)
end

function Feedback_DamageCrit(
        world_x, world_y, value)
    Feedback_DamageNumber(
        world_x, world_y, value,
        DAMAGE_TYPE_CRIT)
end

function Feedback_Heal(
        world_x, world_y, value)
    Feedback_DamageNumber(
        world_x, world_y, value,
        DAMAGE_TYPE_HEAL)
end

function Feedback_Miss(world_x, world_y)
    Feedback_DamageNumber(
        world_x, world_y, 0,
        DAMAGE_TYPE_MISS)
end

function Feedback_VFX(
        vfx_key, world_x, world_y, duration)
    if VFX_Play ~= nil then
        VFX_Play(
            vfx_key,
            world_x,
            world_y,
            duration or 0)
    end
end

function Feedback_VFXOnUnit(
        handle, vfx_key)
    if VFX_PlayOnUnit ~= nil then
        VFX_PlayOnUnit(handle, vfx_key)
    end
end

function Feedback_Vibrate(ms)
    if Feedback_State.haptic_enabled
            and Device_Vibrate ~= nil then
        Device_Vibrate(ms or 15)
    end
end

function Feedback_VibratePickup()
    Feedback_Vibrate(
        Feedback_State.haptic_pickup_ms)
end

function Feedback_VibrateGreen()
    Feedback_Vibrate(
        Feedback_State.haptic_green_ms)
end

function Feedback_VibrateSuccess()
    Feedback_Vibrate(
        Feedback_State.haptic_success_ms)
end

function Feedback_VibrateRed()
    Feedback_Vibrate(
        Feedback_State.haptic_red_ms)
end
