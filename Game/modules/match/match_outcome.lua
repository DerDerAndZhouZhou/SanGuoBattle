function Match_CountAliveHeroes(side)
    local count = 0
    for index = 1, #side.heroes do
        if side.heroes[index].alive then
            count = count + 1
        end
    end
    return count
end

function Match_CountActiveSlots(side)
    local count = 0
    for index = 1, #side.slots do
        if side.slots[index].hero_id ~= 0 then
            count = count + 1
        end
    end
    return count
end

function Match_RemainingTroops(side)
    local count = side.reserve_troops
    for index = 1, #side.slots do
        count = count + side.slots[index].troop_count
    end
    return count
end

function Match_EffectivePowerBp(match, side_id)
    local side = match.sides[side_id]
    if side == nil then
        return nil, "side_invalid"
    end
    local rules = match.config.rules
    local total = 0
    for index = 1, rules.active_slot_count do
        local slot = side.slots[index]
        if slot.hero_id ~= 0 then
            local hero = side.hero_by_id[slot.hero_id]
            local troop_power = math.floor(
                rules.effective_power_troop_bp
                    * slot.troop_count
                    / rules.slot_troop_cap)
            local hero_power = math.floor(
                rules.effective_power_hero_bp
                    * hero.hp_fp
                    / hero.max_hp_fp)
            total = total + troop_power + hero_power
        end
    end
    return math.floor(total / rules.active_slot_count), nil
end

function Match_LossScoreFp(match, side_id)
    local side = match.sides[side_id]
    if side == nil then
        return nil, "side_invalid"
    end
    local camp = side.fortifications.camp
    local camp_template = match.config.fort_by_kind.camp
    local camp_lost = camp.max_hp_fp - camp.hp_fp
    local camp_score = math.floor(
        camp_lost
            * camp_template.full_loss_score_fp
            / camp.max_hp_fp)
    local fortification_score = 0
    local fortifications =
        side.fortifications.ordered
    for index = 1, #fortifications do
        local building = fortifications[index]
        if building.kind ~= "camp" then
            local lost =
                building.max_hp_fp - building.hp_fp
            fortification_score =
                fortification_score
                + math.floor(
                    lost
                        * building
                            .full_loss_score_fp
                        / building.max_hp_fp)
        end
    end

    local hero_score = 0
    for index = 1, #side.heroes do
        local hero = side.heroes[index]
        local lost = hero.max_hp_fp - hero.hp_fp
        hero_score = hero_score + math.floor(
            lost
                * match.config.rules.hero_full_loss_score_fp
                / hero.max_hp_fp)
    end

    local troop_score = side.permanent_troop_loss
        * match.config.rules.soldier_loss_score_fp
    local total_score = camp_score
        + fortification_score
        + hero_score
        + troop_score
    return total_score, {
        total_fp = total_score,
        camp_fp = camp_score,
        fortification_fp = fortification_score,
        hero_fp = hero_score,
        troop_fp = troop_score,
    }
end

local function result_for_winner(winner, reason, details)
    local loser = nil
    if winner == "own" then
        loser = "enemy"
    elseif winner == "enemy" then
        loser = "own"
    end
    return {
        winner = winner,
        loser = loser,
        reason = reason,
        details = details or {},
    }
end

