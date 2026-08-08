Match_SelfTestState = Match_SelfTestState or {
    tests = 0,
    failures = {},
    trace_hash = "",
}

local REQUIRED_API = {
    "Match_ConfigLoad",
    "Match_ConfigValidate",
    "Match_SeedFromProfile",
    "Match_RngCreate",
    "Match_RngNextInt",
    "Match_RngSample",
    "Match_Create",
    "Match_CloneForMutation",
    "Match_SetupDrawRosters",
    "Match_SetupReplaceHero",
    "Match_SetupConfirmRoster",
    "Match_SetupBuildPassiveCandidates",
    "Match_SetupAssignPassive",
    "Match_SetupAutoAssignPassives",
    "Match_SetupConfirmPassives",
    "Match_IsPassiveEligible",
    "Match_GetPassiveScore",
    "Match_ValidatePassiveCandidateIds",
    "MatchPlayer_DefaultProfile",
    "MatchPlayer_NormalizeProfile",
    "MatchSetup_CreateFromProfile",
    "MatchSetup_PublishPending",
    "MatchSetup_ConsumePending",
    "Match_SetFormation",
    "Match_AdjustTroops",
    "Match_PrepareRound",
    "Match_NavigationStep",
    "Match_SelectTarget",
    "Match_IsInAttackRange",
    "Match_GetEntity",
    "Match_ResolveMoveSemantic",
    "Match_ResolveAttackSemantic",
    "Match_ResolveDeathSemantic",
    "Match_ResetTroopPulseInPlace",
    "Match_EffectBuildLegacyCommand",
    "Match_BuildConfiguredEffectCommands",
    "Match_BuildSkillCommands",
    "Match_BuildNormalAttackCommands",
    "Match_GetNormalOutputBonusBp",
    "Match_TriggerFirstContactInPlace",
    "Match_TroopPulseAdvanceInPlace",
    "Match_GetModifierBp",
    "Match_CombatStep",
    "Match_GetFortification",
    "Match_PreviewRetreatLoss",
    "Match_BuildTowerCommands",
    "Match_SiegeStep",
    "Match_RequestReady",
    "Match_RequestRetreat",
    "Match_BotPrepareRoster",
    "Match_BotPrepareRound",
    "Match_BotShouldRetreat",
    "Match_BotCombatTick",
    "Match_Step",
    "Match_AssignHero",
    "Match_UnassignHero",
    "Match_ReplaceHero",
    "Match_SetSlotTroops",
    "Match_BeginRound",
    "Match_LockRound",
    "Match_AdvanceClock",
    "Match_ApplyEventBatch",
    "Match_ResolveRound",
    "Match_GetSnapshot",
    "Match_GetEventTrace",
    "Match_AssertInvariants",
}

local EXPECTED_RULES = {
    fixed_point_scale = 100,
    logic_tick_ms = 50,
    grid_id = 3,
    roster_size = 6,
    hero_pool_size = 15,
    active_slot_count = 3,
    initial_total_troops = 1000,
    slot_troop_cap = 100,
    troop_adjust_step = 20,
    max_rounds = 5,
    roster_setup_ms = 10000,
    max_roster_replacements = 2,
    passive_setup_ms = 20000,
    passive_draw_count = 8,
    passive_favorite_slots = 2,
    passive_fallback_attempts = 32,
    passive_base_score = 10,
    passive_primary_tag_score = 30,
    passive_secondary_tag_score = 12,
    passive_synergy_score = 8,
    passive_anti_tag_score = -20,
    round_prep_ms = 10000,
    round_resolve_ms = 600,
    normal_troop_share_bp = 8000,
    normal_hero_share_bp = 2000,
    direct_hero_cap_bp = 1200,
    hero_death_troop_loss_bp = 5000,
    effective_power_troop_bp = 7000,
    effective_power_hero_bp = 3000,
    troop_counter_bonus_bp = 1500,
    same_troop_two_bonus_bp = 1000,
    same_troop_three_bonus_bp = 2000,
    target_refresh_ms = 250,
    reservation_distance = 2,
    blocked_repath_ms = 600,
    blocked_side_step_cols = 1,
    locked_target_score = -10000,
    same_col_score = 0,
    adjacent_col_score = 25,
    far_col_score = 60,
    path_cell_score = 100,
    formation_assist_score = -35,
    shield_intercept_score = -30,
    spear_cavalry_score = -20,
    cavalry_exposed_score = -25,
    shield_intercept_max_detour = 1,
    cavalry_exposed_max_detour = 2,
    changshe_slot2_side_step_ms = 800,
    changshe_slot3_side_step_ms = 1000,
    overtime_start_ms = 35000,
    overtime_output_step_bp_per_sec = 750,
    overtime_output_cap_bp = 7500,
    overtime_support_drop_step_bp_per_sec = 500,
    overtime_support_drop_cap_bp = 5000,
    round_watchdog_ms = 45000,
    global_watchdog_ms = 360000,
    retreat_hold_ms = 600,
    retreat_troop_loss_bp = 2000,
    retreat_zero_troop_hero_loss_bp = 2000,
    bot_retreat_check_ms = 500,
    bot_retreat_after_ms = 10000,
    bot_retreat_threshold_bp = 7500,
    bot_retreat_samples = 2,
    bot_lethal_guard_ms = 3000,
    tower_damage = 8,
    tower_windup_ms = 800,
    tower_interval_ms = 3000,
    tower_zone_rows = 4,
    siege_base_bp = 2500,
    siege_power_bp = 2500,
    siege_beat_count = 3,
    siege_beat_interval_ms = 2000,
    siege_camp_damage_cap = 500,
    hero_full_loss_score_fp = 10000,
    soldier_loss_score_fp = 40,
    anim_attack_duration_fallback_ms = 800,
    anim_attack_hit_fallback_bp = 5000,
    hero_projectile_speed_milli = 6000,
    squad_visual_units_per_model = 20,
    squad_visual_max_models = 5,
    troop_visual_max_lead_ms = 900,
}

local EXPECTED_HEROES = {
    { 1, 920001, "shu", 3, 260, 34, 1200, 2, 1001 },
    { 2, 920003, "wei", 1, 360, 22, 1250, 1, 1002 },
    { 3, 920004, "shu", 3, 320, 20, 1300, 2, 1003 },
    { 4, 920005, "shu", 4, 300, 31, 950, 1, 1004 },
    { 5, 920006, "shu", 2, 350, 25, 1100, 1, 1005 },
    { 6, 920007, "shu", 2, 290, 31, 950, 1, 1006 },
    { 7, 920002, "wei", 2, 340, 27, 1100, 1, 1007 },
    { 8, 920008, "wei", 1, 370, 24, 1150, 1, 1008 },
    { 9, 920009, "wei", 4, 300, 30, 1000, 1, 1009 },
    { 10, 920010, "wei", 3, 270, 33, 1250, 2, 1010 },
    { 11, 920011, "wu", 1, 330, 24, 1250, 1, 1011 },
    { 12, 920012, "wu", 3, 280, 32, 1200, 2, 1012 },
    { 13, 920013, "wu", 4, 310, 30, 950, 1, 1013 },
    { 14, 920014, "wu", 2, 300, 30, 1000, 1, 1014 },
    { 15, 920015, "wu", 3, 310, 21, 1300, 2, 1015 },
}

local EXPECTED_TROOPS = {
    { 1, 910301, 1, 800, 16, 1250, 1100, 1, 3, 1500, 10000 },
    { 2, 910303, 2, 700, 18, 1050, 1250, 1, 4, 1500, 10000 },
    { 3, 910302, 3, 620, 20, 1200, 1150, 2, 2, 1500, 6500 },
    { 4, 910304, 4, 680, 21, 950, 1400, 1, 1, 1500, 10000 },
}

local EXPECTED_FORTIFICATIONS = {
    camp = { 1, 930001, 1, 1000, 1, 14, true, true, 40000, { 2, 3, 4 } },
    barricade = { 2, 930002, 3, 200, 2, 13, false, true, 8000, { 2, 3, 4 } },
    tower_left = { 3, 930003, 1, 150, 1, 14, false, false, 6000, { 1 } },
    tower_right = { 4, 930004, 1, 150, 1, 14, false, false, 6000, { 5 } },
}

local EXPECTED_INNATE_SIGNATURES = {
    [1001] = "1001;1;卧龙筹策;strategy,damage;3000;8000;current_enemy;normal_damage,current_enemy,60,0,0,0,1,0,0,none,0;normal_damage,nearest_other_enemy,30,0,0,0,1,0,0,none,0;skill_zhu_ge_liang",
    [1002] = "1002;2;魏武号令;shield,support;2000;10000;any_active_ally;troop_shield,all_active_allies,40,0,0,5000,1,0,0,none,0;none,none,0,0,0,0,0,0,0,none,0;skill_cao_cao",
    [1003] = "1003;3;仁德济军;healing,support;3000;9000;lowest_injured_ally;hero_heal,lowest_hp_ally,0,1200,40,0,1,0,0,none,0;none,none,0,0,0,0,0,0,0,none,0;skill_liu_bei",
    [1004] = "1004;4;武圣横扫;damage,burst;3000;8000;current_enemy;normal_damage,current_enemy,75,0,0,0,1,0,0,none,0;normal_damage,adjacent_other_enemy,35,0,0,0,1,0,1,none,0;skill_guan_yu",
    [1005] = "1005;5;当阳怒吼;damage,control;3000;9000;current_enemy;normal_damage,current_enemy,55,0,0,0,1,0,0,none,0;normal_output_bp,current_enemy,0,-1500,0,4000,1,0,0,none,0;skill_zhang_fei",
    [1006] = "1006;6;龙胆突袭;damage,direct_damage;3000;8000;current_enemy;normal_damage,current_enemy,45,0,0,0,1,0,0,none,0;direct_hero_damage,current_enemy,0,800,24,0,1,0,0,none,0;skill_zhao_yun",
    [1007] = "1007;7;刚烈折锋;damage,shield;3000;9000;current_enemy;normal_damage,current_enemy,55,0,0,0,1,0,0,none,0;hero_shield,self,35,0,0,4000,1,0,0,none,0;skill_xiahou_dun",
    [1008] = "1008;8;古之恶来;shield,control;2000;10000;self;hero_shield,self,60,0,0,5000,1,0,0,none,0;target_score_delta,self,-300,0,0,3000,1,0,2,none,0;skill_dian_wei",
    [1009] = "1009;9;威震逍遥;damage,control;3000;8000;current_enemy;normal_damage,current_enemy,65,0,0,0,1,0,0,none,0;move_speed_bp,current_enemy,0,-2000,0,3000,1,0,0,none,0;skill_zhang_liao",
    [1010] = "1010;10;鹰视狼顾;strategy,direct_damage;3000;9000;current_enemy;normal_damage,current_enemy,40,0,0,0,1,0,0,none,0;direct_hero_damage,current_enemy,0,600,20,0,1,0,0,none,0;skill_si_ma_yi",
    [1011] = "1011;11;坐断东南;support,troop_buff;2000;10000;self;troop_output_bp,all_active_allies,0,1200,0,5000,1,0,0,none,0;none,none,0,0,0,0,0,0,0,none,0;skill_sun_quan",
    [1012] = "1012;12;赤壁业火;strategy,damage_over_time;3000;9000;current_enemy;normal_damage,current_enemy,30,0,0,0,1,0,0,none,0;normal_damage_over_time,current_enemy,15,0,0,3000,3,1000,0,none,0;skill_zhou_yu",
    [1013] = "1013;13;霸王破阵;damage,troop_buff;2000;8000;current_enemy;normal_damage,current_enemy,60,0,0,0,1,0,0,none,0;troop_output_bp,self,0,1500,0,4000,1,0,0,none,0;skill_sun_ce",
    [1014] = "1014;14;锦帆奇袭;damage,finisher;3000;8000;current_enemy;normal_damage,current_enemy,55,0,0,0,1,0,0,none,0;normal_damage,current_enemy,25,0,0,0,1,0,0,target_troops_lte,50;skill_gan_ning",
    [1015] = "1015;15;流离清波;healing,support;3000;9000;lowest_injured_ally;hero_heal,lowest_hp_ally,0,1000,35,0,1,0,0,none,0;hero_heal,second_lowest_hp_ally,0,600,20,0,1,0,0,none,0;skill_da_qiao",
}

local EXPECTED_PASSIVE_SIGNATURES = {
    [101] = "101;玄甲护身;any;-;true;false;defense;shield,survival;tank,front,survival;shield;-;true;round_start,hero_shield,0,1000,6000,1,none,-;none,none,0,0,0,0,none,-",
    [102] = "102;固阵不移;any;-;true;false;defense;troop_defense,front;shield,spear,front;tank;fragile;true;before_normal_damage,troop_damage_taken_bp,0,-1000,0,0,troops_gte,40;none,none,0,0,0,0,none,-",
    [103] = "103;锐卒精兵;any;-;true;false;offense;troop_output,same_troop;output,same_troop;front;healing;true;before_normal_attack,troop_output_bp,0,1200,0,0,none,-;none,none,0,0,0,0,none,-",
    [104] = "104;先登破阵;melee;-;false;false;offense;melee,burst;melee,front,burst;output;ranged;false;first_contact,troop_output_bp,0,2000,5000,1,none,-;none,none,0,0,0,0,none,-",
    [105] = "105;长驱直入;troop_type;ttCavalry;false;true;offense;cavalry,burst;cavalry,burst,melee;output;tank;false;passive,move_speed_bp,0,1200,0,0,none,-;first_normal_attack,normal_damage,35,0,0,1,none,-",
    [106] = "106;坚枪拒骑;troop_type;ttSpear;false;true;offense;spear,counter;spear,front;counter;cavalry;false;before_normal_attack,counter_bonus_bp,0,1000,0,0,target_troop_type,ttCavalry;none,none,0,0,0,0,none,-",
    [107] = "107;鹰眼;troop_type;ttBow;false;true;offense;bow,ranged,output;bow,ranged,output;skill;melee;false;before_normal_attack,hero_output_bp,0,1500,0,3,none,-;none,none,0,0,0,0,none,-",
    [108] = "108;强弓劲弩;troop_type;ttBow;false;true;offense;bow,ranged,troop_output;bow,ranged,output;same_troop;melee;false;before_normal_attack,troop_output_bp,0,1500,0,0,not_melee_engaged,-;none,none,0,0,0,0,none,-",
    [109] = "109;不屈孤军;any;-;true;false;defense;lone,survival;survival,front,tank;burst;troop_output;true;before_hero_damage,hero_damage_taken_bp,0,-1500,0,0,troops_eq,0;none,none,0,0,0,0,none,-",
    [110] = "110;绝境奋战;any;-;true;false;offense,utility;lone,burst;lone,burst,output;front;healing;true;troops_first_zero,hero_output_bp,0,4000,5000,1,scale_opening_troops,100;troops_first_zero,hero_damage_taken_bp,0,2000,5000,1,scale_opening_troops,100",
    [111] = "111;救主;any;-;true;false;defense;low_hp,shield;survival,low_hp,tank;front;output;true;hero_hp_first_below,hero_shield,0,1500,5000,1,hero_hp_pct_lte,3000;none,none,0,0,0,0,none,-",
    [112] = "112;蓄锐;any;-;true;false;utility;skill,burst;skill,burst;strategy;normal_attack;true;skill_cooldown_calc,cooldown_delta_ms,-2000,0,0,1,first_skill_of_round,-;none,none,0,0,0,0,none,-",
    [113] = "113;连策;any;-;true;false;offense,utility;skill,strategy;strategy,skill,output;support;normal_attack;true;skill_effect_calc,skill_effect_bp,0,1200,0,0,none,-;skill_cooldown_calc,cooldown_delta_ms,1000,0,0,0,none,-",
    [114] = "114;仁心;tag;healing;false;false;utility;healing,support;healing,support,skill;ranged;output;false;heal_calc,outgoing_hero_heal_bp,0,1800,0,0,none,-;incoming_heal_calc,incoming_hero_heal_bp,0,1000,0,0,none,-",
    [115] = "115;合阵;any;-;true;false;utility;same_troop,formation;same_troop,formation,troop_output;front;lone;false;same_troop_snapshot,synergy_bonus_bp,0,500,0,0,other_same_troop,-;none,none,0,0,0,0,none,-",
    [116] = "116;破军;tag;output;false;false;offense;output,finisher;output,burst,direct_damage;melee;healing;false;before_normal_attack,hero_output_bp,0,2000,0,0,target_troops_eq,0;none,none,0,0,0,0,none,-",
}

local EXPECTED_FORMATION_SIGNATURES = {
    [1] = "1;锋矢;11,3|12,2|12,4;4,3|3,2|3,4;1;1,2,3;侧翼优先协同槽1的合法目标",
    [2] = "2;雁行;11,2|11,4|12,3;4,2|4,4|3,3;0;1,2,3;双前排分担，后位保持遮蔽",
    [3] = "3;长蛇;11,3|12,3|12,2;4,3|3,3|3,2;1;1,2,3;中列推进，槽2与槽3延迟侧移",
}

local function list_text(values)
    local result = {}
    for i = 1, #values do
        result[i] = tostring(values[i])
    end
    return table.concat(result, ",")
end

local function skill_effect_text(effect)
    return table.concat({
        tostring(effect.type),
        tostring(effect.target),
        tostring(effect.value),
        tostring(effect.value_bp),
        tostring(effect.cap),
        tostring(effect.duration_ms),
        tostring(effect.tick_count),
        tostring(effect.interval_ms),
        tostring(effect.radius),
        tostring(effect.condition),
        tostring(effect.condition_value),
    }, ",")
end

local function innate_signature(skill)
    return table.concat({
        tostring(skill.id),
        tostring(skill.hero_id),
        tostring(skill.name),
        list_text(skill.tags),
        tostring(skill.first_cast_ms),
        tostring(skill.cooldown_ms),
        tostring(skill.ready_target),
        skill_effect_text(skill.effect1),
        skill_effect_text(skill.effect2),
        tostring(skill.vfx_key),
    }, ";")
end

local function passive_effect_text(effect)
    return table.concat({
        tostring(effect.trigger),
        tostring(effect.type),
        tostring(effect.value),
        tostring(effect.value_bp),
        tostring(effect.duration_ms),
        tostring(effect.limit),
        tostring(effect.condition),
        tostring(effect.condition_value),
    }, ",")
end

local function passive_signature(passive)
    return table.concat({
        tostring(passive.id),
        tostring(passive.name),
        tostring(passive.eligibility_type),
        tostring(passive.eligibility_value),
        tostring(passive.universal),
        tostring(passive.hard_qualification),
        list_text(passive.categories),
        list_text(passive.tags),
        list_text(passive.primary_tags),
        list_text(passive.secondary_tags),
        list_text(passive.anti_tags),
        tostring(passive.fallback),
        passive_effect_text(passive.effect1),
        passive_effect_text(passive.effect2),
    }, ";")
end

local function formation_slots_text(slots)
    local result = {}
    for i = 1, #slots do
        result[i] = tostring(slots[i].row) .. "," .. tostring(slots[i].col)
    end
    return table.concat(result, "|")
end

local function formation_signature(formation)
    return table.concat({
        tostring(formation.id),
        tostring(formation.name),
        formation_slots_text(formation.own_slots),
        formation_slots_text(formation.enemy_slots),
        tostring(formation.assist_slot),
        list_text(formation.reservation_order),
        tostring(formation.ai_hint),
    }, ";")
end

local function reset()
    Match_SelfTestState.tests = 0
    Match_SelfTestState.failures = {}
    Match_SelfTestState.trace_hash = ""
end

