-- pathfind.lua — 网格寻路（R2 玩家移动切片，2026-06-11）
-- 设计：structure-redesign 块2.2 — 拖到目标格自动算路径，L 形/曼哈顿优先（例 (1,1)→(2,5)
--   走 (1,1)…(1,5)→(2,5)），自动绕过己方单位；L 形两向都堵 → BFS 最短路兜底；都不通 → nil。
-- 技术：tech-research 块2.2 — 整数 cellId（(r-1)*cols+c）+ 模块级定长数组复用，禁字符串 key
--   （每次寻路 ~80 次 string 分配的隐藏 GC）。8×10=80 格，BFS 上限极小。
-- 约定：仅 1×1 单位（块2.4-(2) 角色/器械占 1 格；建筑不可移动不走寻路）。
-- 命名：AGENTS.md §6 — 全局 Path_*；状态用幂等 table。

Path_State = Path_State or {
    -- BFS 复用数组（按 rows*cols 容量懒扩；元素按本次寻路逐格覆盖，用 visit 代标记免清零）
    queue   = {},   -- BFS 队列（cellId）
    parent  = {},   -- cellId → 父 cellId（0=起点）
    visited = {},   -- cellId → 本次寻路代号（==Path_State.stamp 才算访问过，免逐格清零）
    stamp   = 0,
}

-- blocked_fn(r, c) → true=不可通行。出界判定在内部做，blocked_fn 只管占用。
local function _cell_free(r, c, rows, cols, blocked_fn)
    if r < 1 or r > rows or c < 1 or c > cols then return false end
    return not blocked_fn(r, c)
end

-- 尝试 L 形路径：先走 leg1 再走 leg2（不含起点格的通行检查——起点是自己）。
-- horiz_first=true: (sr,sc)→(sr,tc)→(tr,tc)；false: (sr,sc)→(tr,sc)→(tr,tc)
-- 返回 path 数组 {{r,c},...}（含起点与终点）或 nil。
local function _try_L(sr, sc, tr, tc, rows, cols, blocked_fn, horiz_first)
    local path = { { r = sr, c = sc } }
    local r, c = sr, sc
    local function step_to(dr, dc, er, ec)
        while r ~= er or c ~= ec do
            r = r + dr; c = c + dc
            if not _cell_free(r, c, rows, cols, blocked_fn) then return false end
            path[#path + 1] = { r = r, c = c }
        end
        return true
    end
    if horiz_first then
        if not step_to(0, (tc > sc) and 1 or -1, sr, tc) then return nil end
        if not step_to((tr > sr) and 1 or -1, 0, tr, tc) then return nil end
    else
        if not step_to((tr > sr) and 1 or -1, 0, tr, sc) then return nil end
        if not step_to(0, (tc > sc) and 1 or -1, tr, tc) then return nil end
    end
    return path
end

-- BFS 最短路（4 邻接）。返回 path 数组或 nil。
local function _bfs(sr, sc, tr, tc, rows, cols, blocked_fn)
    local S = Path_State
    S.stamp = S.stamp + 1
    local stamp = S.stamp
    local queue, parent, visited = S.queue, S.parent, S.visited

    local function cid(r, c) return (r - 1) * cols + c end
    local sid, tid = cid(sr, sc), cid(tr, tc)

    local head, tail = 1, 1
    queue[1] = sid
    visited[sid] = stamp
    parent[sid] = 0

    -- 邻接偏移（行优先水平展开 → 倾向 L 形观感）
    while head <= tail do
        local cur = queue[head]; head = head + 1
        if cur == tid then break end
        local cr = math.floor((cur - 1) / cols) + 1
        local cc = cur - (cr - 1) * cols
        -- 右/左/下/上
        local function try_push(nr, nc)
            if _cell_free(nr, nc, rows, cols, blocked_fn) then
                local nid = cid(nr, nc)
                if visited[nid] ~= stamp then
                    visited[nid] = stamp
                    parent[nid] = cur
                    tail = tail + 1
                    queue[tail] = nid
                end
            end
        end
        try_push(cr, cc + 1); try_push(cr, cc - 1)
        try_push(cr + 1, cc); try_push(cr - 1, cc)
    end

    if visited[tid] ~= stamp then return nil end
    -- 回溯（倒序收集再翻转）
    local rev = {}
    local cur = tid
    while cur ~= 0 do
        rev[#rev + 1] = cur
        cur = parent[cur]
    end
    local path = {}
    for i = #rev, 1, -1 do
        local id = rev[i]
        local r = math.floor((id - 1) / cols) + 1
        path[#path + 1] = { r = r, c = id - (r - 1) * cols }
    end
    return path
end

-- 入口：(sr,sc)→(tr,tc) 寻路。blocked_fn(r,c)→true=占用（调用方负责排除自己/目标语义）。
-- 返回 path = {{r=..,c=..}, ...}（含起终点；起终点相同时返回单元素数组）或 nil（不可达）。
function Path_Find(sr, sc, tr, tc, blocked_fn)
    -- GridState 未初始化时 rows/cols=0（Lua 0 truthy，`or` 兜底失效）→ 显式 <=0 兜底 8×10（审查 G）
    local rows = (GridState_State and GridState_State.rows) or 0
    local cols = (GridState_State and GridState_State.cols) or 0
    if rows <= 0 then rows = 8 end
    if cols <= 0 then cols = 10 end
    if sr == tr and sc == tc then return { { r = sr, c = sc } } end
    if not _cell_free(tr, tc, rows, cols, blocked_fn) then return nil end
    -- L 形优先（块2.2 示例 = 横向优先）
    local p = _try_L(sr, sc, tr, tc, rows, cols, blocked_fn, true)
    if p ~= nil then return p end
    p = _try_L(sr, sc, tr, tc, rows, cols, blocked_fn, false)
    if p ~= nil then return p end
    -- 兜底 BFS 最短路
    return _bfs(sr, sc, tr, tc, rows, cols, blocked_fn)
end

print("[pathfind] loaded")