function Match_DetermineLossResult(match, reason)
    local own_score, own_details = Match_LossScoreFp(match, "own")
    local enemy_score, enemy_details = Match_LossScoreFp(match, "enemy")
    local details = {
        scores = {
            own = own_details,
            enemy = enemy_details,
        },
        tiebreak = "loss_score",
    }
    if own_score < enemy_score then
        return result_for_winner("own", reason, details)
    end
    if enemy_score < own_score then
        return result_for_winner("enemy", reason, details)
    end

    local own_side = match.sides.own
    local enemy_side = match.sides.enemy
    local own_camp = own_side.fortifications.camp.hp_fp
    local enemy_camp = enemy_side.fortifications.camp.hp_fp
    details.tiebreak = "camp_hp"
    if own_camp > enemy_camp then
        return result_for_winner("own", reason, details)
    end
    if enemy_camp > own_camp then
        return result_for_winner("enemy", reason, details)
    end

    local own_alive = Match_CountAliveHeroes(own_side)
    local enemy_alive = Match_CountAliveHeroes(enemy_side)
    details.tiebreak = "alive_heroes"
    if own_alive > enemy_alive then
        return result_for_winner("own", reason, details)
    end
    if enemy_alive > own_alive then
        return result_for_winner("enemy", reason, details)
    end

    local own_troops = Match_RemainingTroops(own_side)
    local enemy_troops = Match_RemainingTroops(enemy_side)
    details.tiebreak = "remaining_troops"
    if own_troops > enemy_troops then
        return result_for_winner("own", reason, details)
    end
    if enemy_troops > own_troops then
        return result_for_winner("enemy", reason, details)
    end

    details.tiebreak = "draw"
    return result_for_winner("draw", reason, details)
end

function Match_DetermineImmediateResult(match, batch_context)
    local own_side = match.sides.own
    local enemy_side = match.sides.enemy
    local own_all_dead = Match_CountAliveHeroes(own_side) == 0
    local enemy_all_dead = Match_CountAliveHeroes(enemy_side) == 0
    local own_camp_dead = own_side.fortifications.camp.hp_fp == 0
    local enemy_camp_dead = enemy_side.fortifications.camp.hp_fp == 0
    local context = batch_context or {}
    local camp_sources = context.camp_damage_sources
        or { own = false, enemy = false }
    local camp_destroyed = context.camp_destroyed
        or { own = false, enemy = false }

    if own_all_dead and enemy_all_dead then
        return result_for_winner("draw", "mutual_hero_elimination")
    end
    if own_camp_dead and enemy_camp_dead then
        return result_for_winner("draw", "mutual_camp_destruction")
    end
    if own_camp_dead and enemy_all_dead
            and camp_destroyed.own and camp_sources.enemy then
        return result_for_winner("draw", "siege_trade")
    end
    if enemy_camp_dead and own_all_dead
            and camp_destroyed.enemy and camp_sources.own then
        return result_for_winner("draw", "siege_trade")
    end
    if own_camp_dead then
        return result_for_winner("enemy", "camp_destroyed")
    end
    if enemy_camp_dead then
        return result_for_winner("own", "camp_destroyed")
    end
    if own_all_dead then
        return result_for_winner("enemy", "all_heroes_dead")
    end
    if enemy_all_dead then
        return result_for_winner("own", "all_heroes_dead")
    end
    return nil
end

function Match_DetermineRoundResult(match, reason)
    local own_active = Match_CountActiveSlots(match.sides.own)
    local enemy_active = Match_CountActiveSlots(match.sides.enemy)
    if own_active == 0 and enemy_active == 0 then
        return {
            winner = "draw",
            reason = "mutual_active_elimination",
            siege_eligible = false,
        }
    end
    if own_active == 0 then
        return {
            winner = "enemy",
            reason = "active_elimination",
            siege_eligible = true,
        }
    end
    if enemy_active == 0 then
        return {
            winner = "own",
            reason = "active_elimination",
            siege_eligible = true,
        }
    end

    if reason == "round_watchdog" then
        local own_power = Match_EffectivePowerBp(match, "own")
        local enemy_power = Match_EffectivePowerBp(match, "enemy")
        if own_power > enemy_power then
            return {
                winner = "own",
                reason = reason,
                siege_eligible = true,
                power = { own = own_power, enemy = enemy_power },
            }
        end
        if enemy_power > own_power then
            return {
                winner = "enemy",
                reason = reason,
                siege_eligible = true,
                power = { own = own_power, enemy = enemy_power },
            }
        end
        return {
            winner = "draw",
            reason = reason,
            siege_eligible = false,
            power = { own = own_power, enemy = enemy_power },
        }
    end

    return {
        winner = "draw",
        reason = reason or "manual",
        siege_eligible = false,
    }
end
