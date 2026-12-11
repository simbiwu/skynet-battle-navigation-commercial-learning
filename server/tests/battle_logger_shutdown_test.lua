-- 职责：验证 Logger 刷新失败不会被重复关闭或进行中请求改报成功。
-- 参数为宿主仓库绝对路径；通过服务入口 mock 驱动真实关闭协调器。
local root = assert(arg[1])
package.path = root .. "/server/third_party/skynet-flywow/common/lualib/?.lua;" .. package.path
local result = require "flywow_result"
local dispatch
local returned
local forks = 0
local calls = 0
local reentered = false
local mock =
{
    start = function(callback) callback() end,
    dispatch = function(_, callback) dispatch = callback end,
    self = function() return 1 end,
    retpack = function(value) returned = value end,
    error = function() end,
    fork = function() forks = forks + 1 end,
    call = function()
        calls = calls + 1
        if not reentered then
            reentered = true
            dispatch(0, 0, "shutdown")
            assert(returned.code == "BATTLE_SHUTDOWN_IN_PROGRESS")
            assert(forks == 0)
        end
    end,
}
package.loaded["skynet.manager"] = mock
package.loaded["skynet.cluster"] = {register = function() end}
package.loaded.flywow_logger =
{
    flush = function()
        return result.failure("LOGGER_FLUSH_FAILED", "disk failure")
    end,
}
dofile(root .. "/server/service/battle/shutdown_coordinator.lua")
dispatch(0, 0, "configure", {dispatcher = 1, battle_mgr = 2, query_service = 3})
dispatch(0, 0, "shutdown")
local failed = returned
assert(not failed.ok and failed.code == "LOGGER_FLUSH_FAILED")
assert(calls == 3 and forks == 0)
dispatch(0, 0, "shutdown")
assert(returned == failed and calls == 3 and forks == 0)
-- 独立实例验证成功关闭；重入状态由新实例重新开始。
reentered = false
package.loaded.flywow_logger.flush = function() return result.success() end
dofile(root .. "/server/service/battle/shutdown_coordinator.lua")
dispatch(0, 0, "configure", {dispatcher = 1, battle_mgr = 2, query_service = 3})
dispatch(0, 0, "shutdown")
assert(returned.ok and forks == 1)
print("BATTLE_LOGGER_SHUTDOWN_OK")
