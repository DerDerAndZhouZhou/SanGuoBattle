local function path_is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

local function path_cell_free(
        row, col, rows, cols, blocked_fn)
    if row < 1 or row > rows
            or col < 1 or col > cols then
        return false
    end
    return blocked_fn == nil
        or blocked_fn(row, col) ~= true
end

local function path_try_axis_order(
        rows, cols, start_row, start_col,
        target_row, target_col, blocked_fn, horizontal_first)
    local result = {
        { r = start_row, c = start_col },
    }
    local row = start_row
    local col = start_col
    local function step_to(
            row_delta, col_delta, end_row, end_col)
        while row ~= end_row or col ~= end_col do
            row = row + row_delta
            col = col + col_delta
            if not path_cell_free(
                    row, col, rows, cols, blocked_fn) then
                return false
            end
            result[#result + 1] = {
                r = row,
                c = col,
            }
        end
        return true
    end

    local row_delta = target_row > start_row and 1 or -1
    local col_delta = target_col > start_col and 1 or -1
    if horizontal_first then
        if col ~= target_col
                and not step_to(
                    0, col_delta, row, target_col) then
            return nil
        end
        if row ~= target_row
                and not step_to(
                    row_delta, 0, target_row, col) then
            return nil
        end
    else
        if row ~= target_row
                and not step_to(
                    row_delta, 0, target_row, col) then
            return nil
        end
        if col ~= target_col
                and not step_to(
                    0, col_delta, row, target_col) then
            return nil
        end
    end
    return result
end

local function path_cell_id(row, col, cols)
    return (row - 1) * cols + col
end

local function path_bfs(
        rows, cols, start_row, start_col,
        target_row, target_col, blocked_fn)
    local queue = {}
    local parent = {}
    local visited = {}
    local start_id = path_cell_id(
        start_row, start_col, cols)
    local target_id = path_cell_id(
        target_row, target_col, cols)
    local head = 1
    local tail = 1
    queue[1] = start_id
    visited[start_id] = true
    parent[start_id] = 0

    local offsets = {
        { 0, 1 },
        { 0, -1 },
        { 1, 0 },
        { -1, 0 },
    }
    while head <= tail do
        local cell_id = queue[head]
        head = head + 1
        if cell_id == target_id then
            break
        end
        local row = math.floor(
            (cell_id - 1) / cols) + 1
        local col = cell_id - (row - 1) * cols
        for offset_index = 1, #offsets do
            local offset = offsets[offset_index]
            local next_row = row + offset[1]
            local next_col = col + offset[2]
            if path_cell_free(
                    next_row,
                    next_col,
                    rows,
                    cols,
                    blocked_fn) then
                local next_id = path_cell_id(
                    next_row, next_col, cols)
                if not visited[next_id] then
                    visited[next_id] = true
                    parent[next_id] = cell_id
                    tail = tail + 1
                    queue[tail] = next_id
                end
            end
        end
    end
    if not visited[target_id] then
        return nil
    end

    local reverse = {}
    local cursor = target_id
    while cursor ~= 0 do
        reverse[#reverse + 1] = cursor
        cursor = parent[cursor]
    end
    local result = {}
    for index = #reverse, 1, -1 do
        local cell_id = reverse[index]
        local row = math.floor(
            (cell_id - 1) / cols) + 1
        result[#result + 1] = {
            r = row,
            c = cell_id - (row - 1) * cols,
        }
    end
    return result
end

-- Pure board contract. The caller owns dimensions and occupancy.
-- The returned path includes both the start and target cells.
function Path_Find(
        rows, cols, start_row, start_col,
        target_row, target_col, blocked_fn)
    if not path_is_integer(rows)
            or not path_is_integer(cols)
            or not path_is_integer(start_row)
            or not path_is_integer(start_col)
            or not path_is_integer(target_row)
            or not path_is_integer(target_col)
            or rows <= 0
            or cols <= 0 then
        return nil
    end
    if not path_cell_free(
            start_row,
            start_col,
            rows,
            cols,
            function() return false end)
            or not path_cell_free(
                target_row,
                target_col,
                rows,
                cols,
                blocked_fn) then
        return nil
    end
    if start_row == target_row
            and start_col == target_col then
        return {
            { r = start_row, c = start_col },
        }
    end

    local result = path_try_axis_order(
        rows,
        cols,
        start_row,
        start_col,
        target_row,
        target_col,
        blocked_fn,
        true)
    if result ~= nil then
        return result
    end
    result = path_try_axis_order(
        rows,
        cols,
        start_row,
        start_col,
        target_row,
        target_col,
        blocked_fn,
        false)
    if result ~= nil then
        return result
    end
    return path_bfs(
        rows,
        cols,
        start_row,
        start_col,
        target_row,
        target_col,
        blocked_fn)
end

print("[pathfind] pure explicit-board pathfinding loaded")
