-- 职责：接收 Battle 进程级 shutdown 命令，按依赖反方向关闭业务 Service。
-- 边界：Battle OS Process 内的控制 Service；只持有本进程 Service handle。
-- 输入/输出：configure(handles) 注入 Query/Manager/Dispatch -> shutdown 返回 FlyWowResult。
-- 不负责：不处理客户端请求、不直接解析 SIGTERM；超时兜底由外部脚本负责。
local cluster = require "skynet.cluster"
local skynet = require "skynet.manager"
local result = require "flywow_result"

local module_state = {
    configured = false,
    shutting_down = false, -- 已开始关闭；yield 期间重复请求不得确认成功。
    shutdown_result = nil, -- 最终结果保存后复用，失败不会被重复调用覆盖。
    shutdown_handles = nil, -- configure 注入的 Query、Manager 和 Dispatch handles，停机时按依赖顺序调用。
}

local function configure(shutdown_handles)
    assert(not module_state.configured, "battle shutdown already configured")
    assert(type(shutdown_handles) == "table", "shutdown handles are required")
    assert(math.type(shutdown_handles.query_service) == "integer" and
        math.type(shutdown_handles.battle_mgr) == "integer" and
        math.type(shutdown_handles.dispatcher) == "integer",
        "invalid battle shutdown handles")
    module_state.shutdown_handles = shutdown_handles
    module_state.configured = true
    cluster.register("battle_shutdown", skynet.self())
    return true
end

--- 停止业务并刷新日志；RPC 会 yield，期间请求不能取得成功确认。
---@return FlyWowResult<nil> stopped 最终失败保持原码；进行中返回 BATTLE_SHUTDOWN_IN_PROGRESS。
local function shutdown()
    assert(module_state.configured, "battle shutdown is not configured")
    if module_state.shutting_down then
        return module_state.shutdown_result or
            result.failure("BATTLE_SHUTDOWN_IN_PROGRESS", "Battle 正在关闭")
    end
    module_state.shutting_down = true

    -- RPC/日志适配是异常边界；保存最终结果，重复请求不会重新执行已完成的释放。
    local ok, stopped = pcall(function()
        skynet.call(module_state.shutdown_handles.dispatcher, "lua", "shutdown")
        skynet.call(module_state.shutdown_handles.battle_mgr, "lua", "shutdown")
        skynet.call(module_state.shutdown_handles.query_service, "lua", "shutdown")
        skynet.error("BATTLE_SHUTDOWN_COMPLETE")
        return require("flywow_logger").flush()
    end)
    module_state.shutdown_result = ok and stopped or
        result.failure("BATTLE_SHUTDOWN_FAILED", tostring(stopped))
    return module_state.shutdown_result
end

skynet.start(function()
    skynet.dispatch("lua", function(_, _, command, payload)
        if command == "configure" then
            skynet.retpack(configure(payload))
            return
        end
        if command == "ready" then
            skynet.retpack(module_state.configured)
            return
        end
        if command == "shutdown" then
            local stopped = shutdown()
            skynet.retpack(stopped)
            if not stopped.ok then
                return
            end
            -- 让调用方先收到返回值，再结束整个 Battle Runtime。
            skynet.fork(function()
                skynet.sleep(10)
                skynet.abort()
            end)
            return
        end
        error("unknown battle shutdown command: " .. tostring(command))
    end)
end)
