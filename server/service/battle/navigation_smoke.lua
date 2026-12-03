-- 职责：在单个 Skynet Lua State 中验证地图、Context、Path 与动态占位接线。
-- 边界：Server Test/Debug Service；不参与正式 Battle 或 Gateway 接入。
-- 输入/输出：已发布 Battle_1001 BMAP -> NAVIGATION_SMOKE_OK 或明确错误。
-- 生命周期：运行一次；查询 Service 先加载地图，本 Service 验证后退出。
-- 不负责：不计算 AI/伤害，不编写 Replay，不做性能测试。
local skynet = require "skynet"
local battle_nav = require "flywow_navigation"
local sharedata = require "skynet.sharedata"
local battle_config = require "config.battle"

-- 检查统一结果并提取载荷，失败时终止 Smoke。
-- value/error 属于本次同步调用；成功返回原值，失败抛错终止此检查；不 I/O、不 yield。
local function require_nav(result)
    assert(result.ok, result.code and (result.code .. ": " .. result.message) or "navigation call failed")
    return result.value
end

-- 等待同进程地图加载完成，然后在当前 Lua State 执行同步 Native 查询。
-- 无参数；成功输出 marker；启动阶段可 yield，导航调用本身不 yield。
skynet.start(function()
    sharedata.new("battle.unit_profiles", battle_config.unit_profiles)
    -- 保存 load_navigation_profiles 的执行结果；失败码保留给当前调用流程处理。
    local profiles_loaded_result = battle_nav.load_navigation_profiles(battle_config.navigation_profiles)
    local profiles_loaded, profiles_error = profiles_loaded_result.value, not profiles_loaded_result.ok and profiles_loaded_result or nil
    assert(profiles_loaded,
           profiles_error and (profiles_error.code .. ": " .. profiles_error.message) or
               "load_navigation_profiles failed")

    -- 数据准备：先启动并等待地图查询 Service。
    local query_service = skynet.newservice("battle/navigation_query")
    assert(skynet.call(query_service, "lua", "ready"))

    -- Query Service 已在启动阶段加载共享 Profile；这里只创建本次 smoke 的 Context。
    local context = require_nav(battle_nav.new_context(1001))

    local start = { x_mm = -11000, y_mm = 0, z_mm = 4000 }
    local target = { x_mm = 11000, y_mm = 0, z_mm = -4000 }

    start = require_nav(context:place_unit(1, 1001, start))
    target = require_nav(context:place_unit(1, 2001, target))

    -- 核心计算：提交路径查询并打印可复核结果。
    local path = require_nav(context:find_path_to_range(
        1,
        start,
        target,
        900,
        1001))

    print("PATH_OK count=", (path:count()).value, " length_mm=", (path:length_mm()).value)
    for i = 1, (path:count()).value do
        local p = (path:world_point(i)).value
        print(i, p.x_mm, p.y_mm, p.z_mm)
    end

    -- 状态修改：验证同一 handle 的占位更新和释放。
    -- 同 Cell Move 验证首次占位仍可由同一 handle 提交；跨格移动由 Native 测试覆盖。
    start = require_nav(context:move_unit(1, 1001, start, start))
    require_nav(context:release_unit(1001))
    require_nav(context:release_unit(2001))
    context:close()
    skynet.error("NAVIGATION_SMOKE_OK")
    skynet.exit()
end)
