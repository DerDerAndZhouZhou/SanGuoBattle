-- ============================================================
-- main.lua - 业务层入口（ui/main/·五层重组 v3 2026-06-17）
-- 由 LuaHost 在加载 scripts/modulelist.xml（框架层）之后 include 执行
-- 职责：加载业务模块层(modules/) + UI 层(ui/) 的 modulelist → 再驱动各 Init
-- ============================================================

print("[main] 加载业务模块清单 (modules/ + ui/)")
LoadModuleListFromFile("modules/modulelist.xml")
LoadModuleListFromFile("ui/modulelist.xml")
LoadAllModule()

print("[main] 启动业务初始化（Agent D Phase 1 Step 6-8）")

-- 表现层门面（Agent E 已就位，最先初始化以备其他模块调用）
if Feedback_Init ~= nil then Feedback_Init() end

-- 统一随机池系统（须在 merge/stash init 之前；ScriptFormula 在 Pool 之前）
if ScriptFormula_Init ~= nil then ScriptFormula_Init() end
if Pool_Init ~= nil then Pool_Init() end

-- 数值 / 规则 manager（无相互依赖）
if Economy_Init ~= nil then Economy_Init(60) end  -- 默认 60 金（进对局后 Battle_OnSceneReady 会按 level 重新 Init）
if Synthesis_Init ~= nil then Synthesis_Init() end
if Rogue_Init ~= nil then Rogue_Init() end

-- 实例 / 攻击 / 怪
if Unit_Init ~= nil then Unit_Init() end
if Unit_ValidateKindSync ~= nil then Unit_ValidateKindSync() end  -- Phase 2.2 type/unit_kind 一致性校验
if Bond_Init ~= nil then Bond_Init() end  -- Task 2.8 羁绊（须在 Unit_Spawn 触发前初始化）
if Synergy_Init ~= nil then Synergy_Init() end  -- Phase4 计数羁绊（trait_synergy）
if Shop_Init ~= nil then Shop_Init() end  -- Phase4-D 抽卡买卡商店
if Attack_Init ~= nil then Attack_Init() end
if Enemy_Init ~= nil then Enemy_Init() end

-- 拖拽 / 合成 / 放置
if Drag_Init ~= nil then Drag_Init() end
if Place_Init ~= nil then Place_Init() end
if Merge_Init ~= nil then Merge_Init() end

-- 营地（依赖 Economy）
if Camp_Init ~= nil then Camp_Init(1) end

-- 主战循环
if Wave_Init ~= nil then Wave_Init() end
-- Battle_Init 由 Battle_OnSceneReady 触发（C# BattleSceneController.TryEnterReady），
-- 启动期不主动调（避免与场景外初始化冲突）。

-- Phase 2.10 伤害统计：启动期先 clear（每波 Wave_Start 还会再调一次）
if DamageStats_Init ~= nil then DamageStats_Init() end

-- Task 2.7 技能卡：启动期先 clear（Battle_OnSceneReady / Wave_Start 仍会再调）
if SkillCard_Init ~= nil then SkillCard_Init() end

print("[main] 业务启动完成")