local function fail(name, detail)
    Match_SelfTestState.failures[#Match_SelfTestState.failures + 1] =
        tostring(name) .. ": " .. tostring(detail)
end

local function expect_equal(name, actual, expected)
    Match_SelfTestState.tests = Match_SelfTestState.tests + 1
    if actual ~= expected then
        fail(name, "expected=" .. tostring(expected) .. " actual=" .. tostring(actual))
    end
end

local function expect_ints(name, actual, expected)
    expect_equal(name .. ".count", #actual, #expected)
    for i = 1, #expected do
        expect_equal(name .. "." .. tostring(i), actual[i], expected[i])
    end
end

local function expect_contains(name, actual, expected)
    Match_SelfTestState.tests = Match_SelfTestState.tests + 1
    if type(actual) ~= "string"
            or string.find(actual, expected, 1, true) == nil then
        fail(name, "missing=" .. tostring(expected))
    end
end

local function expect_error(name, ok, actual_error, expected_error)
    expect_equal(name .. ".ok", ok, false)
    expect_equal(name .. ".error", actual_error, expected_error)
end

local function run_config_tests()
    if Match_ConfigLoad == nil or Match_ConfigValidate == nil then
        return
    end

    Match_ConfigReset()
    local config, load_error = Match_ConfigLoad()
    expect_equal("config.load_error", load_error, nil)
    expect_equal("config.loaded", config ~= nil, true)
    if config == nil then
        return
    end

    local valid, validate_error = Match_ConfigValidate(config)
    expect_equal("config.validate", valid, true)
    expect_equal("config.validate_error", validate_error, nil)
    expect_equal("config.rule_count", #config.rule_order, 81)
    expect_equal("config.hero_count", #config.heroes, 15)
    expect_equal("config.innate_count", #config.innate_skills, 15)
    expect_equal("config.passive_count", #config.passives, 16)
    expect_equal("config.formation_count", #config.formations, 3)
    expect_equal("config.bot_policy_count", #config.bot_policies, 1)
    expect_equal("config.troop_count", #config.troops, 4)
    expect_equal("config.fortification_count", #config.fortifications, 4)
    expect_equal("config.squad_visual_count", #config.squad_visual, 15)
    expect_equal("config.mode.id", config.mode.id, 1)
    expect_equal("config.level.id", config.level.id, 1)
    expect_equal("config.level.mode", config.level.gameplay_mode_id, 1)
    expect_equal("config.level.grid", config.level.grid_id, 3)

    for index = 1, #config.rule_order do
        local key = config.rule_order[index]
        expect_equal(
            "config.rule." .. key,
            config.rules[key],
            EXPECTED_RULES[key])
    end
    expect_equal(
        "config.normal_weight_sum",
        config.rules.normal_troop_share_bp
            + config.rules.normal_hero_share_bp,
        10000)
    expect_equal(
        "config.effective_power_weight_sum",
        config.rules.effective_power_troop_bp
            + config.rules.effective_power_hero_bp,
        10000)

    for visual_count = 1, 5 do
        local rows = config.squad_visual_by_count[visual_count]
        expect_equal(
            "config.squad_visual.group_count."
                .. tostring(visual_count),
            #rows,
            visual_count)
        for slot_index = 1, visual_count do
            local item = rows[slot_index]
            expect_equal(
                "config.squad_visual.slot_index."
                    .. tostring(visual_count)
                    .. ":" .. tostring(slot_index),
                item.slot_index,
                slot_index)
            expect_equal(
                "config.squad_visual.behind_hero."
                    .. tostring(visual_count)
                    .. ":" .. tostring(slot_index),
                item.forward_offset_milli < 0,
                true)
        end
    end
    for i = 1, #config.heroes do
        local npc_id = config.heroes[i].npc_id
        local timing = config.attack_timing_by_npc[npc_id]
        expect_equal(
            "config.hero_attack_timing." .. tostring(npc_id),
            timing ~= nil
                and timing.attack.duration_ms > 0,
            true)
        expect_equal(
            "config.hero_attack_hit_ratio." .. tostring(npc_id),
            timing ~= nil
                and timing.attack_left.hit_ratio_bp > 0
                and timing.attack_left.hit_ratio_bp < 10000,
            true)
    end

    for i = 1, #EXPECTED_HEROES do
        local actual = config.heroes[i]
        local expected = EXPECTED_HEROES[i]
        expect_equal("config.hero." .. i .. ".id", actual.id, expected[1])
        expect_equal("config.hero." .. i .. ".npc_id", actual.npc_id, expected[2])
        expect_equal("config.hero." .. i .. ".faction", actual.faction, expected[3])
        expect_equal("config.hero." .. i .. ".troop_type", actual.troop_type, expected[4])
        expect_equal("config.hero." .. i .. ".max_hp", actual.max_hp, expected[5])
        expect_equal("config.hero." .. i .. ".hero_dps", actual.hero_dps, expected[6])
        expect_equal(
            "config.hero." .. i .. ".attack_interval_ms",
            actual.attack_interval_ms,
            expected[7])
        expect_equal(
            "config.hero." .. i .. ".attack_range",
            actual.attack_range,
            expected[8])
        expect_equal(
            "config.hero." .. i .. ".innate_skill_id",
            actual.innate_skill_id,
            expected[9])
        expect_equal(
            "config.hero." .. i .. ".tags_nonempty",
            #actual.tags > 0,
            true)
    end

    for i = 1, #config.innate_skills do
        local actual = config.innate_skills[i]
        expect_equal(
            "config.innate." .. tostring(actual.id),
            innate_signature(actual),
            EXPECTED_INNATE_SIGNATURES[actual.id])
    end

    for i = 1, #config.passives do
        local actual = config.passives[i]
        expect_equal(
            "config.passive." .. tostring(actual.id),
            passive_signature(actual),
            EXPECTED_PASSIVE_SIGNATURES[actual.id])
    end

    for i = 1, #config.formations do
        local actual = config.formations[i]
        expect_equal(
            "config.formation." .. tostring(actual.id),
            formation_signature(actual),
            EXPECTED_FORMATION_SIGNATURES[actual.id])
    end

    for i = 1, #EXPECTED_TROOPS do
        local actual = config.troops[i]
        local expected = EXPECTED_TROOPS[i]
        local prefix = "config.troop." .. tostring(i)
        expect_equal(prefix .. ".id", actual.id, expected[1])
        expect_equal(prefix .. ".npc_id", actual.npc_id, expected[2])
        expect_equal(prefix .. ".troop_type", actual.troop_type, expected[3])
        expect_equal(prefix .. ".full_capacity_hp", actual.full_capacity_hp, expected[4])
        expect_equal(prefix .. ".troop_dps_full", actual.troop_dps_full, expected[5])
        expect_equal(prefix .. ".attack_interval_ms", actual.attack_interval_ms, expected[6])
        expect_equal(prefix .. ".move_speed_milli", actual.move_speed_milli, expected[7])
        expect_equal(prefix .. ".attack_range", actual.attack_range, expected[8])
        expect_equal(prefix .. ".counters_type", actual.counters_type, expected[9])
        expect_equal(prefix .. ".counter_bonus_bp", actual.counter_bonus_bp, expected[10])
        expect_equal(
            prefix .. ".bow_melee_output_bp",
            actual.bow_melee_output_bp,
            expected[11])
    end

    local fort_order = { "camp", "barricade", "tower_left", "tower_right" }
    for i = 1, #fort_order do
        local kind = fort_order[i]
        local actual = config.fort_by_kind[kind]
        local expected = EXPECTED_FORTIFICATIONS[kind]
        local prefix = "config.fortification." .. kind
        expect_equal(prefix .. ".id", actual.id, expected[1])
        expect_equal(prefix .. ".npc_id", actual.npc_id, expected[2])
        expect_equal(prefix .. ".instance_count", actual.instance_count, expected[3])
        expect_equal(prefix .. ".max_hp", actual.max_hp, expected[4])
        expect_equal(prefix .. ".enemy_row", actual.enemy_row, expected[5])
        expect_equal(prefix .. ".own_row", actual.own_row, expected[6])
        expect_equal(prefix .. ".shared_hp", actual.shared_hp, expected[7])
        expect_equal(prefix .. ".blocks_column", actual.blocks_column, expected[8])
        expect_equal(prefix .. ".full_loss_score_fp", actual.full_loss_score_fp, expected[9])
        expect_ints(prefix .. ".cols", actual.cols, expected[10])
    end

    local bot = config.bot_policy
    expect_equal("config.bot.id", bot.id, 1)
    expect_equal("config.bot.max_replacements", bot.max_replacements, 2)
    expect_equal("config.bot.default_formation", bot.default_formation_id, 1)
    expect_equal("config.bot.hp_weight", bot.hp_score_weight, 30)
    expect_equal("config.bot.output_weight", bot.output_score_weight, 25)
    expect_equal("config.bot.role_weight", bot.role_score_weight, 15)
    expect_equal("config.bot.troop_weight", bot.troop_score_weight, 15)
    expect_equal("config.bot.passive_weight", bot.passive_score_weight, 10)
    expect_equal("config.bot.same_troop_weight", bot.same_troop_score_weight, 5)
    expect_equal("config.bot.retreat_check_ms", bot.retreat_check_ms, 500)
    expect_equal("config.bot.retreat_after_ms", bot.retreat_after_ms, 10000)
    expect_equal("config.bot.retreat_threshold_bp", bot.retreat_threshold_bp, 7500)
    expect_equal("config.bot.retreat_samples", bot.retreat_required_samples, 2)
    expect_equal("config.bot.lethal_guard_ms", bot.lethal_guard_ms, 3000)
    expect_equal("config.bot.stable_tiebreak", bot.stable_tiebreak, "hero_id")

    expect_equal("config.grid.id", config.grid.id, 3)
    expect_equal("config.grid.rows", config.grid.rows, 14)
    expect_equal("config.grid.cols", config.grid.cols, 5)

    local layout = Resource_LoadText
        and Resource_LoadText("ui/scene3d/battlefield.xml") or nil
    expect_equal("config.layout.exists", layout ~= nil, true)
    if layout ~= nil then
        expect_contains("config.layout.shape", layout, 'rows="14" cols="5"')
        expect_contains(
            "config.layout.enemy_band",
            layout,
            '<Band rowFrom="1" rowTo="4" zone="enemy"')
        expect_contains(
            "config.layout.public_band",
            layout,
            '<Band rowFrom="5" rowTo="10" zone="public"')
        expect_contains(
            "config.layout.own_band",
            layout,
            '<Band rowFrom="11" rowTo="14" zone="own"')
    end
end

local function setup_full_hero_pool()
    local result = {}
    for hero_id = 1, 15 do
        result[#result + 1] = hero_id
    end
    return result
end

local function setup_list_copy(values)
    local result = {}
    for index = 1, #(values or {}) do
        result[index] = values[index]
    end
    return result
end

local function setup_list_unique(values)
    local seen = {}
    for index = 1, #values do
        local value = values[index]
        if seen[value] then
            return false
        end
        seen[value] = true
    end
    return true
end

local function setup_first_missing(pool, roster, excluded)
    local blocked = {}
    for index = 1, #roster do
        blocked[roster[index]] = true
    end
    for value in pairs(excluded or {}) do
        blocked[value] = true
    end
    for index = 1, #pool do
        if not blocked[pool[index]] then
            return pool[index]
        end
    end
    return nil
end

local function setup_copy_assignments(assignments)
    local result = {}
    for hero_id, passive_id in pairs(assignments or {}) do
        result[hero_id] = passive_id
    end
    return result
end

local function run_setup_tests()
    local setup_api = {
        "Match_SeedFromProfile",
        "Match_RngCreate",
        "Match_RngNextInt",
        "Match_RngSample",
        "Match_SetupDrawRosters",
        "Match_SetupReplaceHero",
        "Match_SetupConfirmRoster",
        "Match_SetupBuildPassiveCandidates",
        "Match_SetupAssignPassive",
        "Match_SetupAutoAssignPassives",
        "Match_SetupConfirmPassives",
        "Match_IsPassiveEligible",
        "Match_GetPassiveScore",
        "Match_ValidatePassiveCandidateIds",
    }
    local ready = true
    for index = 1, #setup_api do
        if _G[setup_api[index]] == nil then
            ready = false
        end
    end
    expect_equal("setup.api_ready", ready, true)
    if not ready then
        return
    end

    local seed_a = Match_SeedFromProfile("profile-A", 7)
    local seed_a_repeat = Match_SeedFromProfile("profile-A", 7)
    local seed_b = Match_SeedFromProfile("profile-A", 8)
    expect_equal("setup.seed.same", seed_a_repeat, seed_a)
    expect_equal("setup.seed.sequence_changes", seed_b ~= seed_a, true)

    local rng_a = Match_RngCreate(seed_a)
    local rng_b = Match_RngCreate(seed_a)
    local rng_c = Match_RngCreate(seed_b)
    local seq_a = {}
    local seq_b = {}
    local seq_c = {}
    for index = 1, 12 do
        seq_a[index] = Match_RngNextInt(rng_a, 1, 1000000)
        seq_b[index] = Match_RngNextInt(rng_b, 1, 1000000)
        seq_c[index] = Match_RngNextInt(rng_c, 1, 1000000)
    end
    expect_equal(
        "setup.rng.same",
        Match_CanonicalSerialize(seq_b),
        Match_CanonicalSerialize(seq_a))
    expect_equal(
        "setup.rng.different",
        Match_CanonicalSerialize(seq_c) ~= Match_CanonicalSerialize(seq_a),
        true)
    local sample = Match_RngSample(
        Match_RngCreate(seed_a), setup_full_hero_pool(), 6)
    expect_equal("setup.sample.count", #sample, 6)
    expect_equal("setup.sample.unique", setup_list_unique(sample), true)

    local pool = setup_full_hero_pool()
    local first, first_error = Match_Create(seed_a, pool)
    local second, second_error = Match_Create(seed_a, pool)
    expect_equal("setup.create.first_error", first_error, nil)
    expect_equal("setup.create.second_error", second_error, nil)
    expect_equal("setup.create.phase", first and first.phase, "setup_roster")
    expect_equal("setup.create.no_sides", first and first.sides.own, nil)
    expect_equal(
        "setup.create.pool_size",
        first and #first.setup.own_unlocked_hero_ids,
        15)
    if first == nil or second == nil then
        return
    end

    local draw_ok, draw_payload = Match_SetupDrawRosters(first)
    local draw_second_ok = Match_SetupDrawRosters(second)
    expect_equal("setup.draw.ok", draw_ok, true)
    expect_equal("setup.draw.payload", type(draw_payload), "table")
    expect_equal("setup.draw.second_ok", draw_second_ok, true)
    expect_equal("setup.draw.own_count", #first.setup.rosters.own, 6)
    expect_equal("setup.draw.enemy_count", #first.setup.rosters.enemy, 6)
    expect_equal(
        "setup.draw.own_unique",
        setup_list_unique(first.setup.rosters.own),
        true)
    expect_equal(
        "setup.draw.enemy_unique",
        setup_list_unique(first.setup.rosters.enemy),
        true)
    expect_equal(
        "setup.draw.deterministic",
        Match_CanonicalSerialize(second.setup.rosters),
        Match_CanonicalSerialize(first.setup.rosters))

    local duplicate_ok, duplicate_error =
        Match_SetupDrawRosters(first)
    expect_error(
        "setup.draw.once",
        duplicate_ok,
        duplicate_error,
        "rosters_already_drawn")

    local initial_roster = Match_DeepCopy(first.setup.rosters.own)
    local incoming_one = setup_first_missing(pool, initial_roster)
    local before_invalid = Match_CanonicalSerialize(
        Match_GetSnapshot(first))
    local invalid_ok, invalid_error = Match_SetupReplaceHero(
        first, 0, incoming_one)
    expect_error(
        "setup.replace.invalid_slot",
        invalid_ok,
        invalid_error,
        "replacement_slot_invalid")
    expect_equal(
        "setup.replace.invalid_atomic",
        Match_CanonicalSerialize(Match_GetSnapshot(first)),
        before_invalid)

    local replace_ok, replace_payload = Match_SetupReplaceHero(
        first, 1, incoming_one)
    expect_equal("setup.replace.first_ok", replace_ok, true)
    expect_equal("setup.replace.first_payload", type(replace_payload), "table")
    expect_equal("setup.replace.first_count", first.setup.replacements_used, 1)
    expect_equal("setup.replace.first_slot", first.setup.rosters.own[1], incoming_one)
    expect_equal("setup.replace.first_locked", first.setup.locked_slots[1], true)

    local locked_ok, locked_error = Match_SetupReplaceHero(
        first, 1, setup_first_missing(pool, first.setup.rosters.own))
    expect_error(
        "setup.replace.locked_slot",
        locked_ok,
        locked_error,
        "replacement_slot_locked")

    local outgoing_one = initial_roster[1]
    local outgoing_ok, outgoing_error = Match_SetupReplaceHero(
        first, 2, outgoing_one)
    expect_error(
        "setup.replace.outgoing_locked",
        outgoing_ok,
        outgoing_error,
        "replacement_hero_locked")

    local incoming_two = setup_first_missing(
        pool,
        first.setup.rosters.own,
        { [outgoing_one] = true })
    local replace_two_ok = Match_SetupReplaceHero(
        first, 2, incoming_two)
    expect_equal("setup.replace.second_ok", replace_two_ok, true)
    expect_equal("setup.replace.second_count", first.setup.replacements_used, 2)
    expect_equal("setup.replace.second_phase", first.phase, "setup_passive")
    expect_equal("setup.replace.sides_own", #first.sides.own.heroes, 6)
    expect_equal("setup.replace.sides_enemy", #first.sides.enemy.heroes, 6)

    local third_ok, third_error = Match_SetupReplaceHero(
        first, 3, setup_first_missing(pool, first.setup.rosters.own))
    expect_error(
        "setup.replace.limit",
        third_ok,
        third_error,
        "phase_not_setup_roster")

    local favorites_ok, favorites_payload =
        Match_SetupBuildPassiveCandidates(first, { 114, 116 })
    expect_equal("setup.passive.build_ok", favorites_ok, true)
    expect_equal("setup.passive.build_payload", type(favorites_payload), "table")
    local own_passive = first.setup.passive.own
    expect_equal("setup.passive.system_count", #own_passive.system_ids, 8)
    expect_equal("setup.passive.favorite_count", #own_passive.favorite_ids, 2)
    expect_equal("setup.passive.candidate_count", #own_passive.candidate_ids, 10)
    expect_equal(
        "setup.passive.candidate_unique",
        setup_list_unique(own_passive.candidate_ids),
        true)
    local pool_valid, pool_error = Match_ValidatePassiveCandidateIds(
        first,
        first.setup.rosters.own,
        own_passive.system_ids)
    expect_equal("setup.passive.pool_valid", pool_valid, true)
    expect_equal("setup.passive.pool_error", pool_error, nil)

    local too_many_ok, too_many_error =
        Match_SetupBuildPassiveCandidates(first, { 101, 102, 103 })
    expect_error(
        "setup.passive.favorite_limit",
        too_many_ok,
        too_many_error,
        "favorite_passive_limit")

    local manual_hero_id = first.setup.rosters.own[1]
    local manual_passive_id = nil
    for index = 1, #own_passive.candidate_ids do
        local passive_id = own_passive.candidate_ids[index]
        if Match_IsPassiveEligible(
                first.config.hero_by_id[manual_hero_id],
                first.config.passive_by_id[passive_id]) then
            manual_passive_id = passive_id
            break
        end
    end
    expect_equal("setup.passive.manual_found", manual_passive_id ~= nil, true)
    local manual_ok = Match_SetupAssignPassive(
        first, manual_hero_id, manual_passive_id)
    expect_equal("setup.passive.manual_ok", manual_ok, true)
    local manual_score = Match_GetPassiveScore(
        first, first.setup.rosters.own, manual_hero_id, manual_passive_id)
    expect_equal("setup.passive.score_integer", type(manual_score), "number")

    own_passive = first.setup.passive.own
    local before_auto = setup_copy_assignments(own_passive.assignments)
    local auto_ok, auto_payload = Match_SetupAutoAssignPassives(first)
    expect_equal("setup.passive.auto_ok", auto_ok, true)
    expect_equal("setup.passive.auto_payload", type(auto_payload), "table")
    own_passive = first.setup.passive.own
    expect_equal(
        "setup.passive.manual_preserved",
        own_passive.assignments[manual_hero_id],
        before_auto[manual_hero_id])
    local assignment_count = 0
    local assigned_ids = {}
    for _, passive_id in pairs(own_passive.assignments) do
        assignment_count = assignment_count + 1
        assigned_ids[#assigned_ids + 1] = passive_id
    end
    expect_equal("setup.passive.assignment_count", assignment_count, 6)
    expect_equal(
        "setup.passive.assignment_unique",
        setup_list_unique(assigned_ids),
        true)

    local confirm_ok, confirm_payload =
        Match_SetupConfirmPassives(first)
    expect_equal("setup.passive.confirm_ok", confirm_ok, true)
    expect_equal("setup.passive.confirm_payload", type(confirm_payload), "table")
    expect_equal("setup.passive.confirm_phase", first.phase, "scene_loading")
    for hero_index = 1, #first.sides.own.heroes do
        expect_equal(
            "setup.passive.hero_bound." .. hero_index,
            first.sides.own.heroes[hero_index].passive_id > 0,
            true)
    end

    local timeout_roster = Match_Create(seed_b, pool)
    local timeout_roster_ok = Match_AdvanceClock(
        timeout_roster, EXPECTED_RULES.roster_setup_ms)
    expect_equal("setup.timeout.roster_ok", timeout_roster_ok, true)
    expect_equal("setup.timeout.roster_phase", timeout_roster.phase, "setup_passive")
    expect_equal("setup.timeout.roster_count", #timeout_roster.sides.own.heroes, 6)
    local timeout_passive_ok = Match_AdvanceClock(
        timeout_roster, EXPECTED_RULES.passive_setup_ms)
    expect_equal("setup.timeout.passive_ok", timeout_passive_ok, true)
    expect_equal("setup.timeout.passive_phase", timeout_roster.phase, "scene_loading")
    expect_equal(
        "setup.timeout.global",
        timeout_roster.global_elapsed_ms,
        EXPECTED_RULES.roster_setup_ms + EXPECTED_RULES.passive_setup_ms)

    local fallback = Match_Create(
        Match_SeedFromProfile("fallback", 1), pool)
    Match_SetupDrawRosters(fallback)
    Match_SetupConfirmRoster(fallback)
    fallback.setup.passive_attempt_limit = 0
    local fallback_ok = Match_SetupBuildPassiveCandidates(
        fallback, { 101, 102 })
    expect_equal("setup.fallback.ok", fallback_ok, true)
    expect_equal(
        "setup.fallback.used",
        fallback.setup.passive.own.used_fallback,
        true)
    expect_equal(
        "setup.fallback.system_count",
        #fallback.setup.passive.own.system_ids,
        8)
    expect_equal(
        "setup.fallback.unique",
        setup_list_unique(
            fallback.setup.passive.own.candidate_ids),
        true)

    if MatchPlayer_DefaultProfile == nil
            or MatchPlayer_NormalizeProfile == nil
            or MatchSetup_CreateFromProfile == nil
            or MatchSetup_PublishPending == nil
            or MatchSetup_ConsumePending == nil then
        expect_equal("setup.profile.api_ready", false, true)
        return
    end
    local profile = MatchPlayer_DefaultProfile()
    profile.local_id = "selftest-profile"
    expect_equal(
        "setup.profile.hero_count",
        #profile.unlocked_hero_ids,
        15)
    expect_equal(
        "setup.profile.passive_count",
        #profile.unlocked_passive_ids,
        16)
    expect_equal("setup.profile.sequence", profile.match_sequence, 0)
    local normalized = MatchPlayer_NormalizeProfile({
        local_id = "",
        match_sequence = -1,
        unlocked_hero_ids = { 1 },
        unlocked_passive_ids = {},
        favorite_passive_ids = { 114, 114, 999 },
        settings = false,
    })
    expect_equal(
        "setup.profile.normalized_heroes",
        #normalized.unlocked_hero_ids,
        15)
    expect_equal(
        "setup.profile.normalized_passives",
        #normalized.unlocked_passive_ids,
        16)
    expect_equal(
        "setup.profile.normalized_favorites",
        #normalized.favorite_passive_ids,
        1)
    expect_equal(
        "setup.profile.normalized_settings",
        type(normalized.settings),
        "table")

    local persist_count = 0
    local persisted_sequence = 0
    local pending_match, pending_error =
        MatchSetup_CreateFromProfile(
            profile,
            function(saved)
                persist_count = persist_count + 1
                persisted_sequence =
                    saved.match_sequence
            end)
    expect_equal("setup.profile.create_error", pending_error, nil)
    expect_equal("setup.profile.persist_count", persist_count, 1)
    expect_equal("setup.profile.persisted_sequence", persisted_sequence, 1)
    expect_equal("setup.profile.sequence_after", profile.match_sequence, 1)
    expect_equal(
        "setup.profile.drawn",
        pending_match and pending_match.setup.rosters_drawn,
        true)
    if pending_match ~= nil then
        Match_SetupConfirmRoster(pending_match)
        Match_SetupBuildPassiveCandidates(
            pending_match, profile.favorite_passive_ids)
        Match_SetupConfirmPassives(pending_match)

        local saved_current = MatchSetup_State.current
        local saved_pending = MatchSetup_State.pending
        local saved_token = MatchSetup_State.next_token
        MatchSetup_State.current = pending_match
        MatchSetup_State.pending = nil
        local publish_ok, publish_payload =
            MatchSetup_PublishPending(pending_match)
        expect_equal("setup.pending.publish_ok", publish_ok, true)
        expect_equal(
            "setup.pending.token_monotonic",
            publish_payload.token,
            saved_token + 1)
        expect_equal(
            "setup.pending.same_match",
            MatchSetup_State.pending.match == pending_match,
            true)
        publish_payload.snapshot.global_elapsed_ms = -1
        expect_equal(
            "setup.pending.snapshot_copy",
            pending_match.global_elapsed_ms,
            0)
        local wrong_ok, wrong_error =
            MatchSetup_ConsumePending(
                publish_payload.token + 1)
        expect_error(
            "setup.pending.wrong_token",
            wrong_ok,
            wrong_error,
            "pending_token_invalid")
        local consume_ok, consumed =
            MatchSetup_ConsumePending(
                publish_payload.token)
        expect_equal("setup.pending.consume_ok", consume_ok, true)
        expect_equal(
            "setup.pending.consume_same_match",
            consumed.match == pending_match,
            true)
        local second_consume_ok, second_consume_error =
            MatchSetup_ConsumePending(
                publish_payload.token)
        expect_error(
            "setup.pending.consume_once",
            second_consume_ok,
            second_consume_error,
            "pending_missing")
        MatchSetup_State.current = saved_current
        MatchSetup_State.pending = saved_pending
        MatchSetup_State.next_token = math.max(
            MatchSetup_State.next_token,
            saved_token + 1)
    end
end

local function create_ready_fixture(
        seed, own_roster, enemy_roster)
    local match, create_error = Match_Create(
        seed, setup_full_hero_pool())
    if match == nil then
        return nil, create_error
    end
    match.setup.rosters = {
        own = setup_list_copy(own_roster),
        enemy = setup_list_copy(enemy_roster),
    }
    match.setup.rosters_drawn = true
    local confirm_ok, confirm_error =
        Match_SetupConfirmRoster(match)
    if not confirm_ok then
        return nil, confirm_error
    end
    match.phase = "scene_loading"
    match.phase_started_global_ms =
        match.global_elapsed_ms
    return match, nil
end

local function create_full_setup_fixture(seed)
    local match, create_error = Match_Create(
        seed, setup_full_hero_pool())
    if match == nil then
        return nil, create_error
    end
    local draw_ok, draw_error =
        Match_SetupDrawRosters(match)
    if not draw_ok then
        return nil, draw_error
    end
    local roster_ok, roster_error =
        Match_SetupConfirmRoster(match)
    if not roster_ok then
        return nil, roster_error
    end
    local build_ok, build_error =
        Match_SetupBuildPassiveCandidates(match, {})
    if not build_ok then
        return nil, build_error
    end
    local passive_ok, passive_error =
        Match_SetupConfirmPassives(match)
    if not passive_ok then
        return nil, passive_error
    end
    local begin_ok, begin_error =
        Match_BeginRound(match)
    if not begin_ok then
        return nil, begin_error
    end
    return match, nil
end

local function occupied_troop_counts(side)
    local result = {}
    for slot_index = 1, #side.slots do
        local slot = side.slots[slot_index]
        if slot.hero_id ~= 0 then
            result[#result + 1] = slot.troop_count
        end
    end
    table.sort(result)
    return result
end

local function position_key(slot)
    return tostring(slot.row) .. ":" .. tostring(slot.col)
end

local function create_navigation_fixture(
        seed, own_active, enemy_active)
    local match, create_error = create_ready_fixture(
        seed,
        { 1, 2, 3, 4, 5, 6 },
        { 7, 8, 9, 10, 11, 12 })
    if match == nil then
        return nil, create_error
    end
    local begin_ok, begin_error = Match_BeginRound(match)
    if not begin_ok then
        return nil, begin_error
    end
    for slot_index = 1, 3 do
        local own_ok, own_error = Match_AssignHero(
            match,
            "own",
            slot_index,
            own_active[slot_index],
            100)
        if not own_ok then
            return nil, own_error
        end
        local enemy_ok, enemy_error = Match_AssignHero(
            match,
            "enemy",
            slot_index,
            enemy_active[slot_index],
            100)
        if not enemy_ok then
            return nil, enemy_error
        end
    end
    local lock_ok, lock_error = Match_LockRound(match)
    if not lock_ok then
        return nil, lock_error
    end
    return match, nil
end

local function run_formation_navigation_tests()
    local names = {
        "Match_SetFormation",
        "Match_AdjustTroops",
        "Match_PrepareRound",
        "Match_NavigationStep",
        "Match_SelectTarget",
        "Match_IsInAttackRange",
        "Match_GetEntity",
    }
    local ready = Path_Find ~= nil
    for index = 1, #names do
        if _G[names[index]] == nil then
            ready = false
        end
    end
    expect_equal("navigation.api_ready", ready, true)
    if not ready then
        return
    end

    local path = Path_Find(
        14, 5, 11, 3, 4, 3,
        function() return false end)
    expect_equal("navigation.path.exists", type(path), "table")
    expect_equal("navigation.path.start_row", path[1].r, 11)
    expect_equal("navigation.path.start_col", path[1].c, 3)
    expect_equal("navigation.path.end_row", path[#path].r, 4)
    expect_equal("navigation.path.end_col", path[#path].c, 3)
    expect_equal("navigation.path.distance", #path - 1, 7)
    local blocked_path = Path_Find(
        3, 3, 2, 1, 2, 3,
        function(row, col)
            return col == 2
        end)
    expect_equal("navigation.path.blocked", blocked_path, nil)

    local match, create_error = create_full_setup_fixture(
        Match_SeedFromProfile("navigation", 1))
    expect_equal("navigation.create_error", create_error, nil)
    expect_equal("navigation.create_exists", match ~= nil, true)
    if match == nil then
        return
    end
    expect_equal("navigation.prep_phase", match.phase, "round_prep")
    expect_equal("navigation.prep_own_count", Match_CountActiveSlots(match.sides.own), 3)
    expect_equal("navigation.prep_enemy_count", Match_CountActiveSlots(match.sides.enemy), 3)
    expect_equal("navigation.prep_own_formation", match.sides.own.formation_id, 1)
    expect_equal("navigation.prep_enemy_formation", match.sides.enemy.formation_id, 1)
    local own_counts = occupied_troop_counts(match.sides.own)
    expect_equal("navigation.prep_troop_low", own_counts[1], 100)
    expect_equal("navigation.prep_troop_high", own_counts[#own_counts], 100)
    expect_equal("navigation.prep_reserve", match.sides.own.reserve_troops, 700)
    expect_equal("navigation.prep.slot1.row", match.sides.own.slots[1].row, 11)
    expect_equal("navigation.prep.slot1.col", match.sides.own.slots[1].col, 3)
    expect_equal("navigation.prep.enemy1.row", match.sides.enemy.slots[1].row, 4)
    expect_equal("navigation.prep.enemy1.col", match.sides.enemy.slots[1].col, 3)

    for formation_id = 1, 3 do
        local formation =
            match.config.formation_by_id[formation_id]
        local occupied = {}
        for slot_index = 1, 3 do
            local own_position =
                formation.own_slots[slot_index]
            local enemy_position =
                formation.enemy_slots[slot_index]
            expect_equal(
                "navigation.formation.mirror_row."
                    .. formation_id .. "." .. slot_index,
                own_position.row + enemy_position.row,
                match.config.grid.rows + 1)
            expect_equal(
                "navigation.formation.mirror_col."
                    .. formation_id .. "." .. slot_index,
                own_position.col,
                enemy_position.col)
            local own_key = tostring(own_position.row)
                .. ":" .. tostring(own_position.col)
            local enemy_key = tostring(enemy_position.row)
                .. ":" .. tostring(enemy_position.col)
            expect_equal(
                "navigation.formation.unique_own."
                    .. formation_id .. "." .. slot_index,
                occupied[own_key],
                nil)
            occupied[own_key] = true
            expect_equal(
                "navigation.formation.unique_enemy."
                    .. formation_id .. "." .. slot_index,
                occupied[enemy_key],
                nil)
            occupied[enemy_key] = true
        end
    end

    local formation_ok, formation_payload =
        Match_SetFormation(match, "own", 2)
    expect_equal("navigation.formation.ok", formation_ok, true)
    expect_equal("navigation.formation.payload", type(formation_payload), "table")
    expect_equal("navigation.formation.id", match.sides.own.formation_id, 2)
    expect_equal("navigation.formation.slot1.row", match.sides.own.slots[1].row, 11)
    expect_equal("navigation.formation.slot1.col", match.sides.own.slots[1].col, 2)
    expect_equal("navigation.formation.slot2.col", match.sides.own.slots[2].col, 4)
    expect_equal("navigation.formation.slot3.row", match.sides.own.slots[3].row, 12)

    local set_55_ok = Match_SetSlotTroops(match, "own", 1, 55)
    expect_equal("navigation.troops.set55", set_55_ok, true)
    local plus_ok, plus_payload =
        Match_AdjustTroops(match, "own", 1, "plus")
    expect_equal("navigation.troops.plus_ok", plus_ok, true)
    expect_equal("navigation.troops.plus_count", plus_payload.troop_count, 60)
    Match_SetSlotTroops(match, "own", 1, 55)
    local minus_ok, minus_payload =
        Match_AdjustTroops(match, "own", 1, "minus")
    expect_equal("navigation.troops.minus_ok", minus_ok, true)
    expect_equal("navigation.troops.minus_count", minus_payload.troop_count, 40)
    local max_ok, max_payload =
        Match_AdjustTroops(match, "own", 1, "max")
    expect_equal("navigation.troops.max_ok", max_ok, true)
    expect_equal("navigation.troops.max_count", max_payload.troop_count, 100)
    local all_ok, all_payload =
        Match_AdjustTroops(match, "own", 0, "all_max")
    expect_equal("navigation.troops.all_ok", all_ok, true)
    expect_equal("navigation.troops.all_payload", type(all_payload), "table")
    own_counts = occupied_troop_counts(match.sides.own)
    expect_equal(
        "navigation.troops.average_diff",
        own_counts[#own_counts] - own_counts[1] <= 1,
        true)

    local replace_slot = match.sides.own.slots[1]
    local prior_troops = replace_slot.troop_count
    local replacement_id = nil
    for hero_index = 1, #match.sides.own.heroes do
        local hero = match.sides.own.heroes[hero_index]
        if hero.active_slot == 0 then
            replacement_id = hero.hero_id
            break
        end
    end
    local replace_ok = Match_ReplaceHero(
        match, "own", 1, replacement_id)
    expect_equal("navigation.replace.ok", replace_ok, true)
    expect_equal(
        "navigation.replace.troops_kept",
        match.sides.own.slots[1].troop_count,
        prior_troops)
    local reserve_before_unassign =
        match.sides.own.reserve_troops
    local returned_troops =
        match.sides.own.slots[3].troop_count
    local unassign_ok = Match_UnassignHero(
        match, "own", 3)
    expect_equal("navigation.unassign.ok", unassign_ok, true)
    expect_equal(
        "navigation.unassign.reserve",
        match.sides.own.reserve_troops,
        reserve_before_unassign + returned_troops)
    local prepare_ok = Match_PrepareRound(match)
    expect_equal("navigation.reprepare.ok", prepare_ok, true)
    expect_equal(
        "navigation.reprepare.active",
        Match_CountActiveSlots(match.sides.own),
        3)

    local survivor_test = Match_DeepCopy(match)
    local survivor_slot1 =
        survivor_test.sides.own.slots[1].hero_id
    local survivor_slot3 =
        survivor_test.sides.own.slots[3].hero_id
    local fallen_id =
        survivor_test.sides.own.slots[2].hero_id
    local fallen =
        survivor_test.sides.own.hero_by_id[fallen_id]
    fallen.hp_fp = 0
    fallen.alive = false
    local survivor_prepare_ok =
        Match_PrepareRound(survivor_test)
    expect_equal(
        "navigation.survivor.prepare",
        survivor_prepare_ok,
        true)
    expect_equal(
        "navigation.survivor.slot1",
        survivor_test.sides.own.slots[1].hero_id,
        survivor_slot1)
    expect_equal(
        "navigation.survivor.slot3",
        survivor_test.sides.own.slots[3].hero_id,
        survivor_slot3)
    expect_equal(
        "navigation.survivor.replaced_dead",
        survivor_test.sides.own.slots[2].hero_id
            ~= fallen_id,
        true)

    for alive_count = 1, 2 do
        local limited = Match_DeepCopy(match)
        local alive_ids = {}
        for hero_index = 1, #limited.sides.own.heroes do
            local hero = limited.sides.own.heroes[hero_index]
            if #alive_ids < alive_count then
                alive_ids[#alive_ids + 1] = hero.hero_id
            else
                hero.alive = false
                hero.hp_fp = 0
            end
        end
        local limited_ok = Match_PrepareRound(limited)
        expect_equal(
            "navigation.limited.prepare." .. alive_count,
            limited_ok,
            true)
        expect_equal(
            "navigation.limited.active." .. alive_count,
            Match_CountActiveSlots(limited.sides.own),
            alive_count)
    end

    local lock_ok = Match_LockRound(match)
    expect_equal("navigation.lock.ok", lock_ok, true)
    expect_equal("navigation.lock.phase", match.phase, "round_combat")
    local before_step = Match_DeepCopy(match)
    local step_ok, step_payload =
        Match_NavigationStep(match)
    expect_equal("navigation.step.ok", step_ok, true)
    expect_equal("navigation.step.payload", type(step_payload), "table")
    local clone_ok = Match_NavigationStep(before_step)
    expect_equal("navigation.step.clone_ok", clone_ok, true)
    expect_equal(
        "navigation.step.deterministic",
        Match_CanonicalSerialize(Match_GetSnapshot(match)),
        Match_CanonicalSerialize(Match_GetSnapshot(before_step)))

    local own_positions = {}
    for slot_index = 1, 3 do
        local slot = match.sides.own.slots[slot_index]
        expect_equal(
            "navigation.target." .. slot_index,
            slot.target_entity_id > 0,
            true)
        expect_equal(
            "navigation.reservation_limit." .. slot_index,
            #slot.reservation <= 2,
            true)
        expect_equal(
            "navigation.position_unique." .. slot_index,
            own_positions[position_key(slot)],
            nil)
        own_positions[position_key(slot)] = true
        local target = Match_GetEntity(
            match, slot.target_entity_id)
        expect_equal(
            "navigation.target_exists." .. slot_index,
            target ~= nil,
            true)
        expect_equal(
            "navigation.range_boolean." .. slot_index,
            type(Match_IsInAttackRange(match, slot, target)),
            "boolean")
    end

    local bow_test = Match_DeepCopy(match)
    local bow_slot = nil
    for slot_index = 1, 3 do
        if bow_test.sides.own.slots[slot_index].troop_type == 3 then
            bow_slot = bow_test.sides.own.slots[slot_index]
            break
        end
    end
    if bow_slot ~= nil then
        local front = bow_test.sides.enemy.slots[1]
        local rear = bow_test.sides.enemy.slots[2]
        bow_slot.row = 8
        bow_slot.col = 3
        front.row = 7
        front.col = 3
        rear.row = 6
        rear.col = 3
        bow_slot.target_entity_id = 0
        bow_slot.target_refresh_elapsed_ms = 250
        local target_id = Match_SelectTarget(
            bow_test, "own", bow_slot.index)
        expect_equal(
            "navigation.bow.front_blocking",
            target_id,
            front.entity_id)
        local bow_row = bow_slot.row
        local bow_col = bow_slot.col
        Match_NavigationStep(bow_test)
        bow_slot = bow_test.sides.own.slots[bow_slot.index]
        expect_equal("navigation.bow.no_kite_row", bow_slot.row, bow_row)
        expect_equal("navigation.bow.no_kite_col", bow_slot.col, bow_col)
    end

    local rule_match, rule_error =
        create_navigation_fixture(
            41001,
            { 1, 2, 5 },
            { 9, 10, 8 })
    expect_equal("navigation.rules.create_error", rule_error, nil)
    expect_equal(
        "navigation.rules.create_exists",
        rule_match ~= nil,
        true)
    if rule_match ~= nil then
        local own = rule_match.sides.own.slots
        local enemy = rule_match.sides.enemy.slots
        own[1].row, own[1].col = 8, 3
        own[2].row, own[2].col = 10, 1
        own[3].row, own[3].col = 10, 5
        enemy[1].row, enemy[1].col = 6, 3
        enemy[2].row, enemy[2].col = 6, 5
        enemy[3].row, enemy[3].col = 5, 1
        for slot_index = 1, 3 do
            own[slot_index].target_entity_id = 0
            own[slot_index].target_refresh_elapsed_ms = 250
            own[slot_index].path = {
                {
                    r = own[slot_index].row,
                    c = own[slot_index].col,
                },
            }
            own[slot_index].path_index = 1
            own[slot_index].move_progress_fp = 0
        end
        local refresh_first_ok =
            Match_NavigationStep(rule_match)
        expect_equal(
            "navigation.refresh.first_ok",
            refresh_first_ok,
            true)
        local first_target = enemy[1].entity_id
        expect_equal(
            "navigation.refresh.first_target",
            rule_match.sides.own.slots[1]
                .target_entity_id,
            first_target)
        enemy = rule_match.sides.enemy.slots
        enemy[1].row, enemy[1].col = 4, 3
        enemy[2].row, enemy[2].col = 7, 3
        for tick = 1, 4 do
            local refresh_wait_ok =
                Match_NavigationStep(rule_match)
            expect_equal(
                "navigation.refresh.wait_ok." .. tick,
                refresh_wait_ok,
                true)
            expect_equal(
                "navigation.refresh.wait_target." .. tick,
                rule_match.sides.own.slots[1]
                    .target_entity_id,
                first_target)
        end
        local refresh_due_ok =
            Match_NavigationStep(rule_match)
        expect_equal(
            "navigation.refresh.due_ok",
            refresh_due_ok,
            true)
        expect_equal(
            "navigation.refresh.changed",
            rule_match.sides.own.slots[1]
                .target_entity_id,
            rule_match.sides.enemy.slots[2]
                .entity_id)
    end

    local reservation_match, reservation_error =
        create_navigation_fixture(
            41002,
            { 2, 1, 5 },
            { 9, 10, 8 })
    expect_equal(
        "navigation.conflict.create_error",
        reservation_error,
        nil)
    if reservation_match ~= nil then
        local own = reservation_match.sides.own.slots
        local enemy = reservation_match.sides.enemy.slots
        own[1].row, own[1].col = 9, 2
        own[2].row, own[2].col = 9, 4
        own[3].row, own[3].col = 11, 5
        enemy[1].row, enemy[1].col = 4, 1
        enemy[2].row, enemy[2].col = 4, 3
        enemy[3].row, enemy[3].col = 4, 5
        for slot_index = 1, 2 do
            own[slot_index].target_entity_id =
                enemy[slot_index].entity_id
            own[slot_index].target_refresh_elapsed_ms = 0
            own[slot_index].path = {
                { r = own[slot_index].row,
                    c = own[slot_index].col },
                { r = 9, c = 3 },
            }
            own[slot_index].path_index = 1
            own[slot_index].move_progress_fp = 1000000
        end
        local conflict_ok =
            Match_NavigationStep(reservation_match)
        expect_equal(
            "navigation.conflict.step",
            conflict_ok,
            true)
        expect_equal(
            "navigation.conflict.owner_row",
            reservation_match.sides.own.slots[1].row,
            9)
        expect_equal(
            "navigation.conflict.owner_col",
            reservation_match.sides.own.slots[1].col,
            3)
        expect_equal(
            "navigation.conflict.waiter_col",
            reservation_match.sides.own.slots[2].col,
            4)
        expect_equal(
            "navigation.conflict.waiter_blocked",
            reservation_match.sides.own.slots[2].blocked_ms,
            50)

        local blocked_match =
            Match_DeepCopy(reservation_match)
        own = blocked_match.sides.own.slots
        enemy = blocked_match.sides.enemy.slots
        own[1].row, own[1].col = 9, 3
        own[2].row, own[2].col = 9, 4
        own[1].target_entity_id =
            Match_SelectTarget(
                blocked_match, "own", 1)
        own[1].target_refresh_elapsed_ms = 0
        own[1].path = {
            { r = 9, c = 3 },
            { r = 9, c = 4 },
        }
        own[1].path_index = 1
        own[1].move_progress_fp = 1000000
        own[1].blocked_ms = 0
        own[2].move_progress_fp = 0
        own[2].path = {
            { r = own[2].row, c = own[2].col },
        }
        own[2].path_index = 1
        for tick = 1, 11 do
            local blocked_wait_ok =
                Match_NavigationStep(blocked_match)
            expect_equal(
                "navigation.blocked.wait_ok." .. tick,
                blocked_wait_ok,
                true)
        end
        expect_equal(
            "navigation.blocked.before_threshold",
            blocked_match.sides.own.slots[1].blocked_ms,
            550)
        local blocked_repath_ok =
            Match_NavigationStep(blocked_match)
        expect_equal(
            "navigation.blocked.repath_ok",
            blocked_repath_ok,
            true)
        expect_equal(
            "navigation.blocked.reset_ms",
            blocked_match.sides.own.slots[1].blocked_ms,
            0)
        expect_equal(
            "navigation.blocked.reset_path",
            #blocked_match.sides.own.slots[1].path,
            1)
    end

    local preference_match, preference_error =
        create_navigation_fixture(
            41003,
            { 2, 1, 5 },
            { 10, 9, 8 })
    expect_equal(
        "navigation.preference.create_error",
        preference_error,
        nil)
    if preference_match ~= nil then
        local own = preference_match.sides.own.slots
        local enemy = preference_match.sides.enemy.slots
        own[1].row, own[1].col = 8, 3
        own[2].row, own[2].col = 8, 2
        own[3].row, own[3].col = 10, 5
        enemy[1].row, enemy[1].col = 6, 3
        enemy[2].row, enemy[2].col = 7, 2
        enemy[3].row, enemy[3].col = 4, 5
        local shield_target =
            Match_SelectTarget(
                preference_match, "own", 1)
        expect_equal(
            "navigation.shield.intercept",
            shield_target,
            enemy[2].entity_id)

        own[3].row, own[3].col = 8, 3
        own[1].row, own[1].col = 10, 5
        own[2].row, own[2].col = 10, 1
        enemy[1].row, enemy[1].col = 7, 4
        enemy[2].row, enemy[2].col = 7, 2
        enemy[3].row, enemy[3].col = 4, 5
        local spear_target =
            Match_SelectTarget(
                preference_match, "own", 3)
        expect_equal(
            "navigation.spear.cavalry",
            spear_target,
            enemy[2].entity_id)

        own[3].row, own[3].col = 8, 3
        own[3].troop_type = 4
        own[1].row, own[1].col = 10, 5
        own[2].row, own[2].col = 10, 1
        enemy[1].row, enemy[1].col = 6, 2
        enemy[2].row, enemy[2].col = 4, 5
        enemy[3].row, enemy[3].col = 5, 3
        local cavalry_target =
            Match_SelectTarget(
                preference_match, "own", 3)
        expect_equal(
            "navigation.cavalry.exposed",
            cavalry_target,
            enemy[1].entity_id)
    end
end

local function run_effect_combat_tests()
    local names = {
        "Match_EffectBuildLegacyCommand",
        "Match_BuildConfiguredEffectCommands",
        "Match_BuildSkillCommands",
        "Match_BuildNormalAttackCommands",
        "Match_GetNormalOutputBonusBp",
        "Match_TriggerFirstContactInPlace",
        "Match_GetModifierBp",
        "Match_CombatStep",
    }
    local ready = true
    for index = 1, #names do
        if _G[names[index]] == nil then
            ready = false
        end
    end
    expect_equal("effect.api_ready", ready, true)
    if not ready then
        return
    end

    local expected_kinds = {
        "normal_damage",
        "heal_hero",
        "control",
        "modify_move_speed_bp",
        "control",
        "control",
        "control",
        "control",
        "modify_attack_interval_bp",
        "modify_output_bp",
        "modify_attack_interval_bp",
        "grant_hero_shield",
        "modify_output_bp",
        "damage_amplify_bp",
    }
    local expected_controls = {
        [3] = "knockback",
        [5] = "stun",
        [6] = "disarm",
        [7] = "root",
        [8] = "silence",
    }
    for effect_type = 1, 14 do
        local context = {
            seq = 1,
            source_side = "own",
            source_slot = 1,
            source_kind = "unit",
            target_side = "enemy",
            target_slot = 1,
            value_fp = 1200,
            value_bp = 1500,
            duration_ms = 3000,
            interval_ms = 1000,
        }
        local before = Match_CanonicalSerialize(context)
        local commands, build_error =
            Match_EffectBuildLegacyCommand(
                effect_type, context)
        expect_equal(
            "effect.legacy.error." .. effect_type,
            build_error,
            nil)
        expect_equal(
            "effect.legacy.count." .. effect_type,
            type(commands) == "table" and #commands or 0,
            1)
        if type(commands) == "table"
                and commands[1] ~= nil then
            expect_equal(
                "effect.legacy.kind." .. effect_type,
                commands[1].kind,
                expected_kinds[effect_type])
            expect_equal(
                "effect.legacy.duration." .. effect_type,
                commands[1].duration_ms or 0,
                (effect_type == 1
                    or effect_type == 2)
                    and 0 or 3000)
            if expected_controls[effect_type] ~= nil then
                expect_equal(
                    "effect.legacy.control."
                        .. effect_type,
                    commands[1].control,
                    expected_controls[effect_type])
            end
        end
        expect_equal(
            "effect.legacy.pure." .. effect_type,
            Match_CanonicalSerialize(context),
            before)
    end
    local invalid_type_commands, invalid_type_error =
        Match_EffectBuildLegacyCommand(0, {})
    expect_equal(
        "effect.legacy.invalid_type.commands",
        invalid_type_commands,
        nil)
    expect_equal(
        "effect.legacy.invalid_type.error",
        invalid_type_error,
        "legacy_effect_type_invalid")
    local invalid_target_commands, invalid_target_error =
        Match_EffectBuildLegacyCommand(
            1,
            {
                source_side = "own",
                source_slot = 1,
                source_kind = "unit",
                value_fp = 100,
            })
    expect_equal(
        "effect.legacy.invalid_target.commands",
        invalid_target_commands,
        nil)
    expect_equal(
        "effect.legacy.invalid_target.error",
        invalid_target_error,
        "effect_target_invalid")

    local function roster_with_first(hero_id)
        local roster = { hero_id }
        for candidate = 1, 15 do
            if candidate ~= hero_id
                    and #roster < 6 then
                roster[#roster + 1] = candidate
            end
        end
        return roster
    end

    local function combat_fixture(hero_id)
        local own_roster =
            roster_with_first(hero_id)
        local enemy_roster =
            { 15, 14, 13, 12, 11, 10 }
        local match, create_error =
            create_ready_fixture(
                2026080300 + hero_id,
                own_roster,
                enemy_roster)
        if match == nil then
            return nil, create_error
        end
        local begin_ok, begin_error =
            Match_BeginRound(match)
        if not begin_ok then
            return nil, begin_error
        end
        for slot_index = 1, 3 do
            local own_ok, own_error =
                Match_AssignHero(
                    match,
                    "own",
                    slot_index,
                    own_roster[slot_index],
                    100)
            if not own_ok then
                return nil, own_error
            end
            local enemy_ok, enemy_error =
                Match_AssignHero(
                    match,
                    "enemy",
                    slot_index,
                    enemy_roster[slot_index],
                    100)
            if not enemy_ok then
                return nil, enemy_error
            end
        end
        local lock_ok, lock_error =
            Match_LockRound(match)
        if not lock_ok then
            return nil, lock_error
        end
        local own = match.sides.own.slots
        local enemy = match.sides.enemy.slots
        own[1].row, own[1].col = 8, 3
        own[2].row, own[2].col = 9, 2
        own[3].row, own[3].col = 9, 4
        enemy[1].row, enemy[1].col = 7, 3
        enemy[2].row, enemy[2].col = 7, 2
        enemy[3].row, enemy[3].col = 7, 4
        own[1].target_entity_id =
            enemy[1].entity_id
        enemy[1].target_entity_id =
            own[1].entity_id
        own[1].in_attack_range = true
        enemy[1].in_attack_range = true
        return match, nil
    end

    local expected_skill_commands = {
        [1001] = 2,
        [1002] = 3,
        [1003] = 1,
        [1004] = 2,
        [1005] = 2,
        [1006] = 2,
        [1007] = 2,
        [1008] = 2,
        [1009] = 2,
        [1010] = 2,
        [1011] = 3,
        [1012] = 2,
        [1013] = 2,
        [1014] = 1,
        [1015] = 2,
    }
    for hero_id = 1, 15 do
        local match, fixture_error =
            combat_fixture(hero_id)
        local prefix = "combat.skill."
            .. tostring(hero_id)
        expect_equal(
            prefix .. ".fixture",
            fixture_error,
            nil)
        if match ~= nil then
            local own = match.sides.own
            local slot = own.slots[1]
            local hero =
                own.hero_by_id[slot.hero_id]
            local skill =
                match.config.skill_by_id[
                    hero.innate_skill_id]
            own.hero_by_id[
                own.slots[2].hero_id].hp_fp =
                    own.hero_by_id[
                        own.slots[2].hero_id]
                        .max_hp_fp - 1
            own.hero_by_id[
                own.slots[3].hero_id].hp_fp =
                    own.hero_by_id[
                        own.slots[3].hero_id]
                        .max_hp_fp - 2
            local commands, skill_error =
                Match_BuildSkillCommands(
                    match, "own", 1)
            expect_equal(
                prefix .. ".normal.error",
                skill_error,
                nil)
            expect_equal(
                prefix .. ".normal.count",
                type(commands) == "table"
                    and #commands or 0,
                expected_skill_commands[
                    skill.id])

            hero.alive = false
            local invalid_commands,
                invalid_skill_error =
                    Match_BuildSkillCommands(
                        match, "own", 1)
            expect_equal(
                prefix .. ".invalid.commands",
                invalid_commands,
                nil)
            expect_equal(
                prefix .. ".invalid.error",
                invalid_skill_error,
                "skill_source_inactive")
            hero.alive = true

            if skill.ready_target
                    == "current_enemy" then
                local target =
                    match.sides.enemy.slots[1]
                target.row =
                    slot.row - hero.attack_range
                local boundary_commands,
                    boundary_error =
                        Match_BuildSkillCommands(
                            match, "own", 1)
                expect_equal(
                    prefix .. ".boundary.error",
                    boundary_error,
                    nil)
                expect_equal(
                    prefix .. ".boundary.commands",
                    type(boundary_commands)
                        == "table",
                    true)
                target.row =
                    slot.row
                        - hero.attack_range - 1
                local outside_commands,
                    outside_error =
                        Match_BuildSkillCommands(
                            match, "own", 1)
                expect_equal(
                    prefix .. ".outside.commands",
                    outside_commands,
                    nil)
                expect_equal(
                    prefix .. ".outside.error",
                    outside_error,
                    "skill_target_not_ready")
            elseif skill.ready_target
                    == "lowest_injured_ally" then
                for slot_index = 1, 3 do
                    local ally = own.hero_by_id[
                        own.slots[slot_index].hero_id]
                    ally.hp_fp = ally.max_hp_fp
                end
                local full_commands, full_error =
                    Match_BuildSkillCommands(
                        match, "own", 1)
                expect_equal(
                    prefix .. ".boundary.full_commands",
                    full_commands,
                    nil)
                expect_equal(
                    prefix .. ".boundary.full_error",
                    full_error,
                    "skill_target_not_ready")
                local ally = own.hero_by_id[
                    own.slots[2].hero_id]
                ally.hp_fp = ally.max_hp_fp - 1
                local one_commands, one_error =
                    Match_BuildSkillCommands(
                        match, "own", 1)
                expect_equal(
                    prefix .. ".boundary.one_error",
                    one_error,
                    nil)
                expect_equal(
                    prefix .. ".boundary.one_count",
                    type(one_commands) == "table"
                        and #one_commands or 0,
                    1)
            elseif skill.ready_target
                    == "any_active_ally" then
                expect_equal(
                    prefix .. ".boundary.allies",
                    type(commands) == "table"
                        and #commands or 0,
                    3)
            else
                expect_equal(
                    prefix .. ".boundary.self",
                    type(commands) == "table"
                        and commands[1].target_slot,
                    1)
            end
            if type(commands) == "table" then
                for command_index = 1, #commands do
                    commands[command_index].seq =
                        command_index
                    commands[command_index].amount_fp =
                        commands[command_index]
                            .amount_fp or 0
                end
                local apply_ok, apply_error =
                    Match_ApplyEventBatch(
                        match,
                        match.last_batch_id + 1,
                        0,
                        commands)
                expect_equal(
                    prefix .. ".normal.apply",
                    apply_ok,
                    true)
                local apply_error_value = nil
                if not apply_ok then
                    apply_error_value = apply_error
                end
                expect_equal(
                    prefix .. ".normal.apply_error",
                    apply_error_value,
                    nil)
            end
        end
    end

    local finish_match, finish_error =
        combat_fixture(14)
    expect_equal(
        "combat.skill.finisher.fixture",
        finish_error,
        nil)
    if finish_match ~= nil then
        local source =
            finish_match.sides.own.slots[1]
        local target =
            finish_match.sides.enemy.slots[1]
        target.troop_count = 50
        target.troop_hp_fp =
            Match_TroopHpForCount(
                finish_match.config,
                target.troop_type,
                50)
        local at_limit, at_limit_error =
            Match_BuildSkillCommands(
                finish_match, "own", 1)
        expect_equal(
            "combat.skill.finisher.boundary_error",
            at_limit_error,
            nil)
        expect_equal(
            "combat.skill.finisher.boundary_count",
            #at_limit,
            2)
        target.troop_count = 51
        target.troop_hp_fp =
            Match_TroopHpForCount(
                finish_match.config,
                target.troop_type,
                51)
        local above_limit =
            Match_BuildSkillCommands(
                finish_match, "own", 1)
        expect_equal(
            "combat.skill.finisher.above_count",
            #above_limit,
            1)
        expect_equal(
            "combat.skill.finisher.source",
            source.hero_id,
            14)
    end

    local passive_match, passive_error =
        combat_fixture(1)
    expect_equal(
        "combat.passive.fixture",
        passive_error,
        nil)
    if passive_match ~= nil then
        local own = passive_match.sides.own
        local enemy = passive_match.sides.enemy
        local slot = own.slots[1]
        local hero =
            own.hero_by_id[slot.hero_id]
        local target = enemy.slots[1]

        local function set_passive(passive_id)
            Match_EffectClearSlotInPlace(slot)
            slot.squad_shield_fp = 0
            slot.hero_shield_fp = 0
            slot.troop_count = 100
            slot.troop_hp_fp =
                Match_TroopHpForCount(
                    passive_match.config,
                    slot.troop_type,
                    100)
            slot.opening_troops = 100
            slot.first_contact_triggered = false
            slot.troops_zero_triggered = false
            slot.hero_low_hp_triggered = false
            slot.normal_attack_count = 0
            slot.passive_counters = {}
            hero.hp_fp = hero.max_hp_fp
            hero.alive = true
            hero.passive_id = passive_id
        end

        set_passive(0)
        local no_round_shield =
            slot.hero_shield_fp
        set_passive(101)
        local round_init_ok =
            Match_InitializeRoundCombatInPlace(
                passive_match)
        expect_equal(
            "combat.passive.101.normal",
            round_init_ok,
            true)
        expect_equal(
            "combat.passive.101.boundary",
            slot.hero_shield_fp,
            Match_FloorMulBp(
                hero.max_hp_fp, 1000))
        expect_equal(
            "combat.passive.101.invalid",
            no_round_shield,
            0)

        set_passive(102)
        slot.troop_count = 40
        local guarded =
            Match_GetDamageTakenBp(
                passive_match,
                "own",
                slot,
                "troop")
        slot.troop_count = 39
        local unguarded =
            Match_GetDamageTakenBp(
                passive_match,
                "own",
                slot,
                "troop")
        expect_equal(
            "combat.passive.102.normal",
            guarded - unguarded,
            -1000)
        expect_equal(
            "combat.passive.102.boundary",
            guarded < unguarded,
            true)
        set_passive(0)
        expect_equal(
            "combat.passive.102.invalid",
            Match_GetDamageTakenBp(
                passive_match,
                "own",
                slot,
                "troop") ~= guarded,
            true)

        set_passive(0)
        local base_troop_output =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop")
        set_passive(103)
        expect_equal(
            "combat.passive.103.normal",
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop")
                - base_troop_output,
            1200)
        expect_equal(
            "combat.passive.103.boundary",
            slot.troop_count,
            100)
        set_passive(0)
        expect_equal(
            "combat.passive.103.invalid",
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop"),
            base_troop_output)

        set_passive(104)
        slot.in_attack_range = true
        local first_contact =
            Match_TriggerFirstContactInPlace(
                passive_match, "own", slot)
        local second_contact =
            Match_TriggerFirstContactInPlace(
                passive_match, "own", slot)
        expect_equal(
            "combat.passive.104.normal",
            #first_contact,
            1)
        expect_equal(
            "combat.passive.104.boundary",
            first_contact[1].duration_ms,
            5000)
        expect_equal(
            "combat.passive.104.invalid",
            #second_contact,
            0)

        set_passive(0)
        local base_speed =
            Match_GetMoveSpeedBp(
                passive_match, "own", slot)
        set_passive(105)
        expect_equal(
            "combat.passive.105.normal",
            Match_GetMoveSpeedBp(
                passive_match, "own", slot)
                - base_speed,
            1200)
        local first_attack =
            Match_BuildNormalAttackCommands(
                passive_match,
                "own",
                slot,
                "hero")
        local second_attack =
            Match_BuildNormalAttackCommands(
                passive_match,
                "own",
                slot,
                "hero")
        expect_equal(
            "combat.passive.105.boundary",
            #first_attack,
            2)
        expect_equal(
            "combat.passive.105.invalid",
            #second_attack,
            1)

        set_passive(106)
        target.troop_type = 4
        local versus_cavalry =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop")
        target.troop_type = 1
        local versus_shield =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop")
        expect_equal(
            "combat.passive.106.normal",
            versus_cavalry - versus_shield,
            1000)
        expect_equal(
            "combat.passive.106.boundary",
            versus_cavalry > versus_shield,
            true)
        set_passive(0)
        expect_equal(
            "combat.passive.106.invalid",
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop") ~= versus_cavalry,
            true)

        set_passive(107)
        slot.passive_counters.hero_normal_attacks = 2
        local eagle_third =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "hero")
        slot.passive_counters.hero_normal_attacks = 3
        local eagle_fourth =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "hero")
        expect_equal(
            "combat.passive.107.normal",
            eagle_third - eagle_fourth,
            1500)
        expect_equal(
            "combat.passive.107.boundary",
            eagle_third > eagle_fourth,
            true)
        set_passive(0)
        expect_equal(
            "combat.passive.107.invalid",
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "hero"),
            eagle_fourth)

        set_passive(108)
        slot.row, slot.col = 8, 3
        target.row, target.col = 6, 3
        local bow_clear =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop")
        target.row = 7
        local bow_engaged =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop")
        expect_equal(
            "combat.passive.108.normal",
            bow_clear - bow_engaged,
            1500)
        expect_equal(
            "combat.passive.108.boundary",
            bow_engaged < bow_clear,
            true)
        set_passive(0)
        expect_equal(
            "combat.passive.108.invalid",
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "troop"),
            bow_engaged)

        set_passive(109)
        slot.troop_count = 0
        local lone_guard =
            Match_GetDamageTakenBp(
                passive_match,
                "own",
                slot,
                "hero")
        slot.troop_count = 1
        local not_lone =
            Match_GetDamageTakenBp(
                passive_match,
                "own",
                slot,
                "hero")
        expect_equal(
            "combat.passive.109.normal",
            lone_guard - not_lone,
            -1500)
        expect_equal(
            "combat.passive.109.boundary",
            lone_guard < not_lone,
            true)
        set_passive(0)
        expect_equal(
            "combat.passive.109.invalid",
            Match_GetDamageTakenBp(
                passive_match,
                "own",
                slot,
                "hero"),
            not_lone)

        set_passive(110)
        slot.troop_count = 0
        local zero_trigger =
            Match_OnTroopsChangedInPlace(
                passive_match,
                "own",
                slot,
                1)
        local zero_repeat =
            Match_OnTroopsChangedInPlace(
                passive_match,
                "own",
                slot,
                1)
        expect_equal(
            "combat.passive.110.normal",
            type(zero_trigger),
            "table")
        expect_equal(
            "combat.passive.110.boundary",
            Match_GetModifierBp(
                slot, "hero_output_bp"),
            4000)
        expect_equal(
            "combat.passive.110.invalid",
            zero_repeat,
            nil)

        set_passive(111)
        local threshold =
            Match_FloorMulBp(
                hero.max_hp_fp, 3000)
        hero.hp_fp = threshold
        local prior_above_threshold =
            threshold
                + Match_CeilDiv(
                    hero.max_hp_fp, 10000)
        local low_trigger =
            Match_OnHeroHpChangedInPlace(
                passive_match,
                "own",
                slot,
                hero,
                prior_above_threshold)
        local low_repeat =
            Match_OnHeroHpChangedInPlace(
                passive_match,
                "own",
                slot,
                hero,
                prior_above_threshold)
        expect_equal(
            "combat.passive.111.normal",
            type(low_trigger),
            "table")
        expect_equal(
            "combat.passive.111.boundary",
            slot.hero_shield_fp,
            Match_FloorMulBp(
                hero.max_hp_fp, 1500))
        expect_equal(
            "combat.passive.111.invalid",
            low_repeat,
            nil)

        set_passive(112)
        local own_skill =
            passive_match.config.skill_by_id[
                hero.innate_skill_id]
        slot.skill_cast_count = 1
        local first_cooldown =
            Match_GetSkillCooldownMs(
                passive_match,
                "own",
                slot,
                own_skill)
        slot.skill_cast_count = 2
        local later_cooldown =
            Match_GetSkillCooldownMs(
                passive_match,
                "own",
                slot,
                own_skill)
        expect_equal(
            "combat.passive.112.normal",
            first_cooldown,
            own_skill.cooldown_ms - 2000)
        expect_equal(
            "combat.passive.112.boundary",
            later_cooldown,
            own_skill.cooldown_ms)
        set_passive(0)
        expect_equal(
            "combat.passive.112.invalid",
            Match_GetSkillCooldownMs(
                passive_match,
                "own",
                slot,
                own_skill),
            own_skill.cooldown_ms)

        set_passive(113)
        expect_equal(
            "combat.passive.113.normal",
            Match_GetSkillEffectBonusBp(
                passive_match,
                "own",
                slot),
            1200)
        expect_equal(
            "combat.passive.113.boundary",
            Match_GetSkillCooldownMs(
                passive_match,
                "own",
                slot,
                own_skill),
            own_skill.cooldown_ms + 1000)
        set_passive(0)
        expect_equal(
            "combat.passive.113.invalid",
            Match_GetSkillEffectBonusBp(
                passive_match,
                "own",
                slot),
            0)

        set_passive(114)
        local healed =
            Match_AdjustHealAmountFp(
                passive_match,
                {
                    source_side = "own",
                    source_slot = 1,
                    target_side = "own",
                    target_slot = 1,
                },
                10000)
        expect_equal(
            "combat.passive.114.normal",
            healed,
            12800)
        expect_equal(
            "combat.passive.114.boundary",
            healed > 10000,
            true)
        set_passive(0)
        expect_equal(
            "combat.passive.114.invalid",
            Match_AdjustHealAmountFp(
                passive_match,
                {
                    source_side = "own",
                    source_slot = 1,
                    target_side = "own",
                    target_slot = 1,
                },
                10000),
            10000)

        set_passive(0)
        local same_troop_base =
            Match_GetSameTroopBonusBp(
                passive_match, "own", slot)
        set_passive(115)
        local same_troop_bonus =
            Match_GetSameTroopBonusBp(
                passive_match, "own", slot)
        expect_equal(
            "combat.passive.115.normal",
            same_troop_bonus
                - same_troop_base,
            500)
        expect_equal(
            "combat.passive.115.boundary",
            same_troop_bonus
                >= same_troop_base,
            true)
        own.slots[2].troop_type = 2
        own.slots[3].troop_type = 2
        expect_equal(
            "combat.passive.115.invalid",
            Match_GetSameTroopBonusBp(
                passive_match,
                "own",
                slot),
            0)

        set_passive(116)
        target.troop_count = 0
        local finisher =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "hero")
        target.troop_count = 1
        local no_finisher =
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "hero")
        expect_equal(
            "combat.passive.116.normal",
            finisher - no_finisher,
            2000)
        expect_equal(
            "combat.passive.116.boundary",
            finisher > no_finisher,
            true)
        set_passive(0)
        expect_equal(
            "combat.passive.116.invalid",
            Match_GetNormalOutputBonusBp(
                passive_match,
                "own",
                slot,
                target,
                "hero"),
            no_finisher)
    end

    local ordinary_match, ordinary_error =
        combat_fixture(1)
    expect_equal(
        "combat.ordinary.fixture",
        ordinary_error,
        nil)
    if ordinary_match ~= nil then
        local source =
            ordinary_match.sides.own.slots[1]
        local target =
            ordinary_match.sides.enemy.slots[1]
        local hero_commands =
            Match_BuildNormalAttackCommands(
                ordinary_match,
                "own",
                source,
                "hero")
        local troop_commands =
            Match_BuildNormalAttackCommands(
                ordinary_match,
                "own",
                source,
                "troop")
        expect_equal(
            "combat.ordinary.hero_flow",
            #hero_commands >= 1,
            true)
        expect_equal(
            "combat.ordinary.troop_flow",
            #troop_commands >= 1,
            true)
        expect_equal(
            "combat.ordinary.hero_positive",
            hero_commands[1].amount_fp > 0,
            true)
        expect_equal(
            "combat.ordinary.troop_positive",
            troop_commands[1].amount_fp > 0,
            true)

        source.troop_type = 3
        target.row, target.col =
            source.row - 1, source.col
        local bow_close =
            Match_BuildNormalAttackCommands(
                ordinary_match,
                "own",
                source,
                "troop")[1].amount_fp
        target.row =
            source.row - 2
        local bow_far =
            Match_BuildNormalAttackCommands(
                ordinary_match,
                "own",
                source,
                "troop")[1].amount_fp
        expect_equal(
            "combat.ordinary.bow_close_penalty",
            bow_close < bow_far,
            true)
    end

    local knockback_match, knockback_error =
        combat_fixture(1)
    expect_equal(
        "combat.knockback.fixture",
        knockback_error,
        nil)
    if knockback_match ~= nil then
        local target =
            knockback_match.sides.enemy.slots[1]
        local knockback_commands =
            Match_EffectBuildLegacyCommand(
                3,
                {
                    seq = 1,
                    source_side = "own",
                    source_slot = 1,
                    source_kind = "unit",
                    target_side = "enemy",
                    target_slot = 1,
                    value_fp = 0,
                    value_bp = 0,
                    duration_ms = 1000,
                    distance = 2,
                })
        local knockback_ok,
            knockback_payload =
                Match_ApplyEventBatch(
                    knockback_match,
                    knockback_match.last_batch_id
                        + 1,
                    0,
                    knockback_commands)
        expect_equal(
            "combat.knockback.apply",
            knockback_ok,
            true)
        expect_equal(
            "combat.knockback.payload",
            type(knockback_payload),
            "table")
        expect_equal(
            "combat.knockback.row",
            target.row,
            7)
        expect_equal(
            "combat.knockback.committed_row",
            knockback_match.sides.enemy
                .slots[1].row,
            5)
    end

    local atomic_match, atomic_error =
        combat_fixture(1)
    expect_equal(
        "combat.atomic.fixture",
        atomic_error,
        nil)
    if atomic_match ~= nil then
        local own_slot =
            atomic_match.sides.own.slots[1]
        local enemy_slot =
            atomic_match.sides.enemy.slots[1]
        own_slot.troop_count = 0
        own_slot.troop_hp_fp = 0
        enemy_slot.troop_count = 0
        enemy_slot.troop_hp_fp = 0
        atomic_match.sides.own.reserve_troops =
            atomic_match.sides.own.reserve_troops
                + 100
        atomic_match.sides.enemy.reserve_troops =
            atomic_match.sides.enemy.reserve_troops
                + 100
        local own_hero =
            atomic_match.sides.own.hero_by_id[
                own_slot.hero_id]
        local enemy_hero =
            atomic_match.sides.enemy.hero_by_id[
                enemy_slot.hero_id]
        local own_hero_id = own_hero.hero_id
        local enemy_hero_id = enemy_hero.hero_id
        local atomic_ok, atomic_payload =
            Match_ApplyEventBatch(
                atomic_match,
                atomic_match.last_batch_id + 1,
                0,
                {
                    {
                        seq = 1,
                        kind = "direct_hero_damage",
                        source_side = "own",
                        source_slot = 1,
                        source_kind = "unit",
                        target_side = "enemy",
                        target_slot = 1,
                        amount_fp =
                            enemy_hero.max_hp_fp,
                        execute = true,
                    },
                    {
                        seq = 2,
                        kind = "direct_hero_damage",
                        source_side = "enemy",
                        source_slot = 1,
                        source_kind = "unit",
                        target_side = "own",
                        target_slot = 1,
                        amount_fp =
                            own_hero.max_hp_fp,
                        execute = true,
                    },
                })
        expect_equal(
            "combat.atomic.apply",
            atomic_ok,
            true)
        local atomic_error_value = nil
        if not atomic_ok then
            atomic_error_value = atomic_payload
        end
        expect_equal(
            "combat.atomic.error",
            atomic_error_value,
            nil)
        expect_equal(
            "combat.atomic.payload",
            type(atomic_payload),
            "table")
        expect_equal(
            "combat.atomic.own_dead",
            atomic_match.sides.own.hero_by_id[
                own_hero_id].alive,
            false)
        expect_equal(
            "combat.atomic.enemy_dead",
            atomic_match.sides.enemy.hero_by_id[
                enemy_hero_id].alive,
            false)
    end
end

local function create_model_fixture()
    local roster = { 1, 2, 3, 4, 5, 6 }
    local match, create_error = create_ready_fixture(
        20260802, roster, roster)
    expect_equal("create.error", create_error, nil)
    expect_equal("create.exists", match ~= nil, true)
    if match == nil then
        return nil
    end
    expect_equal("create.phase", match.phase, "scene_loading")
    expect_equal("own.reserve", match.sides.own.reserve_troops, 1000)
    expect_equal("enemy.heroes", #match.sides.enemy.heroes, 6)

    if Match_BeginRound ~= nil then
        local begin_ok, begin_payload = Match_BeginRound(match)
        expect_equal("begin.ok", begin_ok, true)
        expect_equal("begin.payload", type(begin_payload), "table")
        expect_equal("begin.phase", match.phase, "round_prep")
    else
        match.phase = "round_prep"
    end
    return match
end

local function run_siege_tests()
    local names = {
        "Match_GetFortification",
        "Match_PreviewRetreatLoss",
        "Match_BuildTowerCommands",
        "Match_SiegeStep",
        "Match_RequestReady",
        "Match_RequestRetreat",
    }
    local ready = true
    for index = 1, #names do
        if _G[names[index]] == nil then
            ready = false
        end
    end
    expect_equal("siege.api_ready", ready, true)
    if not ready then
        return
    end

    local function new_prep(seed, label)
        local match, create_error =
            create_full_setup_fixture(seed)
        expect_equal(
            label .. ".create_error",
            create_error,
            nil)
        expect_equal(
            label .. ".exists",
            match ~= nil,
            true)
        return match
    end

    local function ready_for_combat(match, label)
        local own_ok, own_payload =
            Match_RequestReady(match, "own")
        expect_equal(label .. ".own_ok", own_ok, true)
        expect_equal(
            label .. ".own_payload",
            type(own_payload),
            "table")
        expect_equal(
            label .. ".own_phase",
            match.phase,
            "round_prep")
        local enemy_ok, enemy_payload =
            Match_RequestReady(match, "enemy")
        expect_equal(label .. ".enemy_ok", enemy_ok, true)
        expect_equal(
            label .. ".enemy_payload",
            type(enemy_payload),
            "table")
        expect_equal(
            label .. ".combat_phase",
            match.phase,
            "round_combat")
    end

    local function zero_defenses(match, side_id)
        local forts =
            match.sides[side_id].fortifications
        for col = 2, 4 do
            forts.barricades[col].hp_fp = 0
        end
        forts.towers.left.hp_fp = 0
        forts.towers.right.hp_fp = 0
    end

    local function step_siege_beat(match)
        match.siege.elapsed_ms =
            match.config.rules
                .siege_beat_interval_ms
            - match.config.rules.logic_tick_ms
        return Match_SiegeStep(match)
    end

    local building_match =
        new_prep(2026080310, "siege.building")
    if building_match == nil then
        return
    end
    local own_forts =
        building_match.sides.own.fortifications
    expect_equal(
        "siege.building.count",
        #own_forts.ordered,
        6)
    expect_equal(
        "siege.building.camp_shared2",
        own_forts.camp_cells[2],
        own_forts.camp)
    expect_equal(
        "siege.building.camp_shared4",
        own_forts.camp_cells[4],
        own_forts.camp)
    expect_equal(
        "siege.building.camp_hp",
        own_forts.camp.hp_fp,
        100000)
    expect_equal(
        "siege.building.barricade_hp",
        own_forts.barricades[2].hp_fp,
        20000)
    expect_equal(
        "siege.building.tower_hp",
        own_forts.towers.left.hp_fp,
        15000)

    local ready_match =
        new_prep(2026080311, "siege.ready")
    ready_for_combat(ready_match, "siege.ready")
    local duplicate_ok, duplicate_error =
        Match_RequestReady(ready_match, "own")
    expect_error(
        "siege.ready.after_lock",
        duplicate_ok,
        duplicate_error,
        "phase_not_round_prep")

    local auto_match =
        new_prep(2026080312, "siege.auto")
    local auto_ok, auto_payload =
        Match_AdvanceClock(
            auto_match,
            auto_match.config.rules.round_prep_ms)
    expect_equal("siege.auto.ok", auto_ok, true)
    expect_equal(
        "siege.auto.payload",
        type(auto_payload),
        "table")
    expect_equal(
        "siege.auto.phase",
        auto_match.phase,
        "round_combat")

    local allocation_match =
        new_prep(2026080313, "siege.allocation")
    Match_SetSlotTroops(
        allocation_match, "own", 1, 55)
    Match_SetSlotTroops(
        allocation_match, "own", 2, 30)
    Match_SetSlotTroops(
        allocation_match, "own", 3, 15)
    local preview, preview_error =
        Match_PreviewRetreatLoss(
            allocation_match, "own")
    expect_equal(
        "siege.allocation.error",
        preview_error,
        nil)
    expect_equal(
        "siege.allocation.total",
        preview.total_loss,
        20)
    expect_equal(
        "siege.allocation.slot1",
        preview.slots[1].troop_loss,
        11)
    expect_equal(
        "siege.allocation.slot2",
        preview.slots[2].troop_loss,
        6)
    expect_equal(
        "siege.allocation.slot3",
        preview.slots[3].troop_loss,
        3)

    local zero_match =
        new_prep(2026080314, "siege.zero")
    Match_SetSlotTroops(
        zero_match, "own", 1, 1)
    Match_SetSlotTroops(
        zero_match, "own", 2, 0)
    Match_SetSlotTroops(
        zero_match, "own", 3, 0)
    local zero_slot1_hero =
        zero_match.sides.own.hero_by_id[
            zero_match.sides.own
                .slots[1].hero_id]
    local zero_slot2_hero =
        zero_match.sides.own.hero_by_id[
            zero_match.sides.own
                .slots[2].hero_id]
    local zero_slot1_hp =
        zero_slot1_hero.hp_fp
    local zero_slot2_hp =
        zero_slot2_hero.hp_fp
    local zero_ok, zero_payload =
        Match_ApplyRetreatLossInPlace(
            zero_match,
            "own",
            "test",
            zero_match.last_batch_id)
    expect_equal("siege.zero.ok", zero_ok, true)
    expect_equal(
        "siege.zero.payload",
        type(zero_payload),
        "table")
    expect_equal(
        "siege.zero.newly_zero_no_hero_loss",
        zero_slot1_hero.hp_fp,
        zero_slot1_hp)
    expect_equal(
        "siege.zero.pre_zero_hero_loss",
        zero_slot2_hero.hp_fp,
        zero_slot2_hp
            - Match_FloorMulBp(
                zero_slot2_hero.max_hp_fp,
                zero_match.config.rules
                    .retreat_zero_troop_hero_loss_bp))

    local retreat_match =
        new_prep(2026080315, "siege.retreat")
    ready_for_combat(
        retreat_match, "siege.retreat.ready")
    local short_ok, short_error =
        Match_RequestRetreat(
            retreat_match, "own", 599)
    expect_error(
        "siege.retreat.short",
        short_ok,
        short_error,
        "retreat_hold_incomplete")
    local retreat_ok, retreat_payload =
        Match_RequestRetreat(
            retreat_match, "own", 600)
    expect_equal(
        "siege.retreat.request_ok",
        retreat_ok,
        true)
    expect_equal(
        "siege.retreat.request_payload",
        type(retreat_payload),
        "table")
    expect_equal(
        "siege.retreat.pending_phase",
        retreat_match.phase,
        "round_combat")
    local retreat_step_ok, retreat_step_payload =
        Match_Step(retreat_match)
    expect_equal(
        "siege.retreat.step_ok",
        retreat_step_ok,
        true)
    expect_equal(
        "siege.retreat.step_payload",
        type(retreat_step_payload),
        "table")
    expect_equal(
        "siege.retreat.phase",
        retreat_match.phase,
        "round_siege")
    expect_equal(
        "siege.retreat.attacker",
        retreat_match.siege.attacker_side,
        "enemy")
    expect_equal(
        "siege.retreat.loss",
        retreat_match.sides.own
            .permanent_troop_loss,
        60)

    local tower_match =
        new_prep(2026080316, "siege.tower")
    ready_for_combat(
        tower_match, "siege.tower.ready")
    tower_match.sides.own.slots[1].row = 4
    tower_match.sides.own.slots[1].col = 3
    tower_match.sides.own.slots[2].row = 5
    tower_match.sides.own.slots[3].row = 5
    local tower_commands
    for tick = 1, 15 do
        tower_commands =
            Match_BuildTowerCommands(
                tower_match, "enemy", 50, false)
    end
    expect_equal(
        "siege.tower.before_windup",
        #tower_commands,
        0)
    tower_commands =
        Match_BuildTowerCommands(
            tower_match, "enemy", 50, false)
    expect_equal(
        "siege.tower.windup_fire",
        #tower_commands,
        2)
    for tick = 1, 59 do
        tower_commands =
            Match_BuildTowerCommands(
                tower_match, "enemy", 50, false)
    end
    expect_equal(
        "siege.tower.before_interval",
        #tower_commands,
        0)
    tower_commands =
        Match_BuildTowerCommands(
            tower_match, "enemy", 50, false)
    expect_equal(
        "siege.tower.interval_fire",
        #tower_commands,
        2)
    tower_match.sides.own.slots[1].row = 5
    tower_commands =
        Match_BuildTowerCommands(
            tower_match, "enemy", 50, false)
    expect_equal(
        "siege.tower.leave_zone",
        #tower_commands,
        0)
    expect_equal(
        "siege.tower.target_reset",
        tower_match.sides.enemy
            .fortifications.towers.left
            .target_entity_id,
        0)

    local barrier_match =
        new_prep(2026080317, "siege.barrier")
    ready_for_combat(
        barrier_match, "siege.barrier.ready")
    Match_StartSiegeInPlace(
        barrier_match,
        "own",
        "test",
        barrier_match.last_batch_id)
    local barrier_tower_hp =
        barrier_match.sides.enemy
            .fortifications.towers.left.hp_fp
    local barrier_camp_hp =
        barrier_match.sides.enemy
            .fortifications.camp.hp_fp
    local barrier_ok, barrier_payload =
        step_siege_beat(barrier_match)
    expect_equal("siege.barrier.ok", barrier_ok, true)
    expect_equal(
        "siege.barrier.payload",
        type(barrier_payload),
        "table")
    expect_equal(
        "siege.barrier.tower_unchanged",
        barrier_match.sides.enemy
            .fortifications.towers.left.hp_fp,
        barrier_tower_hp)
    expect_equal(
        "siege.barrier.camp_unchanged",
        barrier_match.sides.enemy
            .fortifications.camp.hp_fp,
        barrier_camp_hp)

    local layer_match =
        new_prep(2026080318, "siege.layer")
    ready_for_combat(
        layer_match, "siege.layer.ready")
    Match_StartSiegeInPlace(
        layer_match,
        "own",
        "test",
        layer_match.last_batch_id)
    for col = 2, 4 do
        layer_match.sides.enemy
            .fortifications.barricades[col]
            .hp_fp = 0
    end
    local layer_ok =
        step_siege_beat(layer_match)
    expect_equal("siege.layer.ok", layer_ok, true)
    local left_loss =
        15000
            - layer_match.sides.enemy
                .fortifications.towers.left.hp_fp
    local right_loss =
        15000
            - layer_match.sides.enemy
                .fortifications.towers.right.hp_fp
    expect_equal(
        "siege.layer.left_tie",
        left_loss,
        right_loss + 1)
    expect_equal(
        "siege.layer.camp_unchanged",
        layer_match.sides.enemy
            .fortifications.camp.hp_fp,
        100000)

    local retaliation_match =
        new_prep(2026080319, "siege.retaliation")
    ready_for_combat(
        retaliation_match,
        "siege.retaliation.ready")
    Match_StartSiegeInPlace(
        retaliation_match,
        "own",
        "test",
        retaliation_match.last_batch_id)
    zero_defenses(retaliation_match, "enemy")
    local retaliation_tower =
        retaliation_match.sides.enemy
            .fortifications.towers.left
    retaliation_tower.hp_fp = 1
    local survival_before = 0
    for slot_index = 1, 3 do
        local slot =
            retaliation_match.sides.own
                .slots[slot_index]
        local hero =
            retaliation_match.sides.own
                .hero_by_id[slot.hero_id]
        survival_before = survival_before
            + slot.troop_hp_fp + hero.hp_fp
    end
    local retaliation_ok =
        step_siege_beat(retaliation_match)
    expect_equal(
        "siege.retaliation.ok",
        retaliation_ok,
        true)
    expect_equal(
        "siege.retaliation.destroyed",
        retaliation_match.sides.enemy
            .fortifications.towers.left.hp_fp,
        0)
    local survival_after = 0
    for slot_index = 1, 3 do
        local slot =
            retaliation_match.sides.own
                .slots[slot_index]
        if slot.hero_id ~= 0 then
            local hero =
                retaliation_match.sides.own
                    .hero_by_id[slot.hero_id]
            survival_after = survival_after
                + slot.troop_hp_fp + hero.hp_fp
        end
    end
    expect_equal(
        "siege.retaliation.same_beat_fire",
        survival_after < survival_before,
        true)

    local camp_match =
        new_prep(2026080320, "siege.camp")
    ready_for_combat(
        camp_match, "siege.camp.ready")
    Match_StartSiegeInPlace(
        camp_match,
        "own",
        "test",
        camp_match.last_batch_id)
    zero_defenses(camp_match, "enemy")
    local beat_total = 0
    for beat_index = 1,
            #camp_match.siege.beat_amounts do
        beat_total = beat_total
            + camp_match.siege
                .beat_amounts[beat_index]
    end
    expect_equal(
        "siege.camp.beat_sum",
        beat_total,
        camp_match.siege.total_pool_fp)
    for beat_index = 1, 3 do
        local beat_ok =
            step_siege_beat(camp_match)
        expect_equal(
            "siege.camp.beat_ok."
                .. beat_index,
            beat_ok,
            true)
    end
    expect_equal(
        "siege.camp.phase",
        camp_match.phase,
        "round_resolve")
    expect_equal(
        "siege.camp.cap",
        camp_match.sides.enemy
            .fortifications.camp.hp_fp,
        50000)
    local persisted_camp_hp =
        camp_match.sides.enemy
            .fortifications.camp.hp_fp
    local next_ok =
        Match_AdvanceClock(
            camp_match,
            camp_match.config.rules
                .round_resolve_ms)
    expect_equal(
        "siege.persistence.next_ok",
        next_ok,
        true)
    expect_equal(
        "siege.persistence.phase",
        camp_match.phase,
        "round_prep")
    expect_equal(
        "siege.persistence.camp_hp",
        camp_match.sides.enemy
            .fortifications.camp.hp_fp,
        persisted_camp_hp)

    local score_match =
        new_prep(2026080321, "siege.score")
    score_match.sides.enemy
        .fortifications.barricades[2]
        .hp_fp = 0
    local _, score_details =
        Match_LossScoreFp(score_match, "enemy")
    expect_equal(
        "siege.score.building",
        score_details.fortification_fp,
        8000)
end

local function run_bot_tests()
    local names = {
        "Match_BotPrepareRoster",
        "Match_BotPrepareRound",
        "Match_BotShouldRetreat",
        "Match_BotCombatTick",
    }
    local ready = true
    for index = 1, #names do
        if _G[names[index]] == nil then
            ready = false
        end
    end
    expect_equal("bot.api_ready", ready, true)
    if not ready then
        return
    end

    local match, create_error =
        Match_Create(
            2026080322,
            setup_full_hero_pool())
    expect_equal(
        "bot.setup.create_error",
        create_error,
        nil)
    expect_equal(
        "bot.setup.exists",
        match ~= nil,
        true)
    if match == nil then
        return
    end
    local draw_ok =
        Match_SetupDrawRosters(match)
    expect_equal("bot.setup.draw", draw_ok, true)
    local own_before =
        Match_CanonicalSerialize(
            match.setup.rosters.own)
    local roster_ok, roster_payload =
        Match_BotPrepareRoster(match)
    expect_equal(
        "bot.setup.roster_ok",
        roster_ok,
        true)
    expect_equal(
        "bot.setup.roster_payload",
        type(roster_payload),
        "table")
    expect_equal(
        "bot.setup.own_untouched",
        Match_CanonicalSerialize(
            match.setup.rosters.own),
        own_before)
    expect_equal(
        "bot.setup.replacement_limit",
        match.setup.enemy_replacements_used
            <= match.config.bot_policy
                .max_replacements,
        true)
    local enemy_seen = {}
    for index = 1,
            #match.setup.rosters.enemy do
        local hero_id =
            match.setup.rosters.enemy[index]
        expect_equal(
            "bot.setup.enemy_valid." .. index,
            match.config.hero_by_id[hero_id]
                ~= nil,
            true)
        expect_equal(
            "bot.setup.enemy_unique." .. index,
            enemy_seen[hero_id],
            nil)
        enemy_seen[hero_id] = true
    end

    local confirm_ok =
        Match_SetupConfirmRoster(match)
    expect_equal(
        "bot.setup.confirm_roster",
        confirm_ok,
        true)
    local build_ok =
        Match_SetupBuildPassiveCandidates(
            match, {})
    expect_equal(
        "bot.setup.build_passives",
        build_ok,
        true)
    local enemy_passive_ok =
        Match_SetupAutoAssignPassives(
            match, "enemy")
    expect_equal(
        "bot.setup.enemy_passives",
        enemy_passive_ok,
        true)
    local passive_confirm_ok =
        Match_SetupConfirmPassives(match)
    expect_equal(
        "bot.setup.confirm_passives",
        passive_confirm_ok,
        true)
    local begin_ok =
        Match_BeginRound(match)
    expect_equal(
        "bot.setup.begin_round",
        begin_ok,
        true)

    local hidden, hidden_error =
        Match_GetSnapshot(match, "own")
    expect_equal(
        "bot.hidden.error",
        hidden_error,
        nil)
    expect_equal(
        "bot.hidden.flag",
        hidden.sides.enemy.hidden,
        true)
    expect_equal(
        "bot.hidden.heroes",
        #hidden.sides.enemy.heroes,
        0)
    expect_equal(
        "bot.hidden.formation",
        hidden.sides.enemy.formation_id,
        0)
    expect_equal(
        "bot.hidden.slot1",
        hidden.sides.enemy.slots[1].hero_id,
        0)
    expect_equal(
        "bot.hidden.passives",
        #hidden.setup.passive.enemy
            .candidate_ids,
        0)
    local invalid_snapshot, invalid_error =
        Match_GetSnapshot(match, "spectator")
    expect_equal(
        "bot.hidden.invalid_snapshot",
        invalid_snapshot,
        nil)
    expect_equal(
        "bot.hidden.invalid_error",
        invalid_error,
        "viewer_side_invalid")

    local enemy_ready_ok, enemy_ready_payload =
        Match_BotPrepareRound(
            match, "enemy")
    expect_equal(
        "bot.round.enemy_ok",
        enemy_ready_ok,
        true)
    expect_equal(
        "bot.round.enemy_payload",
        type(enemy_ready_payload),
        "table")
    expect_equal(
        "bot.round.enemy_ready",
        match.sides.enemy.ready,
        true)
    expect_equal(
        "bot.round.still_prep",
        match.phase,
        "round_prep")
    local own_ready_ok =
        Match_BotPrepareRound(
            match, "own")
    expect_equal(
        "bot.round.own_ok",
        own_ready_ok,
        true)
    expect_equal(
        "bot.round.combat",
        match.phase,
        "round_combat")
    local revealed =
        Match_GetSnapshot(match, "own")
    expect_equal(
        "bot.reveal.heroes",
        #revealed.sides.enemy.heroes,
        6)
    expect_equal(
        "bot.reveal.slot1",
        revealed.sides.enemy
            .slots[1].hero_id ~= 0,
        true)
    expect_equal(
        "bot.reveal.formation",
        revealed.sides.enemy
            .formation_id ~= 0,
        true)

    match.round_elapsed_ms =
        match.config.bot_policy
            .retreat_after_ms
    match.bot.next_retreat_check_ms =
        match.round_elapsed_ms
    local enemy_side = match.sides.enemy
    for slot_index = 1, 3 do
        local slot =
            enemy_side.slots[slot_index]
        enemy_side.reserve_troops =
            enemy_side.reserve_troops
                + slot.troop_count
        slot.troop_count = 0
        slot.troop_hp_fp = 0
        local hero =
            enemy_side.hero_by_id[
                slot.hero_id]
        hero.hp_fp = math.max(
            1,
            math.floor(
                hero.max_hp_fp / 10))
    end
    local should_retreat, retreat_details =
        Match_BotShouldRetreat(
            match, "enemy")
    expect_equal(
        "bot.retreat.should",
        should_retreat,
        true)
    expect_equal(
        "bot.retreat.reason",
        retreat_details.reason,
        "power_below_threshold")
    local sample_one_ok, sample_one =
        Match_BotCombatTick(match)
    expect_equal(
        "bot.retreat.sample1_ok",
        sample_one_ok,
        true)
    expect_equal(
        "bot.retreat.sample1_request",
        sample_one.requested,
        false)
    match.round_elapsed_ms =
        match.round_elapsed_ms
            + match.config.bot_policy
                .retreat_check_ms
    local sample_two_ok, sample_two =
        Match_BotCombatTick(match)
    expect_equal(
        "bot.retreat.sample2_ok",
        sample_two_ok,
        true)
    expect_equal(
        "bot.retreat.sample2_request",
        sample_two.requested,
        true)
    expect_equal(
        "bot.retreat.pending",
        match.pending_retreat.enemy
            ~= nil,
        true)
    local invariant_ok, invariant_error =
        Match_AssertInvariants(match)
    expect_equal(
        "bot.retreat.invariant",
        invariant_ok,
        true)
    expect_equal(
        "bot.retreat.invariant_error",
        invariant_error,
        nil)
    local retreat_step_ok,
        retreat_step_payload =
        Match_Step(match)
    expect_equal(
        "bot.retreat.step_ok",
        retreat_step_ok,
        true)
    expect_equal(
        "bot.retreat.step_payload",
        type(retreat_step_payload),
        "table")
    expect_equal(
        "bot.retreat.step_phase",
        match.phase,
        "round_siege")
    expect_equal(
        "bot.retreat.siege_attacker",
        match.siege.attacker_side,
        "own")
    local bot_requested = false
    local retreat_applied = false
    local siege_started = false
    for event_index = 1,
            #match.events do
        local event =
            match.events[event_index]
        if event.kind
                == "bot.combat_sample"
                and event.payload.requested then
            bot_requested = true
        elseif event.kind
                == "retreat.applied"
                and event.side == "enemy" then
            retreat_applied = true
        elseif event.kind
                == "siege.started"
                and event.side == "own" then
            siege_started = true
        end
    end
    expect_equal(
        "bot.retreat.event_requested",
        bot_requested,
        true)
    expect_equal(
        "bot.retreat.event_applied",
        retreat_applied,
        true)
    expect_equal(
        "bot.retreat.event_siege",
        siege_started,
        true)
end

local function run_model_tests()
    if Match_Create == nil
            or Match_CloneForMutation == nil
            or Match_AssignHero == nil
            or Match_UnassignHero == nil
            or Match_ReplaceHero == nil
            or Match_SetSlotTroops == nil
            or Match_GetSnapshot == nil
            or Match_AssertInvariants == nil then
        return
    end

    expect_equal("math.floor_bp", Match_FloorMulBp(101, 5000), 50)
    expect_equal("math.ceil_div.zero", Match_CeilDiv(0, 7), 0)
    expect_equal("math.ceil_div", Match_CeilDiv(8, 7), 2)
    expect_equal("math.clamp.low", Match_Clamp(-1, 0, 10), 0)
    expect_equal("math.clamp.mid", Match_Clamp(6, 0, 10), 6)
    expect_equal("math.clamp.high", Match_Clamp(11, 0, 10), 10)

    local match = create_model_fixture()
    if match == nil then
        return
    end

    expect_equal("model.attack_seq.initial", match.attack_seq, 0)
    expect_equal("model.projectile_seq.initial", match.projectile_seq, 0)
    expect_equal("model.pulse_seq.initial", match.pulse_seq, 0)
    expect_equal("model.projectiles.initial", #match.projectiles, 0)
    local initial_slot = match.sides.own.slots[1]
    expect_equal(
        "model.slot.prep_facing",
        initial_slot.facing_semantic,
        "idle_down")
    expect_equal(
        "model.slot.hero_attack_initial",
        initial_slot.hero_attack,
        nil)
    expect_equal(
        "model.slot.hero_ready_initial",
        initial_slot.hero_next_ready_time_ms,
        0)
    expect_equal(
        "model.slot.troop_pulse_initial",
        initial_slot.troop_pulse_id,
        0)

    local lifecycle_match = create_model_fixture()
    if lifecycle_match ~= nil then
        local lifecycle_ok = Match_AssignHero(
            lifecycle_match, "own", 1, 1, 100)
        expect_equal("model.lifecycle.assign", lifecycle_ok, true)
        local lifecycle_slot = lifecycle_match.sides.own.slots[1]
        lifecycle_match.attack_seq = 1
        lifecycle_slot.hero_attack = {
            attack_id = 1,
            target_entity_id = 2001,
            semantic = "attack",
            start_time_ms = 0,
            hit_due_time_ms = 400,
            finish_due_time_ms = 800,
            next_ready_time_ms = 1200,
            hit_resolved = true,
            projectile_id = 1,
            speed_bp = 10000,
        }
        lifecycle_slot.hero_next_ready_time_ms = 1200
        lifecycle_match.projectile_seq = 1
        lifecycle_match.projectiles = {
            {
                projectile_id = 1,
                attack_id = 1,
                source_side = "own",
                source_slot = 1,
                source_entity_id = 1001,
                target_side = "enemy",
                target_slot = 1,
                target_entity_id = 2001,
                launch_time_ms = 400,
                arrival_time_ms = 600,
                projectile_key = "",
                pending_commands = { { kind = "normal_damage" } },
                resolving = false,
            },
        }
        local lifecycle_invariant, lifecycle_error =
            Match_AssertInvariants(lifecycle_match)
        expect_equal(
            "model.lifecycle.invariant",
            lifecycle_invariant,
            true)
        expect_equal(
            "model.lifecycle.invariant_error",
            lifecycle_error,
            nil)
        local lifecycle_snapshot, lifecycle_snapshot_error =
            Match_GetSnapshot(lifecycle_match)
        expect_equal(
            "model.lifecycle.snapshot_error",
            lifecycle_snapshot_error,
            nil)
        expect_equal(
            "model.lifecycle.snapshot_attack_visible",
            lifecycle_snapshot.sides.own.slots[1]
                .hero_attack.attack_id,
            1)
        expect_equal(
            "model.lifecycle.snapshot_commands_hidden",
            lifecycle_snapshot.projectiles[1]
                .pending_commands,
            nil)
    end

    local original_event_count =
        #match.events
    local mutation_clone =
        Match_CloneForMutation(match)
    expect_equal(
        "mutation_clone.config_shared",
        mutation_clone.config
            == match.config,
        true)
    expect_equal(
        "mutation_clone.side_isolated",
        mutation_clone.sides
            ~= match.sides,
        true)
    mutation_clone.sides.own.reserve_troops =
        mutation_clone.sides.own
            .reserve_troops - 1
    expect_equal(
        "mutation_clone.state_isolated",
        match.sides.own.reserve_troops,
        1000)
    mutation_clone.events[
        #mutation_clone.events + 1] = {
        kind = "clone_test",
    }
    expect_equal(
        "mutation_clone.events_isolated",
        #match.events,
        original_event_count)
    local event_outer =
        Match_CloneForMutation(match)
    event_outer.events[
        #event_outer.events + 1] = {
        kind = "outer_commit",
    }
    local event_inner =
        Match_CloneForMutation(event_outer)
    event_inner.events[
        #event_inner.events + 1] = {
        kind = "inner_commit",
    }
    Match_ReplaceTableContents(
        event_outer, event_inner)
    expect_equal(
        "mutation_clone.nested_pending",
        #event_outer.events,
        2)
    expect_equal(
        "mutation_clone.nested_source_untouched",
        #match.events,
        original_event_count)
    Match_ReplaceTableContents(
        match, event_outer)
    expect_equal(
        "mutation_clone.events_committed",
        #match.events,
        original_event_count + 2)
    expect_equal(
        "mutation_clone.events_commit_order_outer",
        match.events[
            original_event_count + 1].kind,
        "outer_commit")
    expect_equal(
        "mutation_clone.events_commit_order_inner",
        match.events[
            original_event_count + 2].kind,
        "inner_commit")

    local ok, payload = Match_AssignHero(match, "own", 1, 1, 100)
    expect_equal("assign.ok", ok, true)
    expect_equal("assign.payload", type(payload), "table")
    expect_equal("assign.reserve", match.sides.own.reserve_troops, 900)
    expect_equal("assign.troops", match.sides.own.slots[1].troop_count, 100)
    expect_equal("assign.hero_link", match.sides.own.hero_by_id[1].active_slot, 1)

    ok, payload = Match_ReplaceHero(match, "own", 1, 4)
    expect_equal("replace.ok", ok, true)
    expect_equal("replace.payload", type(payload), "table")
    expect_equal("replace.hero", match.sides.own.slots[1].hero_id, 4)
    expect_equal("replace.troops", match.sides.own.slots[1].troop_count, 100)
    expect_equal("replace.type", match.sides.own.slots[1].troop_type, 4)
    expect_equal("replace.old_link", match.sides.own.hero_by_id[1].active_slot, 0)
    expect_equal("replace.new_link", match.sides.own.hero_by_id[4].active_slot, 1)

    ok, payload = Match_SetSlotTroops(match, "own", 1, 55)
    expect_equal("set_troops.reduce.ok", ok, true)
    expect_equal("set_troops.reduce.delta", payload.delta, -45)
    expect_equal("set_troops.reduce.reserve", match.sides.own.reserve_troops, 945)
    expect_equal("set_troops.reduce.count", match.sides.own.slots[1].troop_count, 55)

    ok, payload = Match_SetSlotTroops(match, "own", 1, 100)
    expect_equal("set_troops.increase.ok", ok, true)
    expect_equal("set_troops.increase.delta", payload.delta, 45)
    expect_equal("set_troops.increase.reserve", match.sides.own.reserve_troops, 900)

    ok, payload = Match_UnassignHero(match, "own", 1)
    expect_equal("unassign.ok", ok, true)
    expect_equal("unassign.payload", type(payload), "table")
    expect_equal("unassign.reserve", match.sides.own.reserve_troops, 1000)
    expect_equal("unassign.hero", match.sides.own.slots[1].hero_id, 0)
    expect_equal("unassign.type", match.sides.own.slots[1].troop_type, 0)
    expect_equal("unassign.troops", match.sides.own.slots[1].troop_count, 0)
    expect_equal("unassign.troop_hp", match.sides.own.slots[1].troop_hp_fp, 0)

    local invariant_ok, invariant_error = Match_AssertInvariants(match)
    expect_equal("model.invariant.ok", invariant_ok, true)
    expect_equal("model.invariant.error", invariant_error, nil)

    local outside_match = Match_Create(
        1, setup_full_hero_pool())
    local outside_ok, outside_error = Match_AssignHero(
        outside_match, "own", 1, 1, 100)
    expect_error(
        "reject.outside_prep",
        outside_ok,
        outside_error,
        "phase_not_round_prep")

    local reject_match = create_model_fixture()
    local reject_ok, reject_error = Match_AssignHero(
        reject_match, "other", 1, 1, 100)
    expect_error(
        "reject.side",
        reject_ok,
        reject_error,
        "side_invalid")
    reject_ok, reject_error = Match_AssignHero(
        reject_match, "own", 0, 1, 100)
    expect_error(
        "reject.slot",
        reject_ok,
        reject_error,
        "slot_invalid")
    reject_ok, reject_error = Match_AssignHero(
        reject_match, "own", 1, 99, 100)
    expect_error(
        "reject.hero",
        reject_ok,
        reject_error,
        "hero_invalid")
    reject_ok, reject_error = Match_AssignHero(
        reject_match, "own", 1, 1, 101)
    expect_error(
        "reject.over_cap",
        reject_ok,
        reject_error,
        "troop_cap_exceeded")

    reject_ok = Match_AssignHero(reject_match, "own", 1, 1, 100)
    expect_equal("reject.setup_assign", reject_ok, true)
    reject_ok, reject_error = Match_AssignHero(
        reject_match, "own", 2, 1, 100)
    expect_error(
        "reject.duplicate_hero",
        reject_ok,
        reject_error,
        "hero_already_active")
    reject_ok, reject_error = Match_ReplaceHero(
        reject_match, "own", 1, 1)
    expect_error(
        "reject.same_replace",
        reject_ok,
        reject_error,
        "hero_already_active")
    reject_ok, reject_error = Match_SetSlotTroops(
        reject_match, "own", 2, 50)
    expect_error(
        "reject.empty_slot_troops",
        reject_ok,
        reject_error,
        "slot_empty")

    local dead_match = create_model_fixture()
    dead_match.sides.own.hero_by_id[2].hp_fp = 0
    dead_match.sides.own.hero_by_id[2].alive = false
    reject_ok, reject_error = Match_AssignHero(
        dead_match, "own", 1, 2, 100)
    expect_error(
        "reject.dead_hero",
        reject_ok,
        reject_error,
        "hero_dead")

    local reserve_match = create_model_fixture()
    reserve_match.sides.own.reserve_troops = 50
    reserve_match.sides.own.permanent_troop_loss = 950
    reject_ok, reject_error = Match_AssignHero(
        reserve_match, "own", 1, 1, 100)
    expect_error(
        "reject.insufficient_reserve",
        reject_ok,
        reject_error,
        "troop_reserve_insufficient")
    invariant_ok, invariant_error = Match_AssertInvariants(reserve_match)
    expect_equal("reserve_fixture.invariant.ok", invariant_ok, true)
    expect_equal("reserve_fixture.invariant.error", invariant_error, nil)

    local snapshot, snapshot_error = Match_GetSnapshot(reject_match)
    expect_equal("snapshot.error", snapshot_error, nil)
    expect_equal("snapshot.config_omitted", snapshot.config, nil)
    expect_equal(
        "snapshot.hero_index_omitted",
        snapshot.sides.own.hero_by_id,
        nil)
    snapshot.sides.own.reserve_troops = -1
    expect_equal(
        "snapshot.deep_copy",
        reject_match.sides.own.reserve_troops,
        900)
    expect_equal(
        "snapshot.canonical_order",
        Match_CanonicalSerialize({ z = 1, a = 2 }),
        '{"a":2,"z":1}')

    local broken = Match_DeepCopy(reject_match)
    broken.sides.own.reserve_troops = broken.sides.own.reserve_troops - 1
    invariant_ok, invariant_error = Match_AssertInvariants(broken)
    expect_equal("invariant.reject.ok", invariant_ok, false)
    expect_equal(
        "invariant.reject.error",
        invariant_error,
        "invariant_troop_total:own")
end

local function create_damage_fixture(troop_count)
    local roster = { 1, 2, 3, 4, 5, 6 }
    local match, create_error = create_ready_fixture(
        20260802, roster, roster)
    expect_equal("damage_fixture.create_error", create_error, nil)
    if match == nil then
        return nil
    end
    match.phase = "round_prep"
    local assign_ok, assign_payload = Match_AssignHero(
        match, "enemy", 1, 1, troop_count)
    expect_equal("damage_fixture.assign_ok", assign_ok, true)
    expect_equal("damage_fixture.assign_payload", type(assign_payload), "table")
    match.phase = "round_combat"
    return match
end

local function apply_damage_command(match, command)
    command.seq = command.seq or 1
    command.source_side = command.source_side or "own"
    command.source_slot = command.source_slot or 1
    command.target_side = command.target_side or "enemy"
    command.target_slot = command.target_slot or 1
    local ok, result = Match_ApplyCommandToWorkingState(
        match, command, {
            camp_damage_sources = { own = false, enemy = false },
            camp_destroyed = { own = false, enemy = false },
        })
    expect_equal("damage_command." .. command.kind .. ".ok", ok, true)
    expect_equal(
        "damage_command." .. command.kind .. ".result",
        type(result),
        "table")
    return result
end

local function run_damage_tests()
    if Match_ApplyCommandToWorkingState == nil
            or Match_NormalDpsFp == nil
            or Match_GetOutputBonusBp == nil
            or Match_GetSupportFactorBp == nil then
        return
    end

    local normal = create_damage_fixture(100)
    expect_equal("damage.dps_full", Match_NormalDpsFp(normal, "enemy", 1), 5400)
    local normal_hero = normal.sides.enemy.hero_by_id[1]
    local normal_slot = normal.sides.enemy.slots[1]
    local normal_result = apply_damage_command(normal, {
        kind = "normal_damage",
        amount_fp = 10000,
        source_kind = "unit",
    })
    expect_equal("damage.normal.soldier_branch", normal_result.soldier_branch_fp, 8000)
    expect_equal("damage.normal.hero_branch", normal_result.hero_branch_fp, 2000)
    expect_equal("damage.normal.soldier_applied", normal_result.soldier_applied_fp, 8000)
    expect_equal("damage.normal.hero_applied", normal_result.hero_applied_fp, 2000)
    expect_equal("damage.normal.hero_hp", normal_hero.hp_fp, 24000)
    expect_equal("damage.normal.troop_hp", normal_slot.troop_hp_fp, 54000)

    local zero = create_damage_fixture(0)
    local zero_hero = zero.sides.enemy.hero_by_id[1]
    local zero_result = apply_damage_command(zero, {
        kind = "normal_damage",
        amount_fp = 10000,
        source_kind = "unit",
    })
    expect_equal("damage.zero.soldier_branch", zero_result.soldier_branch_fp, 0)
    expect_equal("damage.zero.hero_branch", zero_result.hero_branch_fp, 10000)
    expect_equal("damage.zero.hero_hp", zero_hero.hp_fp, 16000)

    local shielded = create_damage_fixture(100)
    local shielded_hero = shielded.sides.enemy.hero_by_id[1]
    local shielded_slot = shielded.sides.enemy.slots[1]
    shielded_slot.squad_shield_fp = 3000
    local shielded_result = apply_damage_command(shielded, {
        kind = "normal_damage",
        amount_fp = 10000,
        source_kind = "unit",
    })
    expect_equal("damage.shield.absorbed", shielded_result.squad_absorbed_fp, 3000)
    expect_equal("damage.shield.soldier_branch", shielded_result.soldier_branch_fp, 5600)
    expect_equal("damage.shield.hero_branch", shielded_result.hero_branch_fp, 1400)
    expect_equal("damage.shield.hero_hp", shielded_hero.hp_fp, 24600)
    expect_equal("damage.shield.remaining", shielded_slot.squad_shield_fp, 0)

    local overflow = create_damage_fixture(2)
    local overflow_hero = overflow.sides.enemy.hero_by_id[1]
    local overflow_slot = overflow.sides.enemy.slots[1]
    overflow_slot.troop_hp_fp = 1000
    local overflow_result = apply_damage_command(overflow, {
        kind = "normal_damage",
        amount_fp = 10000,
        source_kind = "unit",
    })
    expect_equal("damage.overflow.soldier_applied", overflow_result.soldier_applied_fp, 1000)
    expect_equal("damage.overflow.value", overflow_result.soldier_overflow_fp, 7000)
    expect_equal("damage.overflow.hero_branch", overflow_result.hero_branch_fp, 9000)
    expect_equal("damage.overflow.hero_hp", overflow_hero.hp_fp, 17000)
    expect_equal("damage.overflow.troop_count", overflow_slot.troop_count, 0)
    expect_equal("damage.overflow.permanent_loss", overflow.sides.enemy.permanent_troop_loss, 2)

    local direct = create_damage_fixture(100)
    local direct_hero = direct.sides.enemy.hero_by_id[1]
    local direct_slot = direct.sides.enemy.slots[1]
    direct_slot.squad_shield_fp = 5000
    direct_slot.hero_shield_fp = 3000
    direct_slot.hero_mitigation_bp = 2500
    local direct_result = apply_damage_command(direct, {
        kind = "direct_hero_damage",
        amount_fp = 10000,
        execute = false,
    })
    expect_equal("damage.direct.cap", direct_result.cap_fp, 3120)
    expect_equal("damage.direct.capped_input", direct_result.capped_input_fp, 3120)
    expect_equal("damage.direct.hero_shield", direct_result.hero_shield_absorbed_fp, 3000)
    expect_equal("damage.direct.applied", direct_result.hero_applied_fp, 90)
    expect_equal("damage.direct.hero_hp", direct_hero.hp_fp, 25910)
    expect_equal("damage.direct.squad_ignored", direct_slot.squad_shield_fp, 5000)
    expect_equal("damage.direct.troops_ignored", direct_slot.troop_count, 100)

    local death = create_damage_fixture(55)
    local death_result = apply_damage_command(death, {
        kind = "direct_hero_damage",
        amount_fp = 50000,
        execute = true,
    })
    expect_equal("damage.death.present", type(death_result.death), "table")
    expect_equal("damage.death.troop_lost", death_result.death.troop_lost, 28)
    expect_equal("damage.death.troop_returned", death_result.death.troop_returned, 27)
    expect_equal("damage.death.reserve", death.sides.enemy.reserve_troops, 972)
    expect_equal("damage.death.permanent_loss", death.sides.enemy.permanent_troop_loss, 28)
    expect_equal("damage.death.slot_clear", death.sides.enemy.slots[1].hero_id, 0)
    expect_equal("damage.death.hero_alive", death.sides.enemy.hero_by_id[1].alive, false)
    local death_invariant_ok, death_invariant_error =
        Match_AssertInvariants(death)
    expect_equal("damage.death.invariant_ok", death_invariant_ok, true)
    expect_equal("damage.death.invariant_error", death_invariant_error, nil)

    local overtime = create_damage_fixture(100)
    overtime.round_elapsed_ms = 34999
    expect_equal("overtime.output.34999", Match_GetOutputBonusBp(overtime), 0)
    overtime.round_elapsed_ms = 35000
    expect_equal("overtime.output.35000", Match_GetOutputBonusBp(overtime), 0)
    overtime.round_elapsed_ms = 36000
    expect_equal("overtime.output.36000", Match_GetOutputBonusBp(overtime), 750)
    expect_equal("overtime.support.36000", Match_GetSupportFactorBp(overtime), 9500)
    overtime.round_elapsed_ms = 45000
    expect_equal("overtime.output.45000", Match_GetOutputBonusBp(overtime), 7500)
    expect_equal("overtime.support.45000", Match_GetSupportFactorBp(overtime), 5000)

    overtime.round_elapsed_ms = 36000
    local support_slot = overtime.sides.enemy.slots[1]
    apply_damage_command(overtime, {
        kind = "grant_squad_shield",
        amount_fp = 10000,
    })
    expect_equal("support.squad.36000", support_slot.squad_shield_fp, 9500)
    overtime.round_elapsed_ms = 45000
    apply_damage_command(overtime, {
        kind = "grant_hero_shield",
        amount_fp = 10000,
    })
    expect_equal("support.hero.45000", support_slot.hero_shield_fp, 5000)
    local support_hero = overtime.sides.enemy.hero_by_id[1]
    support_hero.hp_fp = support_hero.hp_fp - 8000
    apply_damage_command(overtime, {
        kind = "heal_hero",
        amount_fp = 10000,
    })
    expect_equal("support.heal.45000", support_hero.hp_fp, 23000)

    local camp = create_damage_fixture(0)
    local camp_instance = camp.sides.enemy.fortifications.camp
    local camp_context = {
        camp_damage_sources = { own = false, enemy = false },
        camp_destroyed = { own = false, enemy = false },
    }
    local camp_ok, camp_result = Match_ApplyCommandToWorkingState(
        camp,
        {
            seq = 1,
            kind = "camp_damage",
            source_side = "own",
            source_slot = 1,
            target_side = "enemy",
            target_slot = 0,
            amount_fp = 25000,
        },
        camp_context)
    expect_equal("damage.camp.ok", camp_ok, true)
    expect_equal("damage.camp.applied", camp_result.applied_fp, 25000)
    expect_equal("damage.camp.remaining", camp_instance.hp_fp, 75000)
    expect_equal(
        "damage.camp.shared.c2",
        camp.sides.enemy.fortifications.camp_cells[2],
        camp_instance)
    expect_equal(
        "damage.camp.shared.c3",
        camp.sides.enemy.fortifications.camp_cells[3],
        camp_instance)
    expect_equal(
        "damage.camp.shared.c4",
        camp.sides.enemy.fortifications.camp_cells[4],
        camp_instance)
end

local function mark_heroes_dead(side, hero_ids)
    for index = 1, #hero_ids do
        local hero = side.hero_by_id[hero_ids[index]]
        hero.hp_fp = 0
        hero.alive = false
        hero.active_slot = 0
    end
end

local function create_runtime_fixture(
        name,
        own_active,
        enemy_active,
        own_dead,
        enemy_dead,
        own_troops,
        enemy_troops)
    local roster = { 1, 2, 3, 4, 5, 6 }
    local match, create_error = create_ready_fixture(
        20260802, roster, roster)
    expect_equal(name .. ".create_error", create_error, nil)
    if match == nil then
        return nil
    end
    mark_heroes_dead(match.sides.own, own_dead or {})
    mark_heroes_dead(match.sides.enemy, enemy_dead or {})

    local begin_ok, begin_payload = Match_BeginRound(match)
    expect_equal(name .. ".begin_ok", begin_ok, true)
    expect_equal(name .. ".begin_payload", type(begin_payload), "table")
    if not begin_ok then
        return nil
    end

    for index = 1, #own_active do
        local troop_count = own_troops and own_troops[index] or 100
        local assign_ok, assign_payload = Match_AssignHero(
            match, "own", index, own_active[index], troop_count)
        expect_equal(name .. ".own_assign." .. index, assign_ok, true)
        expect_equal(
            name .. ".own_payload." .. index,
            type(assign_payload),
            "table")
    end
    for index = 1, #enemy_active do
        local troop_count = enemy_troops and enemy_troops[index] or 100
        local assign_ok, assign_payload = Match_AssignHero(
            match, "enemy", index, enemy_active[index], troop_count)
        expect_equal(name .. ".enemy_assign." .. index, assign_ok, true)
        expect_equal(
            name .. ".enemy_payload." .. index,
            type(assign_payload),
            "table")
    end

    local lock_ok, lock_payload = Match_LockRound(match)
    expect_equal(name .. ".lock_ok", lock_ok, true)
    expect_equal(name .. ".lock_payload", type(lock_payload), "table")
    if not lock_ok then
        return nil
    end
    return match
end

local function direct_kill_command(
        seq, source_side, source_slot, target_side, target_slot)
    return {
        seq = seq,
        kind = "direct_hero_damage",
        source_side = source_side,
        source_slot = source_slot,
        source_kind = "unit",
        target_side = target_side,
        target_slot = target_slot,
        amount_fp = 100000,
        execute = true,
    }
end

local function normal_command(
        seq, source_side, source_slot, target_side, target_slot, amount_fp)
    return {
        seq = seq,
        kind = "normal_damage",
        source_side = source_side,
        source_slot = source_slot,
        source_kind = "unit",
        target_side = target_side,
        target_slot = target_slot,
        amount_fp = amount_fp,
    }
end

local function run_runtime_tests()
    if Match_ApplyEventBatch == nil
            or Match_AdvanceClock == nil
            or Match_GetEventTrace == nil
            or Match_DetermineLossResult == nil then
        return
    end

    local clock, clock_error = create_ready_fixture(
        20260802,
        { 1, 2, 3, 4, 5, 6 },
        { 1, 2, 3, 4, 5, 6 })
    expect_equal("runtime.clock.create_error", clock_error, nil)
    local clock_ok, clock_payload = Match_AdvanceClock(clock, 30000)
    expect_equal("runtime.clock.created_ok", clock_ok, true)
    expect_equal("runtime.clock.created_payload", type(clock_payload), "table")
    expect_equal(
        "runtime.clock.created_phase",
        clock.phase,
        "scene_loading")
    expect_equal("runtime.clock.created_global", clock.global_elapsed_ms, 30000)
    expect_equal("runtime.clock.created_round", clock.round_elapsed_ms, 0)
    expect_equal("runtime.clock.begin", Match_BeginRound(clock), true)
    clock_ok, clock_payload = Match_AdvanceClock(clock, 9999)
    expect_equal("runtime.clock.prep_ok", clock_ok, true)
    expect_equal("runtime.clock.prep_payload", type(clock_payload), "table")
    expect_equal("runtime.clock.prep_phase", clock.phase, "round_prep")
    expect_equal("runtime.clock.prep_global", clock.global_elapsed_ms, 39999)
    expect_equal("runtime.clock.prep_round", clock.round_elapsed_ms, 0)
    local prep_command_ok, prep_command_error = Match_ApplyEventBatch(
        clock,
        clock.last_batch_id + 1,
        0,
        {
            normal_command(1, "own", 1, "enemy", 1, 1000),
        })
    expect_error(
        "runtime.clock.prep_command",
        prep_command_ok,
        prep_command_error,
        "phase_not_command_phase")

    local prematch_timeout = Match_Create(
        20260802, setup_full_hero_pool())
    local prematch_timeout_ok = Match_AdvanceClock(
        prematch_timeout, 360000)
    expect_equal(
        "runtime.clock.prematch_timeout_ok",
        prematch_timeout_ok,
        true)
    expect_equal(
        "runtime.clock.prematch_timeout_phase",
        prematch_timeout.phase,
        "match_end")
    expect_equal(
        "runtime.clock.prematch_timeout_reason",
        prematch_timeout.result.reason,
        "global_timeout")
    expect_equal(
        "runtime.clock.prematch_timeout_winner",
        prematch_timeout.result.winner,
        "draw")

    local phase = create_runtime_fixture(
        "runtime.phase",
        { 1, 2, 3 },
        { 1, 2, 3 })
    expect_equal("runtime.phase.combat", phase.phase, "round_combat")
    local reverse_ok, reverse_error = Match_BeginRound(phase)
    expect_error(
        "runtime.reject.begin_from_combat",
        reverse_ok,
        reverse_error,
        "phase_cannot_begin_round")
    local resolve_ok, resolve_payload = Match_ResolveRound(
        phase, "manual")
    expect_equal("runtime.resolve.ok", resolve_ok, true)
    expect_equal("runtime.resolve.payload", type(resolve_payload), "table")
    expect_equal("runtime.resolve.phase", phase.phase, "round_resolve")
    local next_ok, next_payload = Match_BeginRound(phase)
    expect_equal("runtime.next.ok", next_ok, true)
    expect_equal("runtime.next.payload", type(next_payload), "table")
    expect_equal("runtime.next.phase", phase.phase, "round_prep")
    reverse_ok, reverse_error = Match_ResolveRound(phase, "manual")
    expect_error(
        "runtime.reject.resolve_from_prep",
        reverse_ok,
        reverse_error,
        "phase_not_round_combat")

    local atomic = create_runtime_fixture(
        "runtime.atomic",
        { 1, 2, 3 },
        { 1, 2, 3 })
    local atomic_before = Match_CanonicalSerialize(
        Match_GetSnapshot(atomic))
    local atomic_ok, atomic_error = Match_ApplyEventBatch(
        atomic,
        1,
        1000,
        {
            normal_command(1, "own", 1, "enemy", 1, 1000),
            normal_command(3, "enemy", 1, "own", 1, 1000),
        })
    expect_error(
        "runtime.atomic.invalid",
        atomic_ok,
        atomic_error,
        "command_seq_invalid:2")
    local atomic_after = Match_CanonicalSerialize(
        Match_GetSnapshot(atomic))
    expect_equal("runtime.atomic.snapshot", atomic_after, atomic_before)
    expect_equal("runtime.atomic.batch_id", atomic.last_batch_id, 0)

    local empty_ok, empty_payload = Match_ApplyEventBatch(
        atomic, 1, 0, {})
    expect_equal("runtime.empty.ok", empty_ok, true)
    expect_equal("runtime.empty.payload", type(empty_payload), "table")
    local duplicate_before = Match_CanonicalSerialize(
        Match_GetSnapshot(atomic))
    local duplicate_ok, duplicate_error = Match_ApplyEventBatch(
        atomic, 1, 0, {})
    expect_error(
        "runtime.duplicate",
        duplicate_ok,
        duplicate_error,
        "batch_id_not_increasing")
    expect_equal(
        "runtime.duplicate.snapshot",
        Match_CanonicalSerialize(Match_GetSnapshot(atomic)),
        duplicate_before)

    local one_dead = create_runtime_fixture(
        "runtime.one_all_dead",
        { 4, 5, 6 },
        { 1, 2, 3 },
        { 1, 2, 3 },
        {})
    local one_dead_ok, one_dead_payload = Match_ApplyEventBatch(
        one_dead,
        1,
        0,
        {
            direct_kill_command(1, "enemy", 1, "own", 1),
            direct_kill_command(2, "enemy", 2, "own", 2),
            direct_kill_command(3, "enemy", 3, "own", 3),
        })
    expect_equal("runtime.one_all_dead.ok", one_dead_ok, true)
    expect_equal("runtime.one_all_dead.payload", type(one_dead_payload), "table")
    expect_equal("runtime.one_all_dead.phase", one_dead.phase, "match_end")
    expect_equal("runtime.one_all_dead.winner", one_dead.result.winner, "enemy")
    expect_equal(
        "runtime.one_all_dead.reason",
        one_dead.result.reason,
        "all_heroes_dead")

    local mutual_dead = create_runtime_fixture(
        "runtime.mutual_all_dead",
        { 4, 5, 6 },
        { 4, 5, 6 },
        { 1, 2, 3 },
        { 1, 2, 3 })
    local mutual_commands = {
        direct_kill_command(1, "enemy", 1, "own", 1),
        direct_kill_command(2, "own", 1, "enemy", 1),
        direct_kill_command(3, "enemy", 2, "own", 2),
        direct_kill_command(4, "own", 2, "enemy", 2),
        direct_kill_command(5, "enemy", 3, "own", 3),
        direct_kill_command(6, "own", 3, "enemy", 3),
    }
    local mutual_ok = Match_ApplyEventBatch(
        mutual_dead, 1, 0, mutual_commands)
    expect_equal("runtime.mutual_all_dead.ok", mutual_ok, true)
    expect_equal("runtime.mutual_all_dead.phase", mutual_dead.phase, "match_end")
    expect_equal("runtime.mutual_all_dead.winner", mutual_dead.result.winner, "draw")
    expect_equal(
        "runtime.mutual_all_dead.reason",
        mutual_dead.result.reason,
        "mutual_hero_elimination")

    local active_draw = create_runtime_fixture(
        "runtime.active_draw",
        { 1, 2, 3 },
        { 1, 2, 3 })
    local active_draw_commands = {
        direct_kill_command(1, "enemy", 1, "own", 1),
        direct_kill_command(2, "own", 1, "enemy", 1),
        direct_kill_command(3, "enemy", 2, "own", 2),
        direct_kill_command(4, "own", 2, "enemy", 2),
        direct_kill_command(5, "enemy", 3, "own", 3),
        direct_kill_command(6, "own", 3, "enemy", 3),
    }
    local active_draw_ok = Match_ApplyEventBatch(
        active_draw, 1, 0, active_draw_commands)
    expect_equal("runtime.active_draw.ok", active_draw_ok, true)
    expect_equal("runtime.active_draw.phase", active_draw.phase, "round_resolve")
    expect_equal(
        "runtime.active_draw.winner",
        active_draw.last_round_result.winner,
        "draw")
    expect_equal(
        "runtime.active_draw.siege",
        active_draw.last_round_result.siege_eligible,
        false)

    local active_win = create_runtime_fixture(
        "runtime.active_win",
        { 1, 2, 3 },
        { 1, 2, 3 })
    local active_win_ok = Match_ApplyEventBatch(
        active_win,
        1,
        0,
        {
            direct_kill_command(1, "own", 1, "enemy", 1),
            direct_kill_command(2, "own", 2, "enemy", 2),
            direct_kill_command(3, "own", 3, "enemy", 3),
        })
    expect_equal("runtime.active_win.ok", active_win_ok, true)
    expect_equal("runtime.active_win.phase", active_win.phase, "round_siege")
    expect_equal(
        "runtime.active_win.winner",
        active_win.siege.attacker_side,
        "own")
    expect_equal(
        "runtime.active_win.siege",
        active_win.siege ~= nil,
        true)

    local camp_loss = create_runtime_fixture(
        "runtime.camp_loss",
        { 1, 2, 3 },
        { 1, 2, 3 })
    local camp_loss_ok = Match_ApplyEventBatch(
        camp_loss,
        1,
        0,
        {
            {
                seq = 1,
                kind = "camp_damage",
                source_side = "own",
                source_slot = 1,
                source_kind = "unit",
                target_side = "enemy",
                target_slot = 0,
                amount_fp = 100000,
            },
        })
    expect_equal("runtime.camp_loss.ok", camp_loss_ok, true)
    expect_equal("runtime.camp_loss.phase", camp_loss.phase, "match_end")
    expect_equal("runtime.camp_loss.winner", camp_loss.result.winner, "own")
    expect_equal(
        "runtime.camp_loss.reason",
        camp_loss.result.reason,
        "camp_destroyed")

    local siege_trade = create_runtime_fixture(
        "runtime.siege_trade",
        { 4, 5, 6 },
        { 1, 2, 3 },
        { 1, 2, 3 },
        {})
    local siege_trade_ok = Match_ApplyEventBatch(
        siege_trade,
        1,
        0,
        {
            {
                seq = 1,
                kind = "camp_damage",
                source_side = "own",
                source_slot = 1,
                source_kind = "unit",
                target_side = "enemy",
                target_slot = 0,
                amount_fp = 100000,
            },
            direct_kill_command(2, "enemy", 1, "own", 1),
            direct_kill_command(3, "enemy", 2, "own", 2),
            direct_kill_command(4, "enemy", 3, "own", 3),
        })
    expect_equal("runtime.siege_trade.ok", siege_trade_ok, true)
    expect_equal("runtime.siege_trade.phase", siege_trade.phase, "match_end")
    expect_equal("runtime.siege_trade.winner", siege_trade.result.winner, "draw")
    expect_equal(
        "runtime.siege_trade.reason",
        siege_trade.result.reason,
        "siege_trade")

    local watchdog_loss = create_runtime_fixture(
        "runtime.watchdog_loss",
        { 1, 2, 3 },
        { 1, 2, 3 },
        {},
        {},
        { 50, 50, 50 },
        { 100, 100, 100 })
    local watchdog_loss_ok = Match_AdvanceClock(
        watchdog_loss, 45000)
    expect_equal("runtime.watchdog_loss.ok", watchdog_loss_ok, true)
    expect_equal(
        "runtime.watchdog_loss.phase",
        watchdog_loss.phase,
        "round_siege")
    expect_equal(
        "runtime.watchdog_loss.winner",
        watchdog_loss.siege.attacker_side,
        "enemy")
    expect_equal(
        "runtime.watchdog_loss.reason",
        watchdog_loss.siege.reason,
        "round_watchdog")

    local watchdog_draw = create_runtime_fixture(
        "runtime.watchdog_draw",
        { 1, 2, 3 },
        { 1, 2, 3 })
    local watchdog_draw_ok = Match_AdvanceClock(
        watchdog_draw, 45000)
    expect_equal("runtime.watchdog_draw.ok", watchdog_draw_ok, true)
    expect_equal(
        "runtime.watchdog_draw.winner",
        watchdog_draw.last_round_result.winner,
        "draw")
    expect_equal(
        "runtime.watchdog_draw.own_power",
        watchdog_draw.last_round_result.power.own,
        watchdog_draw.last_round_result.power.enemy)

    local timeout = create_runtime_fixture(
        "runtime.timeout",
        { 1, 2, 3 },
        { 1, 2, 3 })
    local timeout_ok = Match_ApplyEventBatch(
        timeout,
        1,
        360000,
        {
            normal_command(1, "own", 1, "enemy", 1, 10000),
        })
    expect_equal("runtime.timeout.ok", timeout_ok, true)
    expect_equal("runtime.timeout.phase", timeout.phase, "match_end")
    expect_equal("runtime.timeout.reason", timeout.result.reason, "global_timeout")
    expect_equal("runtime.timeout.winner", timeout.result.winner, "own")
    expect_equal(
        "runtime.timeout.command_applied",
        timeout.sides.enemy.hero_by_id[1].hp_fp < 26000,
        true)

    local timeout_immediate = create_runtime_fixture(
        "runtime.timeout_immediate",
        { 1, 2, 3 },
        { 1, 2, 3 })
    local timeout_immediate_ok = Match_ApplyEventBatch(
        timeout_immediate,
        1,
        360000,
        {
            {
                seq = 1,
                kind = "camp_damage",
                source_side = "own",
                source_slot = 1,
                source_kind = "unit",
                target_side = "enemy",
                target_slot = 0,
                amount_fp = 100000,
            },
        })
    expect_equal("runtime.timeout_immediate.ok", timeout_immediate_ok, true)
    expect_equal(
        "runtime.timeout_immediate.reason",
        timeout_immediate.result.reason,
        "camp_destroyed")

    local five_rounds, five_error = create_ready_fixture(
        20260802,
        { 1, 2, 3, 4, 5, 6 },
        { 1, 2, 3, 4, 5, 6 })
    expect_equal("runtime.five.create_error", five_error, nil)
    for round_index = 1, 5 do
        local begin_ok = Match_BeginRound(five_rounds)
        expect_equal(
            "runtime.five.begin." .. round_index,
            begin_ok,
            true)
        if round_index == 1 then
            for slot_index = 1, 3 do
                expect_equal(
                    "runtime.five.assign_own." .. slot_index,
                    Match_AssignHero(
                        five_rounds,
                        "own",
                        slot_index,
                        slot_index,
                        100),
                    true)
                expect_equal(
                    "runtime.five.assign_enemy." .. slot_index,
                    Match_AssignHero(
                        five_rounds,
                        "enemy",
                        slot_index,
                        slot_index,
                        100),
                    true)
            end
        end
        expect_equal(
            "runtime.five.lock." .. round_index,
            Match_LockRound(five_rounds),
            true)
        if round_index == 5 then
            expect_equal(
                "runtime.five.damage",
                Match_ApplyEventBatch(
                    five_rounds,
                    1,
                    0,
                    {
                        normal_command(
                            1, "own", 1, "enemy", 1, 10000),
                    }),
                true)
        end
        local round_ok = Match_ResolveRound(
            five_rounds, "manual")
        expect_equal(
            "runtime.five.resolve." .. round_index,
            round_ok,
            true)
    end
    expect_equal("runtime.five.phase", five_rounds.phase, "match_end")
    expect_equal("runtime.five.reason", five_rounds.result.reason, "round_limit")
    expect_equal("runtime.five.winner", five_rounds.result.winner, "own")

    local score_draw = create_ready_fixture(
        1,
        { 1, 2, 3, 4, 5, 6 },
        { 1, 2, 3, 4, 5, 6 })
    expect_equal(
        "runtime.score.draw",
        Match_DetermineLossResult(score_draw, "test").winner,
        "draw")

    local camp_tie = Match_DeepCopy(score_draw)
    camp_tie.sides.own.fortifications.camp.hp_fp = 90000
    camp_tie.sides.enemy.hero_by_id[1].hp_fp = 15600
    local camp_tie_result = Match_DetermineLossResult(
        camp_tie, "test")
    expect_equal("runtime.score.camp_winner", camp_tie_result.winner, "enemy")
    expect_equal(
        "runtime.score.camp_tiebreak",
        camp_tie_result.details.tiebreak,
        "camp_hp")

    local alive_tie = Match_DeepCopy(score_draw)
    alive_tie.sides.own.hero_by_id[1].hp_fp = 0
    alive_tie.sides.own.hero_by_id[1].alive = false
    alive_tie.sides.enemy.hero_by_id[1].hp_fp = 13000
    alive_tie.sides.enemy.hero_by_id[2].hp_fp = 18000
    local alive_tie_result = Match_DetermineLossResult(
        alive_tie, "test")
    expect_equal("runtime.score.alive_winner", alive_tie_result.winner, "enemy")
    expect_equal(
        "runtime.score.alive_tiebreak",
        alive_tie_result.details.tiebreak,
        "alive_heroes")

    local troop_tie = Match_DeepCopy(score_draw)
    troop_tie.sides.own.reserve_troops = 900
    troop_tie.sides.own.permanent_troop_loss = 100
    troop_tie.sides.enemy.hero_by_id[1].hp_fp = 15600
    local troop_tie_result = Match_DetermineLossResult(
        troop_tie, "test")
    expect_equal("runtime.score.troop_winner", troop_tie_result.winner, "enemy")
    expect_equal(
        "runtime.score.troop_tiebreak",
        troop_tie_result.details.tiebreak,
        "remaining_troops")

    local trace, trace_error = Match_GetEventTrace(timeout)
    expect_equal("runtime.trace.error", trace_error, nil)
    expect_equal("runtime.trace.nonempty", #trace > 0, true)
    local timeout_snapshot = Match_GetSnapshot(timeout)
    expect_equal(
        "runtime.snapshot.excludes_events",
        timeout_snapshot.events,
        nil)
    for index = 1, #trace do
        expect_equal(
            "runtime.trace.seq." .. index,
            trace[index].seq,
            index)
        expect_equal(
            "runtime.trace.integer_time." .. index,
            trace[index].global_ms,
            math.floor(trace[index].global_ms))
    end
    local cursor = math.max(0, #trace - 3)
    local delta_trace, delta_error =
        Match_GetEventTrace(timeout, cursor)
    expect_equal(
        "runtime.trace.cursor.error",
        delta_error,
        nil)
    expect_equal(
        "runtime.trace.cursor.count",
        #delta_trace,
        math.min(3, #trace))
    for index = 1, #delta_trace do
        expect_equal(
            "runtime.trace.cursor.seq." .. index,
            delta_trace[index].seq,
            cursor + index)
    end
    local invalid_delta, invalid_delta_error =
        Match_GetEventTrace(timeout, -1)
    expect_equal(
        "runtime.trace.cursor.invalid_result",
        invalid_delta,
        nil)
    expect_equal(
        "runtime.trace.cursor.invalid_error",
        invalid_delta_error,
        "event_cursor_invalid")
    local original_kind = timeout.events[1].kind
    trace[1].kind = "changed"
    expect_equal(
        "runtime.trace.deep_copy",
        timeout.events[1].kind,
        original_kind)
end

local function lowest_active_slot(side)
    for slot_index = 1, #side.slots do
        if side.slots[slot_index].hero_id ~= 0 then
            return slot_index
        end
    end
    return 0
end

local function prepare_auto_round(match)
    local begin_ok, begin_payload = Match_BeginRound(match)
    if not begin_ok then
        return false, begin_payload
    end

    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        for slot_index = 1, match.config.rules.active_slot_count do
            if side.slots[slot_index].hero_id ~= 0 then
                local unassign_ok, unassign_payload = Match_UnassignHero(
                    match, side_id, slot_index)
                if not unassign_ok then
                    return false, unassign_payload
                end
            end
        end

        local selected = {}
        for hero_index = 1, #side.heroes do
            local hero = side.heroes[hero_index]
            if hero.alive
                    and #selected
                        < match.config.rules.active_slot_count then
                selected[#selected + 1] = hero.hero_id
            end
        end
        for slot_index = 1, #selected do
            local troop_count = math.min(
                match.config.rules.slot_troop_cap,
                match.sides[side_id].reserve_troops)
            local assign_ok, assign_payload = Match_AssignHero(
                match,
                side_id,
                slot_index,
                selected[slot_index],
                troop_count)
            if not assign_ok then
                return false, assign_payload
            end
        end
    end

    local lock_ok, lock_payload = Match_LockRound(match)
    if not lock_ok then
        return false, lock_payload
    end
    return true, nil
end

local function build_attack_schedules(match)
    local schedules = {}
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        for slot_index = 1, match.config.rules.active_slot_count do
            local slot = side.slots[slot_index]
            if slot.hero_id ~= 0 then
                local hero = side.hero_by_id[slot.hero_id]
                local troop = match.config.troop_by_type[slot.troop_type]
                schedules[#schedules + 1] = {
                    side = side_id,
                    slot = slot_index,
                    stream = "hero",
                    interval_ms = hero.attack_interval_ms,
                    next_ms = hero.attack_interval_ms,
                }
                schedules[#schedules + 1] = {
                    side = side_id,
                    slot = slot_index,
                    stream = "troop",
                    interval_ms = troop.attack_interval_ms,
                    next_ms = troop.attack_interval_ms,
                }
            end
        end
    end
    return schedules
end

local function schedule_source_active(match, schedule)
    local slot = match.sides[schedule.side].slots[schedule.slot]
    return slot.hero_id ~= 0
        and match.sides[schedule.side].hero_by_id[slot.hero_id].alive
end

local function scheduled_amount_fp(match, schedule)
    local side = match.sides[schedule.side]
    local slot = side.slots[schedule.slot]
    local scale = match.config.rules.fixed_point_scale
    if schedule.stream == "hero" then
        local hero = side.hero_by_id[slot.hero_id]
        return math.floor(
            hero.hero_dps_fp * schedule.interval_ms / 1000)
    end
    local troop = match.config.troop_by_type[slot.troop_type]
    return math.floor(
        troop.troop_dps_full
            * scale
            * slot.troop_count
            * schedule.interval_ms
            / match.config.rules.slot_troop_cap
            / 1000)
end

local function run_auto_combat_round(match)
    local schedules = build_attack_schedules(match)
    local elapsed = 0
    local guard = 0
    while match.phase == "round_combat" do
        guard = guard + 1
        if guard > 10000 then
            return false, "auto_round_guard"
        end

        local next_time = match.config.rules.round_watchdog_ms
        for index = 1, #schedules do
            local schedule = schedules[index]
            if schedule_source_active(match, schedule)
                    and schedule.next_ms < next_time then
                next_time = schedule.next_ms
            end
        end

        local commands = {}
        for index = 1, #schedules do
            local schedule = schedules[index]
            if schedule_source_active(match, schedule)
                    and schedule.next_ms == next_time then
                local target_side = schedule.side == "own"
                    and "enemy" or "own"
                local target_slot = lowest_active_slot(
                    match.sides[target_side])
                local amount_fp = scheduled_amount_fp(
                    match, schedule)
                if target_slot ~= 0 and amount_fp > 0 then
                    commands[#commands + 1] = {
                        seq = #commands + 1,
                        kind = "normal_damage",
                        source_side = schedule.side,
                        source_slot = schedule.slot,
                        source_kind = "unit",
                        target_side = target_side,
                        target_slot = target_slot,
                        amount_fp = amount_fp,
                    }
                end
                schedule.next_ms =
                    schedule.next_ms + schedule.interval_ms
            end
        end

        local delta_ms = next_time - elapsed
        local batch_ok, batch_payload = Match_ApplyEventBatch(
            match,
            match.last_batch_id + 1,
            delta_ms,
            commands)
        if not batch_ok then
            return false, batch_payload
        end
        elapsed = next_time
    end
    return true, nil
end

local function run_auto_match()
    local roster = { 1, 2, 3, 4, 5, 6 }
    local match, create_error = create_ready_fixture(
        20260802, roster, roster)
    if match == nil then
        return nil, create_error
    end

    local round_guard = 0
    while match.phase ~= "match_end" do
        round_guard = round_guard + 1
        if round_guard > match.config.rules.max_rounds then
            return nil, "auto_match_round_guard"
        end
        local prep_ok, prep_error = prepare_auto_round(match)
        if not prep_ok then
            return nil, prep_error
        end
        local combat_ok, combat_error = run_auto_combat_round(match)
        if not combat_ok then
            return nil, combat_error
        end
    end
    return match, nil
end

local function stable_text_hash(value)
    local hash = 17
    for index = 1, #value do
        hash = (hash * 131 + string.byte(value, index)) % 2147483647
    end
    return string.format("%08x", hash)
end

local FULL_SIMULATION_SEEDS = {
    1,
    2,
    17,
    20260803,
    2147483646,
}

local function full_simulation_coverage(events)
    local coverage = {
        manual_retreat = false,
        bot_retreat = false,
        siege = false,
        round_five = false,
    }
    for index = 1, #events do
        local event = events[index]
        if event.kind == "retreat.applied"
                and event.side == "own"
                and event.payload.reason
                    == "active_retreat" then
            coverage.manual_retreat = true
        elseif event.kind == "bot.combat_sample"
                and event.payload.requested then
            coverage.bot_retreat = true
        elseif event.kind == "siege.started" then
            coverage.siege = true
        end
        if event.round >= 5 then
            coverage.round_five = true
        end
    end
    return coverage
end

local function merge_full_simulation_coverage(
        target, source)
    target.manual_retreat =
        target.manual_retreat
            or source.manual_retreat
    target.bot_retreat =
        target.bot_retreat
            or source.bot_retreat
    target.siege =
        target.siege or source.siege
    target.round_five =
        target.round_five
            or source.round_five
end

local function drain_full_simulation_events(
        match, event_trace)
    for index = 1, #match.events do
        event_trace[#event_trace + 1] =
            match.events[index]
    end
    match.events = {}
end

local function run_full_bot_match(seed)
    local match, create_error =
        Match_Create(seed, setup_full_hero_pool())
    if match == nil then
        return nil, create_error
    end
    local draw_ok, draw_error =
        Match_SetupDrawRosters(match)
    if not draw_ok then
        return nil, draw_error
    end
    local roster_ok, roster_error =
        Match_BotPrepareRoster(match)
    if not roster_ok then
        return nil, roster_error
    end
    local confirm_ok, confirm_error =
        Match_SetupConfirmRoster(match)
    if not confirm_ok then
        return nil, confirm_error
    end
    local build_ok, build_error =
        Match_SetupBuildPassiveCandidates(
            match, {})
    if not build_ok then
        return nil, build_error
    end
    local own_passive_ok, own_passive_error =
        Match_SetupAutoAssignPassives(
            match, "own")
    if not own_passive_ok then
        return nil, own_passive_error
    end
    local enemy_passive_ok,
        enemy_passive_error =
        Match_SetupAutoAssignPassives(
            match, "enemy")
    if not enemy_passive_ok then
        return nil, enemy_passive_error
    end
    local passive_ok, passive_error =
        Match_SetupConfirmPassives(match)
    if not passive_ok then
        return nil, passive_error
    end
    local begin_ok, begin_error =
        Match_BeginRound(match)
    if not begin_ok then
        return nil, begin_error
    end

    local guard = 0
    local manual_retreat_requested = false
    local event_trace = {}
    drain_full_simulation_events(
        match, event_trace)
    local max_ticks =
        math.floor(
            match.config.rules
                .global_watchdog_ms
                / match.config.rules
                    .logic_tick_ms)
            + 200
    while match.phase ~= "match_end" do
        guard = guard + 1
        if guard > max_ticks then
            return nil, "full_simulation_guard"
        end
        if match.phase == "round_prep" then
            local enemy_ready,
                enemy_ready_error =
                Match_BotPrepareRound(
                    match, "enemy")
            if not enemy_ready then
                return nil, enemy_ready_error
            end
            if match.phase == "round_prep" then
                local own_ready,
                    own_ready_error =
                    Match_BotPrepareRound(
                        match, "own")
                if not own_ready then
                    return nil, own_ready_error
                end
            end
        elseif match.phase == "round_combat"
                or match.phase == "round_siege"
                or match.phase == "round_resolve" then
            if seed == 2
                    and not manual_retreat_requested
                    and match.phase
                        == "round_combat"
                    and match.round_index == 1
                    and match.round_elapsed_ms
                        >= 5000 then
                local retreat_ok,
                    retreat_error =
                    Match_RequestRetreat(
                        match,
                        "own",
                        match.config.rules
                            .retreat_hold_ms)
                if not retreat_ok then
                    return nil, retreat_error
                end
                manual_retreat_requested = true
            end
            local step_ok, step_error =
                Match_Step(match)
            if not step_ok then
                return nil, step_error
            end
        else
            return nil,
                "full_simulation_phase:"
                    .. tostring(match.phase)
        end
        local valid, invariant_error =
            Match_AssertInvariants(match)
        if not valid then
            return nil, invariant_error
        end
        drain_full_simulation_events(
            match, event_trace)
    end
    match.events = event_trace
    local events = Match_GetEventTrace(match)
    return match,
        nil,
        full_simulation_coverage(events),
        guard
end

local function run_full_simulation_tests()
    local aggregate_coverage = {
        manual_retreat = false,
        bot_retreat = false,
        siege = false,
        round_five = false,
    }
    local seed_hashes = {}
    for seed_index = 1,
            #FULL_SIMULATION_SEEDS do
        local seed =
            FULL_SIMULATION_SEEDS[seed_index]
        local prefix =
            "full." .. tostring(seed)
        local first, first_error,
            first_coverage, first_ticks =
            run_full_bot_match(seed)
        expect_equal(
            prefix .. ".first.error",
            first_error,
            nil)
        expect_equal(
            prefix .. ".first.exists",
            first ~= nil,
            true)
        if first ~= nil then
            expect_equal(
                prefix .. ".first.phase",
                first.phase,
                "match_end")
            expect_equal(
                prefix .. ".first.time_limit",
                first.global_elapsed_ms
                    <= first.config.rules
                        .global_watchdog_ms,
                true)
            expect_equal(
                prefix .. ".first.guard",
                first_ticks
                    <= math.floor(
                        first.config.rules
                            .global_watchdog_ms
                            / first.config.rules
                                .logic_tick_ms)
                        + 200,
                true)
        end

        local second, second_error,
            second_coverage, second_ticks =
            run_full_bot_match(seed)
        expect_equal(
            prefix .. ".second.error",
            second_error,
            nil)
        expect_equal(
            prefix .. ".second.exists",
            second ~= nil,
            true)
        if first ~= nil and second ~= nil then
            expect_equal(
                prefix .. ".second.phase",
                second.phase,
                "match_end")
            expect_equal(
                prefix .. ".second.ticks",
                second_ticks,
                first_ticks)
            local first_text =
                Match_CanonicalSerialize({
                    snapshot =
                        Match_GetSnapshot(first),
                    events =
                        Match_GetEventTrace(first),
                })
            local second_text =
                Match_CanonicalSerialize({
                    snapshot =
                        Match_GetSnapshot(second),
                    events =
                        Match_GetEventTrace(second),
                })
            expect_equal(
                prefix .. ".deterministic.bytes",
                second_text,
                first_text)
            local first_hash =
                stable_text_hash(first_text)
            expect_equal(
                prefix .. ".deterministic.hash",
                stable_text_hash(second_text),
                first_hash)
            seed_hashes[#seed_hashes + 1] =
                tostring(seed)
                    .. ":" .. first_hash
            merge_full_simulation_coverage(
                aggregate_coverage,
                first_coverage)
            expect_equal(
                prefix .. ".coverage_repeat",
                Match_CanonicalSerialize(
                    second_coverage),
                Match_CanonicalSerialize(
                    first_coverage))
        end
    end
    expect_equal(
        "full.coverage.manual_retreat",
        aggregate_coverage.manual_retreat,
        true)
    expect_equal(
        "full.coverage.bot_retreat",
        aggregate_coverage.bot_retreat,
        true)
    expect_equal(
        "full.coverage.siege",
        aggregate_coverage.siege,
        true)
    expect_equal(
        "full.coverage.round_five",
        aggregate_coverage.round_five,
        true)
    Match_SelfTestState.trace_hash =
        stable_text_hash(
            table.concat(seed_hashes, "|"))
end

local function run_deterministic_auto_tests()
    local first, first_error = run_auto_match()
    expect_equal("auto.first.error", first_error, nil)
    expect_equal("auto.first.exists", first ~= nil, true)
    if first == nil then
        return
    end
    expect_equal("auto.first.phase", first.phase, "match_end")
    expect_equal(
        "auto.first.time_limit",
        first.global_elapsed_ms <= 360000,
        true)

    local second, second_error = run_auto_match()
    expect_equal("auto.second.error", second_error, nil)
    expect_equal("auto.second.exists", second ~= nil, true)
    if second == nil then
        return
    end
    expect_equal("auto.second.phase", second.phase, "match_end")
    expect_equal(
        "auto.second.time_limit",
        second.global_elapsed_ms <= 360000,
        true)

    local first_snapshot = Match_GetSnapshot(first)
    local first_events = Match_GetEventTrace(first)
    local second_snapshot = Match_GetSnapshot(second)
    local second_events = Match_GetEventTrace(second)
    local first_text = Match_CanonicalSerialize({
        snapshot = first_snapshot,
        events = first_events,
    })
    local second_text = Match_CanonicalSerialize({
        snapshot = second_snapshot,
        events = second_events,
    })
    expect_equal("deterministic.bytes", second_text, first_text)
    expect_equal(
        "deterministic.event_count",
        #second_events,
        #first_events)
    local first_hash = stable_text_hash(first_text)
    local second_hash = stable_text_hash(second_text)
    expect_equal("deterministic.hash", second_hash, first_hash)
    expect_equal("deterministic.hash_nonempty", #first_hash > 0, true)
    Match_SelfTestState.trace_hash = first_hash
end

local function run_direction_semantic_tests()
    local move_cases = {
        { 5, 5, 5, 6, "walk", "right" },
        { 5, 5, 5, 4, "walk_left", "left" },
        { 5, 5, 4, 5, "walk_up", nil },
        { 5, 5, 6, 5, "walk_down", nil },
    }
    for index = 1, #move_cases do
        local case = move_cases[index]
        local semantic, horizontal =
            Match_ResolveMoveSemantic(
                case[1], case[2],
                case[3], case[4])
        expect_equal(
            "direction.move.semantic." .. index,
            semantic,
            case[5])
        expect_equal(
            "direction.move.horizontal." .. index,
            horizontal,
            case[6])
    end

    local attack_cases = {
        { 5, 6, 5, 5, "attack_left", "left" },
        { 5, 4, 5, 5, "attack", "right" },
        { 4, 6, 5, 5, "attack_left", "left" },
        { 6, 6, 5, 5, "attack_left", "left" },
        { 4, 4, 5, 5, "attack", "right" },
        { 6, 4, 5, 5, "attack", "right" },
        { 4, 5, 5, 5, "attack_left", "left" },
        { 6, 5, 5, 5, "attack", "right" },
    }
    for index = 1, #attack_cases do
        local case = attack_cases[index]
        local semantic, horizontal =
            Match_ResolveAttackSemantic(
                {
                    row = case[1],
                    col = case[2],
                    last_horizontal_facing =
                        "right",
                },
                {
                    row = case[3],
                    col = case[4],
                })
        expect_equal(
            "direction.attack.semantic." .. index,
            semantic,
            case[5])
        expect_equal(
            "direction.attack.horizontal." .. index,
            horizontal,
            case[6])
    end
    expect_equal(
        "direction.death.left",
        Match_ResolveDeathSemantic("left"),
        "die_left")
    expect_equal(
        "direction.death.right",
        Match_ResolveDeathSemantic("right"),
        "die")
end

local function create_hero_attack_fixture(
        seed, own_hero_id, distance)
    local active = own_hero_id == 2
        and { 2, 1, 3 }
        or { 1, 2, 3 }
    local match, create_error =
        create_navigation_fixture(
            seed, active, { 7, 8, 9 })
    expect_equal(
        "hero_attack.fixture.create_error."
            .. tostring(seed),
        create_error,
        nil)
    if match == nil then
        return nil, nil, nil
    end
    local source = match.sides.own.slots[1]
    local target = match.sides.enemy.slots[1]
    source.row, source.col = 6, 3
    target.row, target.col = 6, 3 + distance
    source.target_entity_id = target.entity_id
    target.target_entity_id = source.entity_id
    source.in_attack_range = Match_IsInAttackRange(
        match, source, target)
    target.in_attack_range = Match_IsInAttackRange(
        match, target, source)
    return match, source, target
end

local function run_hero_attack_timeline_tests()
    local required = {
        "Match_HeroAttackStartInPlace",
        "Match_HeroAttackAdvanceInPlace",
        "Match_ProjectileAdvanceInPlace",
    }
    for index = 1, #required do
        if type(_G[required[index]]) ~= "function" then
            return
        end
    end

    local timeline, source, target =
        create_hero_attack_fixture(2026080301, 2, 1)
    if timeline ~= nil then
        local target_hero = timeline.sides.enemy.hero_by_id[
            target.hero_id]
        local prior_hp = target_hero.hp_fp
        local start_ok, attack =
            Match_HeroAttackStartInPlace(
                timeline, "own", source, target, 50, 1)
        expect_equal("hero_attack.timeline.start_ok", start_ok, true)
        expect_equal(
            "hero_attack.timeline.created",
            type(attack),
            "table")
        if type(attack) == "table" then
            expect_equal(
                "hero_attack.timeline.semantic",
                attack.semantic,
                "attack")
            expect_equal(
                "hero_attack.timeline.before_hit_hp",
                target_hero.hp_fp,
                prior_hp)
            local before_commands = {}
            local before_ok, before_error =
                Match_HeroAttackAdvanceInPlace(
                    timeline,
                    "own",
                    source,
                    attack.hit_due_time_ms - 1,
                    1,
                    before_commands)
            expect_equal(
                "hero_attack.timeline.before_hit_ok",
                before_ok,
                true)
            expect_equal(
                "hero_attack.timeline.before_hit_error",
                before_error,
                nil)
            expect_equal(
                "hero_attack.timeline.before_hit_commands",
                #before_commands,
                0)
            expect_equal(
                "hero_attack.timeline.before_hit_unchanged",
                target_hero.hp_fp,
                prior_hp)

            local node_commands = {}
            local node_ok, node_error =
                Match_HeroAttackAdvanceInPlace(
                    timeline,
                    "own",
                    source,
                    attack.hit_due_time_ms,
                    1,
                    node_commands)
            expect_equal(
                "hero_attack.timeline.node_ok", node_ok, true)
            expect_equal(
                "hero_attack.timeline.node_error", node_error, nil)
            expect_equal(
                "hero_attack.timeline.node_once",
                #node_commands > 0,
                true)
            expect_equal(
                "hero_attack.timeline.node_no_direct_damage",
                target_hero.hp_fp,
                prior_hp)

            local duplicate_commands = {}
            Match_HeroAttackAdvanceInPlace(
                timeline,
                "own",
                source,
                attack.hit_due_time_ms,
                1,
                duplicate_commands)
            expect_equal(
                "hero_attack.timeline.node_idempotent",
                #duplicate_commands,
                0)
            local reentry_ok, reentry =
                Match_HeroAttackStartInPlace(
                    timeline,
                    "own",
                    source,
                    target,
                    attack.finish_due_time_ms - 1,
                    1)
            expect_equal(
                "hero_attack.timeline.recovery_gate_ok",
                reentry_ok,
                true)
            expect_equal(
                "hero_attack.timeline.recovery_gate",
                reentry,
                nil)
            local recovery_commands = {}
            Match_HeroAttackAdvanceInPlace(
                timeline,
                "own",
                source,
                attack.finish_due_time_ms,
                1,
                recovery_commands)
            expect_equal(
                "hero_attack.timeline.recovery_finished",
                source.hero_attack,
                nil)
            expect_equal(
                "hero_attack.timeline.recovery_idle",
                source.facing_semantic,
                "combat_idle")
        end
    end

    local whiff, whiff_source, whiff_target =
        create_hero_attack_fixture(2026080302, 2, 1)
    if whiff ~= nil then
        local whiff_ok, whiff_attack =
            Match_HeroAttackStartInPlace(
                whiff, "own", whiff_source, whiff_target, 50, 1)
        expect_equal("hero_attack.timeline.whiff_start", whiff_ok, true)
        if type(whiff_attack) == "table" then
            whiff_target.col = whiff_source.col + 3
            whiff_source.in_attack_range = false
            local whiff_commands = {}
            Match_HeroAttackAdvanceInPlace(
                whiff,
                "own",
                whiff_source,
                whiff_attack.hit_due_time_ms,
                1,
                whiff_commands)
            expect_equal(
                "hero_attack.timeline.target_left_whiff",
                #whiff_commands,
                0)
            expect_equal(
                "hero_attack.timeline.target_left_resolved",
                whiff_source.hero_attack.hit_resolved,
                true)
        end
    end

    local right_timing, right_source, right_target =
        create_hero_attack_fixture(2026080303, 2, 1)
    if right_timing ~= nil then
        local timing = right_timing.config.attack_timing_by_npc[
            right_timing.sides.own.hero_by_id[
                right_source.hero_id].npc_id]
        timing.attack.duration_ms = 600
        timing.attack.hit_ratio_bp = 5000
        local right_ok, right_attack =
            Match_HeroAttackStartInPlace(
                right_timing,
                "own",
                right_source,
                right_target,
                50,
                1)
        expect_equal("hero_attack.timeline.right_start", right_ok, true)
        if type(right_attack) == "table" then
            expect_equal(
                "hero_attack.timeline.right_duration",
                right_attack.finish_due_time_ms
                    - right_attack.start_time_ms,
                600)
        end
    end

    local left_timing, left_source, left_target =
        create_hero_attack_fixture(2026080304, 2, 1)
    if left_timing ~= nil then
        left_source.col = 4
        left_target.col = 3
        left_source.target_entity_id = left_target.entity_id
        left_source.in_attack_range = Match_IsInAttackRange(
            left_timing, left_source, left_target)
        local timing = left_timing.config.attack_timing_by_npc[
            left_timing.sides.own.hero_by_id[
                left_source.hero_id].npc_id]
        timing.attack_left.duration_ms = 900
        timing.attack_left.hit_ratio_bp = 6000
        local left_ok, left_attack =
            Match_HeroAttackStartInPlace(
                left_timing,
                "own",
                left_source,
                left_target,
                50,
                1)
        expect_equal("hero_attack.timeline.left_start", left_ok, true)
        if type(left_attack) == "table" then
            expect_equal(
                "hero_attack.timeline.left_semantic",
                left_attack.semantic,
                "attack_left")
            expect_equal(
                "hero_attack.timeline.left_duration",
                left_attack.finish_due_time_ms
                    - left_attack.start_time_ms,
                900)
            expect_equal(
                "hero_attack.timeline.left_hit_offset",
                left_attack.hit_due_time_ms
                    - left_attack.start_time_ms,
                540)
        end
    end

    local scaled, scaled_source, scaled_target =
        create_hero_attack_fixture(2026080305, 2, 1)
    if scaled ~= nil then
        local timing = scaled.config.attack_timing_by_npc[
            scaled.sides.own.hero_by_id[
                scaled_source.hero_id].npc_id]
        timing.attack.duration_ms = 1000
        timing.attack.hit_ratio_bp = 5000
        scaled_source.effects[#scaled_source.effects + 1] = {
            stat = "attack_interval_bp",
            value_bp = -2000,
        }
        local scaled_ok, scaled_attack =
            Match_HeroAttackStartInPlace(
                scaled,
                "own",
                scaled_source,
                scaled_target,
                50,
                1)
        expect_equal("hero_attack.timeline.scaled_start", scaled_ok, true)
        if type(scaled_attack) == "table" then
            expect_equal(
                "hero_attack.timeline.scaled_duration",
                scaled_attack.finish_due_time_ms
                    - scaled_attack.start_time_ms,
                800)
            expect_equal(
                "hero_attack.timeline.scaled_interval",
                scaled_attack.next_ready_time_ms
                    - scaled_attack.start_time_ms,
                1000)
            expect_equal(
                "hero_attack.timeline.scaled_hit_offset",
                scaled_attack.hit_due_time_ms
                    - scaled_attack.start_time_ms,
                400)
            expect_equal(
                "hero_attack.timeline.scaled_speed",
                scaled_attack.speed_bp,
                12500)
        end
    end

    local ranged, ranged_source, ranged_target =
        create_hero_attack_fixture(2026080306, 1, 2)
    if ranged ~= nil then
        local ranged_ok, ranged_attack =
            Match_HeroAttackStartInPlace(
                ranged,
                "own",
                ranged_source,
                ranged_target,
                50,
                1)
        expect_equal("hero_projectile.start", ranged_ok, true)
        if type(ranged_attack) == "table" then
            local launch_commands = {}
            Match_HeroAttackAdvanceInPlace(
                ranged,
                "own",
                ranged_source,
                ranged_attack.hit_due_time_ms,
                1,
                launch_commands)
            expect_equal(
                "hero_projectile.launch_no_direct_damage",
                #launch_commands,
                0)
            expect_equal(
                "hero_projectile.launch_created",
                #ranged.projectiles,
                1)
            local projectile = ranged.projectiles[1]
            if projectile ~= nil then
                local before_arrival = {}
                Match_ProjectileAdvanceInPlace(
                    ranged,
                    projectile.arrival_time_ms - 1,
                    1,
                    before_arrival)
                expect_equal(
                    "hero_projectile.before_arrival",
                    #before_arrival,
                    0)
                local source_hero = ranged.sides.own.hero_by_id[
                    ranged_source.hero_id]
                Match_ApplyRawHeroLossInPlace(
                    ranged,
                    "own",
                    ranged_source.index,
                    source_hero.hp_fp)
                local arrival_commands = {}
                Match_ProjectileAdvanceInPlace(
                    ranged,
                    projectile.arrival_time_ms,
                    1,
                    arrival_commands)
                expect_equal(
                    "hero_projectile.source_dead_still_arrives",
                    #arrival_commands > 0,
                    true)
                for command_index = 1, #arrival_commands do
                    arrival_commands[command_index].seq = command_index
                end
                local applied, apply_payload =
                    Match_ApplyEventBatch(
                        ranged,
                        ranged.last_batch_id + 1,
                        0,
                        arrival_commands)
                expect_equal(
                    "hero_projectile.source_dead_apply",
                    applied,
                    true)
                expect_equal(
                    "hero_projectile.source_dead_payload",
                    type(apply_payload),
                    "table")
                expect_equal(
                    "hero_projectile.arrival_damage",
                    ranged.sides.enemy.hero_by_id[
                        ranged_target.hero_id].hp_fp
                        < ranged.sides.enemy.hero_by_id[
                            ranged_target.hero_id].max_hp_fp,
                    true)
            end
        end
    end

    local expired, expired_source, expired_target =
        create_hero_attack_fixture(2026080307, 1, 2)
    if expired ~= nil then
        local expired_ok, expired_attack =
            Match_HeroAttackStartInPlace(
                expired,
                "own",
                expired_source,
                expired_target,
                50,
                1)
        expect_equal("hero_projectile.expire_start", expired_ok, true)
        if type(expired_attack) == "table" then
            local launch_commands = {}
            Match_HeroAttackAdvanceInPlace(
                expired,
                "own",
                expired_source,
                expired_attack.hit_due_time_ms,
                1,
                launch_commands)
            local projectile = expired.projectiles[1]
            if projectile ~= nil then
                local target_hero = expired.sides.enemy.hero_by_id[
                    expired_target.hero_id]
                Match_ApplyRawHeroLossInPlace(
                    expired,
                    "enemy",
                    expired_target.index,
                    target_hero.hp_fp)
                local expired_commands = {}
                Match_ProjectileAdvanceInPlace(
                    expired,
                    projectile.arrival_time_ms,
                    1,
                    expired_commands)
                expect_equal(
                    "hero_projectile.target_dead_expires",
                    #expired_commands,
                    0)
            end
        end
    end

    local simultaneous, own_source, enemy_source =
        create_hero_attack_fixture(2026080308, 2, 1)
    if simultaneous ~= nil then
        enemy_source = simultaneous.sides.enemy.slots[1]
        enemy_source.target_entity_id = own_source.entity_id
        enemy_source.in_attack_range = Match_IsInAttackRange(
            simultaneous, enemy_source, own_source)
        local own_ok, own_attack =
            Match_HeroAttackStartInPlace(
                simultaneous,
                "own",
                own_source,
                enemy_source,
                50,
                1)
        local enemy_ok, enemy_attack =
            Match_HeroAttackStartInPlace(
                simultaneous,
                "enemy",
                enemy_source,
                own_source,
                50,
                1)
        expect_equal("hero_attack.timeline.same_tick.own_start", own_ok, true)
        expect_equal("hero_attack.timeline.same_tick.enemy_start", enemy_ok, true)
        if type(own_attack) == "table"
                and type(enemy_attack) == "table" then
            local same_tick_commands = {}
            Match_HeroAttackAdvanceInPlace(
                simultaneous,
                "own",
                own_source,
                own_attack.hit_due_time_ms,
                1,
                same_tick_commands)
            Match_HeroAttackAdvanceInPlace(
                simultaneous,
                "enemy",
                enemy_source,
                enemy_attack.hit_due_time_ms,
                1,
                same_tick_commands)
            expect_equal(
                "hero_attack.timeline.same_tick_both_branches",
                #same_tick_commands >= 2,
                true)
        end
    end
end

local function create_troop_pulse_fixture(
        seed, hero_id, distance)
    local lineups = {
        [1] = { 1, 2, 3 },
        [2] = { 2, 1, 3 },
        [4] = { 4, 2, 1 },
        [5] = { 5, 2, 1 },
    }
    local own_active = lineups[hero_id]
    if own_active == nil then
        return nil, nil, nil, "troop_pulse_hero_invalid"
    end
    local match, create_error =
        create_navigation_fixture(
            seed, own_active, { 7, 8, 9 })
    if match == nil then
        return nil, nil, nil, create_error
    end
    local source = match.sides.own.slots[1]
    local target = match.sides.enemy.slots[1]
    source.row, source.col = 6, 3
    target.row, target.col = 6, 3 + distance
    source.target_entity_id = target.entity_id
    target.target_entity_id = source.entity_id
    source.in_attack_range = Match_IsInAttackRange(
        match, source, target)
    target.in_attack_range = Match_IsInAttackRange(
        match, target, source)
    return match, source, target, nil
end

local function count_troop_events(match, kind, pulse_id)
    local count = 0
    for index = 1, #match.events do
        local event = match.events[index]
        if event.kind == kind
                and (pulse_id == nil
                    or (type(event.payload) == "table"
                        and event.payload.pulse_id
                            == pulse_id)) then
            count = count + 1
        end
    end
    return count
end

local function latest_troop_event(match, kind)
    for index = #match.events, 1, -1 do
        if match.events[index].kind == kind then
            return match.events[index]
        end
    end
    return nil
end

local function run_troop_pulse_tests()
    if type(Match_TroopPulseAdvanceInPlace) ~= "function" then
        return
    end

    local timing_cases = {
        { 2, 1, 1250, "shield" },
        { 5, 1, 1050, "spear" },
        { 1, 2, 1200, "bow" },
        { 4, 1, 950, "cavalry" },
    }
    for index = 1, #timing_cases do
        local item = timing_cases[index]
        local match, source, target, fixture_error =
            create_troop_pulse_fixture(
                2026080310 + index,
                item[1],
                item[2])
        expect_equal(
            "troop_pulse." .. item[4] .. ".fixture",
            fixture_error,
            nil)
        if match ~= nil then
            local commands = {}
            local advanced, advance_error =
                Match_TroopPulseAdvanceInPlace(
                    match,
                    "own",
                    source,
                    0,
                    1,
                    commands)
            expect_equal(
                "troop_pulse." .. item[4] .. ".start",
                advanced,
                true)
            expect_equal(
                "troop_pulse." .. item[4] .. ".start_error",
                advance_error,
                nil)
            expect_equal(
                "troop_pulse." .. item[4] .. ".target",
                source.troop_target_entity_id,
                target.entity_id)
            expect_equal(
                "troop_pulse." .. item[4] .. ".full_wait",
                source.troop_due_time_ms,
                item[3])
            expect_equal(
                "troop_pulse." .. item[4] .. ".no_early_command",
                #commands,
                0)
            expect_equal(
                "troop_pulse." .. item[4] .. ".scheduled_once",
                count_troop_events(
                    match,
                    "troop.damage.scheduled",
                    source.troop_pulse_id),
                1)
        end
    end

    local delayed, delayed_source, delayed_target, delayed_error =
        create_troop_pulse_fixture(2026080320, 2, 3)
    expect_equal("troop_pulse.delayed.fixture", delayed_error, nil)
    if delayed ~= nil then
        local delayed_commands = {}
        local delayed_ok = Match_TroopPulseAdvanceInPlace(
            delayed,
            "own",
            delayed_source,
            5000,
            1,
            delayed_commands)
        expect_equal("troop_pulse.delayed.out_of_range", delayed_ok, true)
        expect_equal(
            "troop_pulse.delayed.reset_target",
            delayed_source.troop_target_entity_id,
            0)
        delayed_target.col = delayed_source.col + 1
        delayed_source.in_attack_range = Match_IsInAttackRange(
            delayed, delayed_source, delayed_target)
        delayed_commands = {}
        delayed_ok = Match_TroopPulseAdvanceInPlace(
            delayed,
            "own",
            delayed_source,
            5050,
            1,
            delayed_commands)
        expect_equal("troop_pulse.delayed.recontact", delayed_ok, true)
        expect_equal(
            "troop_pulse.delayed.recontact_wait",
            delayed_source.troop_due_time_ms,
            6300)
        expect_equal(
            "troop_pulse.delayed.recontact_no_damage",
            #delayed_commands,
            0)
    end

    local reset_match, reset_source, reset_target, reset_error =
        create_troop_pulse_fixture(2026080321, 2, 1)
    expect_equal("troop_pulse.reset.fixture", reset_error, nil)
    if reset_match ~= nil then
        local reset_commands = {}
        Match_TroopPulseAdvanceInPlace(
            reset_match,
            "own",
            reset_source,
            0,
            1,
            reset_commands)
        local first_pulse_id = reset_source.troop_pulse_id
        reset_target.col = reset_source.col + 3
        Match_TroopPulseAdvanceInPlace(
            reset_match,
            "own",
            reset_source,
            50,
            1,
            {})
        expect_equal(
            "troop_pulse.reset.target",
            reset_source.troop_target_entity_id,
            0)
        expect_equal(
            "troop_pulse.reset.id",
            reset_source.troop_pulse_id,
            0)
        expect_equal(
            "troop_pulse.reset.due",
            reset_source.troop_due_time_ms,
            0)
        expect_equal(
            "troop_pulse.reset.visual",
            reset_source.troop_visual_announced,
            false)
        reset_target.col = reset_source.col + 1
        Match_TroopPulseAdvanceInPlace(
            reset_match,
            "own",
            reset_source,
            100,
            1,
            {})
        expect_equal(
            "troop_pulse.reset.new_id",
            reset_source.troop_pulse_id > first_pulse_id,
            true)
        expect_equal(
            "troop_pulse.reset.full_wait",
            reset_source.troop_due_time_ms,
            1350)
    end

    local visual_match, visual_source, visual_target, visual_error =
        create_troop_pulse_fixture(2026080322, 2, 1)
    expect_equal("troop_pulse.visual.fixture", visual_error, nil)
    if visual_match ~= nil then
        local visual_commands = {}
        Match_TroopPulseAdvanceInPlace(
            visual_match,
            "own",
            visual_source,
            0,
            1,
            visual_commands)
        local pulse_id = visual_source.troop_pulse_id
        local scheduled = latest_troop_event(
            visual_match, "troop.damage.scheduled")
        local visual_start = visual_source.troop_due_time_ms
            - scheduled.payload.visual_lead_ms
        Match_TroopPulseAdvanceInPlace(
            visual_match,
            "own",
            visual_source,
            visual_start - 1,
            1,
            {})
        expect_equal(
            "troop_pulse.visual.no_early_event",
            count_troop_events(
                visual_match,
                "troop.attack.visual",
                pulse_id),
            0)
        Match_TroopPulseAdvanceInPlace(
            visual_match,
            "own",
            visual_source,
            visual_start,
            1,
            {})
        Match_TroopPulseAdvanceInPlace(
            visual_match,
            "own",
            visual_source,
            visual_start,
            1,
            {})
        expect_equal(
            "troop_pulse.visual.once",
            count_troop_events(
                visual_match,
                "troop.attack.visual",
                pulse_id),
            1)
        visual_commands = {}
        Match_TroopPulseAdvanceInPlace(
            visual_match,
            "own",
            visual_source,
            scheduled.payload.due_time_ms,
            1,
            visual_commands)
        expect_equal(
            "troop_pulse.damage.command_once",
            #visual_commands,
            1)
        if visual_commands[1] ~= nil then
            expect_equal(
                "troop_pulse.damage.pulse_id",
                visual_commands[1].pulse_id,
                pulse_id)
            expect_equal(
                "troop_pulse.damage.troop_count",
                visual_commands[1].troop_count_at_hit,
                100)
            visual_commands[1].seq = 1
            local applied, apply_payload = Match_ApplyEventBatch(
                visual_match,
                visual_match.last_batch_id + 1,
                0,
                visual_commands)
            expect_equal("troop_pulse.damage.apply", applied, true)
            expect_equal(
                "troop_pulse.damage.apply_payload",
                type(apply_payload),
                "table")
        end
        expect_equal(
            "troop_pulse.damage.applied_once",
            count_troop_events(
                visual_match,
                "troop.damage.applied",
                pulse_id),
            1)
        expect_equal(
            "troop_pulse.damage.scheduled_once",
            count_troop_events(
                visual_match,
                "troop.damage.scheduled",
                pulse_id),
            1)
        local before_consume = Match_CanonicalSerialize(
            Match_GetSnapshot(visual_match))
        for event_index = 1, #visual_match.events do
            local ignored = visual_match.events[event_index]
            expect_equal(
                "troop_pulse.visual.event_read."
                    .. tostring(event_index),
                type(ignored),
                "table")
        end
        expect_equal(
            "troop_pulse.visual.consumer_independent",
            Match_CanonicalSerialize(
                Match_GetSnapshot(visual_match)),
            before_consume)
    end

    local linear_full, full_source, _, full_error =
        create_troop_pulse_fixture(2026080323, 2, 1)
    local linear_half, half_source, _, half_error =
        create_troop_pulse_fixture(2026080324, 2, 1)
    expect_equal("troop_pulse.linear.full_fixture", full_error, nil)
    expect_equal("troop_pulse.linear.half_fixture", half_error, nil)
    if linear_full ~= nil and linear_half ~= nil then
        half_source.troop_count = 50
        half_source.troop_hp_fp = Match_TroopHpForCount(
            linear_half.config,
            half_source.troop_type,
            half_source.troop_count)
        local full_commands = {}
        Match_TroopPulseAdvanceInPlace(
            linear_full,
            "own",
            full_source,
            0,
            1,
            full_commands)
        Match_TroopPulseAdvanceInPlace(
            linear_full,
            "own",
            full_source,
            full_source.troop_due_time_ms,
            1,
            full_commands)
        local half_commands = {}
        Match_TroopPulseAdvanceInPlace(
            linear_half,
            "own",
            half_source,
            0,
            1,
            half_commands)
        Match_TroopPulseAdvanceInPlace(
            linear_half,
            "own",
            half_source,
            half_source.troop_due_time_ms,
            1,
            half_commands)
        expect_equal(
            "troop_pulse.linear.command_count",
            #full_commands == 1 and #half_commands == 1,
            true)
        if full_commands[1] ~= nil and half_commands[1] ~= nil then
            expect_equal(
                "troop_pulse.linear.half_damage",
                full_commands[1].amount_fp,
                half_commands[1].amount_fp * 2)
        end
    end

    local simultaneous, simultaneous_source, simultaneous_target,
        simultaneous_error =
        create_troop_pulse_fixture(2026080325, 2, 1)
    expect_equal("troop_pulse.same_tick.fixture", simultaneous_error, nil)
    if simultaneous ~= nil then
        local timing = simultaneous.config.attack_timing_by_npc[
            simultaneous.sides.own.hero_by_id[
                simultaneous_source.hero_id].npc_id]
        timing.attack.duration_ms = 2500
        timing.attack.hit_ratio_bp = 5000
        local started, attack = Match_HeroAttackStartInPlace(
            simultaneous,
            "own",
            simultaneous_source,
            simultaneous_target,
            0,
            1)
        expect_equal("troop_pulse.same_tick.hero_start", started, true)
        local commands = {}
        if type(attack) == "table" then
            Match_TroopPulseAdvanceInPlace(
                simultaneous,
                "own",
                simultaneous_source,
                0,
                1,
                commands)
            Match_HeroAttackAdvanceInPlace(
                simultaneous,
                "own",
                simultaneous_source,
                attack.hit_due_time_ms,
                1,
                commands)
            Match_TroopPulseAdvanceInPlace(
                simultaneous,
                "own",
                simultaneous_source,
                attack.hit_due_time_ms,
                1,
                commands)
            local hero_count = 0
            local troop_count = 0
            for command_index = 1, #commands do
                if commands[command_index].attack_branch == "hero" then
                    hero_count = hero_count + 1
                elseif commands[command_index].attack_branch == "troop" then
                    troop_count = troop_count + 1
                end
            end
            expect_equal(
                "troop_pulse.same_tick.hero_branch",
                hero_count >= 1,
                true)
            expect_equal(
                "troop_pulse.same_tick.troop_branch",
                troop_count,
                1)
        end
    end

    local casualty, casualty_source, casualty_target, casualty_error =
        create_troop_pulse_fixture(2026080326, 2, 1)
    expect_equal("troop_pulse.casualty.fixture", casualty_error, nil)
    if casualty ~= nil then
        local troop = casualty.config.troop_by_type[
            casualty_target.troop_type]
        local full_hp = troop.full_capacity_hp
            * casualty.config.rules.fixed_point_scale
        local half_loss = math.floor(
            full_hp * 10000
                / 2
                / casualty.config.rules.normal_troop_share_bp)
        local command = {
            seq = 1,
            kind = "normal_damage",
            source_side = "own",
            source_slot = casualty_source.index,
            source_kind = "unit",
            target_side = "enemy",
            target_slot = casualty_target.index,
            amount_fp = half_loss,
        }
        local applied, apply_payload = Match_ApplyEventBatch(
            casualty,
            casualty.last_batch_id + 1,
            0,
            { command })
        expect_equal("troop_pulse.casualty.apply", applied, true)
        expect_equal(
            "troop_pulse.casualty.payload",
            type(apply_payload),
            "table")
        local changed = latest_troop_event(
            casualty, "squad.troop.changed")
        expect_equal(
            "troop_pulse.casualty.changed_exists",
            type(changed),
            "table")
        if type(changed) == "table" then
            expect_equal(
                "troop_pulse.casualty.old_count",
                changed.payload.old_troop_count,
                100)
            expect_equal(
                "troop_pulse.casualty.new_count",
                changed.payload.new_troop_count,
                50)
            expect_equal(
                "troop_pulse.casualty.old_visual",
                changed.payload.old_visual_count,
                5)
            expect_equal(
                "troop_pulse.casualty.new_visual",
                changed.payload.new_visual_count,
                2)
            expect_equal(
                "troop_pulse.casualty.ghost_count",
                changed.payload.old_visual_count
                    - changed.payload.new_visual_count,
                3)
            expect_equal(
                "troop_pulse.casualty.direction",
                changed.payload.source_direction,
                "left")
        end
    end

    local death_match, death_source, death_target, death_error =
        create_troop_pulse_fixture(2026080327, 2, 1)
    expect_equal("troop_pulse.death.fixture", death_error, nil)
    if death_match ~= nil then
        local death_troop = death_match.config.troop_by_type[
            death_target.troop_type]
        local death_full_hp = death_troop.full_capacity_hp
            * death_match.config.rules.fixed_point_scale
        local death_amount = math.floor(
            death_full_hp * 10000
                / 2
                / death_match.config.rules.normal_troop_share_bp)
        death_match.sides.enemy.hero_by_id[
            death_target.hero_id].hp_fp = 1
        local applied, apply_payload = Match_ApplyEventBatch(
            death_match,
            death_match.last_batch_id + 1,
            0,
            {
                {
                    seq = 1,
                    kind = "normal_damage",
                    source_side = "own",
                    source_slot = death_source.index,
                    source_kind = "unit",
                    target_side = "enemy",
                    target_slot = death_target.index,
                    amount_fp = death_amount,
                },
            })
        expect_equal("troop_pulse.death.apply", applied, true)
        expect_equal(
            "troop_pulse.death.payload",
            type(apply_payload),
            "table")
        local changed = latest_troop_event(
            death_match, "squad.troop.changed")
        local death_event = latest_troop_event(
            death_match, "hero.died")
        expect_equal(
            "troop_pulse.death.changed_survivors",
            type(changed) == "table"
                and changed.payload.new_troop_count,
            50)
        expect_equal(
            "troop_pulse.death.returned_survivors",
            type(death_event) == "table"
                and death_event.payload.troop_returned,
            25)
    end

    local target_reset, reset_source, reset_target,
        target_reset_error =
        create_troop_pulse_fixture(2026080328, 2, 1)
    expect_equal(
        "troop_pulse.target_death.fixture",
        target_reset_error,
        nil)
    if target_reset ~= nil then
        Match_TroopPulseAdvanceInPlace(
            target_reset,
            "own",
            reset_source,
            0,
            1,
            {})
        target_reset.sides.enemy.hero_by_id[
            reset_target.hero_id].hp_fp = 1
        local applied, apply_payload = Match_ApplyEventBatch(
            target_reset,
            target_reset.last_batch_id + 1,
            0,
            {
                {
                    seq = 1,
                    kind = "direct_hero_damage",
                    source_side = "own",
                    source_slot = reset_source.index,
                    source_kind = "unit",
                    target_side = "enemy",
                    target_slot = reset_target.index,
                    amount_fp = 1,
                },
            })
        expect_equal("troop_pulse.target_death.apply", applied, true)
        expect_equal(
            "troop_pulse.target_death.payload",
            type(apply_payload),
            "table")
        expect_equal(
            "troop_pulse.target_death.reset_target",
            target_reset.sides.own.slots[
                reset_source.index].troop_target_entity_id,
            0)
        expect_equal(
            "troop_pulse.target_death.reset_due",
            target_reset.sides.own.slots[
                reset_source.index].troop_due_time_ms,
            0)
    end

    local retreat_match, retreat_source, _, retreat_error =
        create_troop_pulse_fixture(2026080329, 2, 1)
    expect_equal("troop_pulse.retreat.fixture", retreat_error, nil)
    if retreat_match ~= nil then
        Match_TroopPulseAdvanceInPlace(
            retreat_match,
            "own",
            retreat_source,
            0,
            1,
            {})
        local retreat_ok, retreat_payload =
            Match_ApplyRetreatLossInPlace(
                retreat_match,
                "own",
                "test",
                retreat_match.last_batch_id)
        expect_equal("troop_pulse.retreat.apply", retreat_ok, true)
        expect_equal(
            "troop_pulse.retreat.payload",
            type(retreat_payload),
            "table")
        expect_equal(
            "troop_pulse.retreat.reset_target",
            retreat_source.troop_target_entity_id,
            0)
        local retreat_event = latest_troop_event(
            retreat_match, "retreat.applied")
        expect_equal(
            "troop_pulse.retreat.event",
            type(retreat_event),
            "table")
        if type(retreat_event) == "table" then
            local slot_payload = retreat_event.payload.slots[1]
            expect_equal(
                "troop_pulse.retreat.old_count",
                slot_payload.old_troop_count,
                100)
            expect_equal(
                "troop_pulse.retreat.new_count",
                slot_payload.new_troop_count,
                80)
            expect_equal(
                "troop_pulse.retreat.old_visual",
                slot_payload.old_visual_count,
                5)
            expect_equal(
                "troop_pulse.retreat.new_visual",
                slot_payload.new_visual_count,
                4)
        end
    end
end

local function run_squad_presentation_contract_tests()
    local visual_count_available =
        type(Match_TroopVisualCount) == "function"
    expect_equal(
        "squad.visual_count.api",
        visual_count_available,
        true)
    local required = {
        { "hero_attack.timeline.api", "Match_HeroAttackStartInPlace" },
        { "hero_projectile.api", "Match_ProjectileAdvanceInPlace" },
        { "troop_pulse.api", "Match_TroopPulseAdvanceInPlace" },
        { "presentation_independence.api", "Match_HeroAttackAdvanceInPlace" },
    }
    for index = 1, #required do
        local item = required[index]
        local available = type(_G[item[2]]) == "function"
        expect_equal(item[1], available, true)
    end
    if not visual_count_available
            or Match_ConfigLoad == nil then
        return
    end

    Match_ConfigReset()
    local config, load_error = Match_ConfigLoad()
    expect_equal("squad.visual_count.config", load_error, nil)
    if config == nil then
        return
    end

    local expected = {
        { 0, 0 }, { 1, 1 }, { 19, 1 }, { 20, 1 }, { 39, 1 },
        { 40, 2 }, { 59, 2 }, { 60, 3 }, { 79, 3 },
        { 80, 4 }, { 99, 4 }, { 100, 5 },
    }
    for index = 1, #expected do
        local item = expected[index]
        local actual, visual_error =
            Match_TroopVisualCount(config, item[1])
        expect_equal(
            "squad.visual_count.boundary." .. tostring(item[1]),
            visual_error,
            nil)
        expect_equal(
            "squad.visual_count.value." .. tostring(item[1]),
            actual,
            item[2])
    end
    for index = 1, #({ -1, 1.5, 101 }) do
        local troop_count = ({ -1, 1.5, 101 })[index]
        local actual, visual_error =
            Match_TroopVisualCount(config, troop_count)
        expect_equal(
            "squad.visual_count.invalid_value." .. tostring(index),
            actual,
            nil)
        expect_equal(
            "squad.visual_count.invalid_error." .. tostring(index),
            visual_error ~= nil,
            true)
    end
    run_hero_attack_timeline_tests()
    run_troop_pulse_tests()
end

function Match_RunSelfTest()
    reset()
    if MatchSetup_CreateFromProfile == nil
            and Include ~= nil then
        Include("modules/match_setup/match_setup_flow.lua")
    end
    for i = 1, #REQUIRED_API do
        local name = REQUIRED_API[i]
        expect_equal("api." .. name, _G[name] ~= nil, true)
    end
    run_config_tests()
    run_setup_tests()
    run_formation_navigation_tests()
    run_effect_combat_tests()
    run_siege_tests()
    run_bot_tests()
    run_model_tests()
    run_damage_tests()
    run_runtime_tests()
    run_direction_semantic_tests()
    run_squad_presentation_contract_tests()
    run_deterministic_auto_tests()
    run_full_simulation_tests()
    return {
        ok = #Match_SelfTestState.failures == 0,
        tests = Match_SelfTestState.tests,
        failures = Match_SelfTestState.failures,
        trace_hash = Match_SelfTestState.trace_hash,
    }
end

function Match_RunSelfTestText()
    local result = Match_RunSelfTest()
    if result.ok then
        return string.format(
            "MATCH_SELFTEST_PASS tests=%d hash=%s",
            result.tests,
            result.trace_hash)
    end
    return string.format(
        "MATCH_SELFTEST_FAIL tests=%d first=%s",
        result.tests,
        tostring(result.failures[1]))
end
