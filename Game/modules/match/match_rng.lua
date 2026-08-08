local MATCH_UINT32_MOD = 4294967296

local function rng_is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

local function rng_normalize_u32(value)
    if not rng_is_integer(value) then
        return nil
    end
    local normalized = value % MATCH_UINT32_MOD
    if normalized < 0 then
        normalized = normalized + MATCH_UINT32_MOD
    end
    return normalized
end

function Match_StableHash32(value)
    local text = tostring(value or "")
    local hash = 2166136261
    for index = 1, #text do
        hash = ((hash ~ string.byte(text, index)) * 16777619)
            & 0xffffffff
    end
    return hash
end

function Match_SeedFromProfile(local_id, match_sequence)
    if type(local_id) ~= "string" or local_id == "" then
        return nil, "profile_local_id_invalid"
    end
    if not rng_is_integer(match_sequence) or match_sequence < 0 then
        return nil, "profile_match_sequence_invalid"
    end
    return Match_StableHash32(
        local_id .. "\31" .. tostring(match_sequence)), nil
end

function Match_RngDerive(seed, stream_name)
    local normalized = rng_normalize_u32(seed)
    if normalized == nil then
        return nil, "rng_seed_invalid"
    end
    if type(stream_name) ~= "string" or stream_name == "" then
        return nil, "rng_stream_invalid"
    end
    return Match_StableHash32(
        tostring(normalized) .. "\31" .. stream_name), nil
end

function Match_RngCreate(seed)
    local normalized = rng_normalize_u32(seed)
    if normalized == nil then
        return nil, "rng_seed_invalid"
    end
    return {
        state = normalized,
        draws = 0,
    }, nil
end

function Match_RngClone(rng)
    if type(rng) ~= "table"
            or rng_normalize_u32(rng.state) == nil
            or not rng_is_integer(rng.draws)
            or rng.draws < 0 then
        return nil, "rng_state_invalid"
    end
    return {
        state = rng.state,
        draws = rng.draws,
    }, nil
end

function Match_RngNextUInt(rng)
    if type(rng) ~= "table"
            or rng_normalize_u32(rng.state) == nil
            or not rng_is_integer(rng.draws)
            or rng.draws < 0 then
        return nil, "rng_state_invalid"
    end
    rng.state = (rng.state * 1664525 + 1013904223)
        & 0xffffffff
    rng.draws = rng.draws + 1
    return rng.state, nil
end

function Match_RngNextInt(rng, minimum, maximum)
    if not rng_is_integer(minimum)
            or not rng_is_integer(maximum)
            or maximum < minimum then
        return nil, "rng_range_invalid"
    end
    local span = maximum - minimum + 1
    if span <= 0 or span > MATCH_UINT32_MOD then
        return nil, "rng_range_invalid"
    end
    local limit = MATCH_UINT32_MOD
        - (MATCH_UINT32_MOD % span)
    while true do
        local value, value_error = Match_RngNextUInt(rng)
        if value == nil then
            return nil, value_error
        end
        if value < limit then
            return minimum + (value % span), nil
        end
    end
end

function Match_RngShuffle(rng, values)
    if type(values) ~= "table" then
        return nil, "rng_values_invalid"
    end
    local result = {}
    for index = 1, #values do
        result[index] = values[index]
    end
    for index = #result, 2, -1 do
        local swap_index, index_error =
            Match_RngNextInt(rng, 1, index)
        if swap_index == nil then
            return nil, index_error
        end
        result[index], result[swap_index] =
            result[swap_index], result[index]
    end
    return result, nil
end

function Match_RngSample(rng, values, count)
    if type(values) ~= "table"
            or not rng_is_integer(count)
            or count < 0
            or count > #values then
        return nil, "rng_sample_invalid"
    end
    local shuffled, shuffle_error =
        Match_RngShuffle(rng, values)
    if shuffled == nil then
        return nil, shuffle_error
    end
    local result = {}
    for index = 1, count do
        result[index] = shuffled[index]
    end
    return result, nil
end

print("[match_rng] deterministic 32-bit PRNG loaded")
