--- 职责：验证当前 Proxy 的 send_data 请求、send_response 回包、广播和 close，以及输入/启动失败边界。
--- 边界：Unit Test；加载真实 Proxy，替换 Skynet/Cluster，不冒充真实网络验证。
--- 输入/输出：Server 根目录 -> PROXY_SEND_DATA_UNIT_OK 或断言失败。
--- 生命周期：每场景重新加载入口；消息记录有界，不创建路由表或等待业务协程。
local root = assert(arg[1])
package.path = root .. "/?.lua;" .. root .. "/third_party/skynet-flywow/common/lualib/?.lua;" .. package.path

--- 创建独立调度替身；只允许启动ready同步调用，数据平面不能等待或创建后台任务。
---@return table 由测试独占的消息记录与分发入口。
local function scenario()
    local test = { local_sends = {}, remote_sends = {}, errors = {}, returns = {} }
    local skynet, cluster = {}, {}
    local gateway_proxy_config =
    {
        cluster =
        {
            remote_node = "battle", remote_service = "battle_dispatch",
            remote_address = "127.0.0.1:2528", local_listen = 2527,
            max_clients = 64, proxy_service = "gateway_proxy",
        },
    }
    function skynet.self() return 77 end
    function skynet.name(name, handle) assert(name == ".gateway_proxy" and handle == 77) end
    function skynet.start(fn) fn() end
    function skynet.dispatch(protocol, fn)
        assert(protocol == "lua")
        test.dispatch = fn
    end
    function skynet.retpack(value) test.returns[#test.returns + 1] = value end
    function skynet.error(message, detail)
        test.errors[#test.errors + 1] = tostring(message) .. tostring(detail)
    end
    function skynet.send(handle, protocol, command, record)
        assert(protocol == "lua")
        if test.fail_local then return nil end
        test.local_sends[#test.local_sends + 1] =
        {
            handle = handle, command = command, record = record,
        }
        return 0
    end
    function skynet.wait() error("Proxy must not wait") end
    function skynet.wakeup() error("Proxy must not wake request coroutines") end
    function skynet.fork() error("Proxy must not create background tasks") end
    function cluster.reload(nodes)
        assert(nodes.battle == gateway_proxy_config.cluster.remote_address)
    end
    function cluster.open(port, limit)
        assert(port == 2527 and limit == 64)
    end
    function cluster.register(name, handle)
        assert(name == "gateway_proxy" and handle == 77)
    end
    function cluster.call(node, service, command)
        assert(node == "battle" and service == "@battle_dispatch" and command == "ready")
        if test.fail_ready then error("injected ready failure") end
        return not test.not_ready
    end
    function cluster.send(node, service, command, payload)
        assert(node == "battle" and service == "@battle_dispatch" and command == "send_data")
        if test.fail_remote then error("injected send failure") end
        test.remote_sends[#test.remote_sends + 1] = payload
    end
    package.loaded["skynet"] = skynet
    package.loaded["skynet.manager"] = skynet
    package.loaded["skynet.cluster"] = cluster
    package.loaded["shared.debug.luapanda_debug"] = { start = function() end }
    dofile(root .. "/service/gateway/gateway_proxy.lua")
    test.gateway_proxy_config = gateway_proxy_config
    return test
end

--- 以同步 RPC 观察当前结果合同，同时保留异步数据路径的投递行为。
---@param test table scenario 创建的可控消息队列与 RPC 结果。
---@param source integer 当前命令的内部发送方；数据方向只由命令名决定。
---@param command string Proxy 公开命令名。
---@param record table|nil 命令参数。
---@return table Proxy 通过 retpack 返回的 FlyWowResult。
local function call(test, source, command, record)
    test.dispatch(1, source, command, record)
    return assert(test.returns[#test.returns])
end

--- 创建带实例身份的业务数据；同一 record 原样跨越 Proxy。
---@param connection_id integer 目标连接编号，零号用于广播。
---@return table 用于请求或响应的业务 record。
local function message(connection_id)
    return
    {
        gateway_epoch = "epoch", -- 当前实例身份，Proxy 不把它改写为其他实例。
        connection_id = connection_id, -- 传给 Gateway 的逻辑连接编号。
        command_id = 1001, -- 本场景的业务命令。
        data = { map_id = 1001 }, -- Proxy 只透传，业务内容由 Battle 解释。
    }
end

local test = scenario()
assert(call(test, 8, "send_data", message(1)).code == "GATEWAY_PROXY_NOT_READY")
assert(call(test, 8, "close", message(1)).code == "GATEWAY_PROXY_NOT_READY")
assert(call(test, 8, "start", test.gateway_proxy_config).ok)
assert(call(test, 8, "bind_gateway", { gateway_service = 99 }).ok)
local request = message(1)
test.dispatch(0, 42, "send_data", request)
assert(test.remote_sends[1] == request and #test.local_sends == 0)
-- 同一个内部 source 也可以发送回包；方向由命令定义，不能依赖 source 是否为 Gateway handle。
test.dispatch(0, 42, "send_response", request)
assert(test.local_sends[1].handle == 99 and test.local_sends[1].record == request)
test.dispatch(0, 42, "send_response", message(0))
assert(test.local_sends[2].record.connection_id == 0)
local close = { gateway_epoch = "epoch", connection_id = 1 }
assert(call(test, 42, "close", close).ok)
assert(test.local_sends[3].command == "close" and test.local_sends[3].handle == 99)
assert(test.local_sends[3].record == close)
test.dispatch(0, 42, "gateway_disconnect", close)
assert(#test.remote_sends == 1)

for _, change in ipairs(
    {
        { "gateway_epoch", "" }, { "gateway_epoch", string.rep("x", 129) },
        { "gateway_epoch", 1 }, { "connection_id", -1 }, { "connection_id", 1.5 },
        { "command_id", 0 }, { "command_id", 1.5 }, { "data", "bad" },
    })
do
    local invalid = message(1)
    invalid[change[1]] = change[2]
    local local_before, remote_before = #test.local_sends, #test.remote_sends
    assert(not call(test, 42, "send_data", invalid).ok)
    assert(not call(test, 42, "send_response", invalid).ok)
    assert(#test.local_sends == local_before and #test.remote_sends == remote_before)
end
assert(not call(test, 42, "close", { gateway_epoch = "epoch", connection_id = 0 }).ok)
assert(not call(test, 42, "send_data", nil).ok)
assert(not call(test, 42, "unknown", request).ok)

test.fail_remote = true
assert(call(test, 42, "send_data", request).code == "GATEWAY_BATTLE_DELIVERY_FAILED")
test.fail_remote = false
assert(call(test, 42, "send_data", request).ok)
test.fail_local = true
assert(call(test, 42, "send_response", request).code == "GATEWAY_DELIVERY_FAILED")
test.fail_local = false
assert(call(test, 42, "send_response", request).ok)

for _, flag in ipairs({ "fail_ready", "not_ready" }) do
    local failed = scenario()
    failed[flag] = true
    assert(call(failed, 42, "start", failed.gateway_proxy_config).code == "GATEWAY_BATTLE_NOT_READY")
    assert(call(failed, 42, "send_data", request).code == "GATEWAY_PROXY_NOT_READY")
end
print("PROXY_SEND_DATA_UNIT_OK")
