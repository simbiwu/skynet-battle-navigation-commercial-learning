--- 职责：真实TCP/WS中验证send_data、乱序响应、广播、编码失败和close。
--- 边界：Integration Test Service；以协议已有map_id作为测试标记，不增加协议字段。
--- 生命周期：runner独占启动回收；Gateway_disconnect仅作连接生命周期通知，无业务回复。
local skynet = require "skynet.manager"
local gateway_base_config = require "config.gateway_lesson_01"
local transport = ... -- VARARG_ALLOWED WHY Skynet loader 以可变参数提供启动参数；此处只取第一个 transport，随后按固定字段使用。
local gateway -- 当前 Handler 启动的 Gateway 对外入口。
skynet.start(function()
    if transport == nil then
        skynet.newservice("tests/gateway_async_smoke", "tcp")
        skynet.newservice("tests/gateway_async_smoke", "websocket")
        skynet.error("GATEWAY_ASYNC_SMOKE_READY")
        return
    end
    local handler_name = ".gw_async_smoke_" .. transport
    skynet.name(handler_name, skynet.self())
    skynet.dispatch("lua", function(_session, source, command, message)
        if command == "gateway_disconnect" then return end
        assert(command == "send_data", "gateway data command is required")
        assert(type(message) == "table" and type(message.data) == "table")
        local marker = message.data.map_id
        if marker == 1 then skynet.sleep(50) end
        if marker == 600 then
            skynet.send(gateway, "lua", "close",
            {
                gateway_epoch = message.gateway_epoch, connection_id = message.connection_id,
            })
            return
        end
        -- SDK 会核对响应的地图版本。测试服务没有地图仓库，直接回传请求版本。
        local response =
        {
            result = marker == 5 and 7 or 1,
            map_id = marker,
            map_version = message.data.map_version,
        }
        if marker == 3 then response.result = {} end
        skynet.send(gateway, "lua", "send_data",
        {
            gateway_epoch = message.gateway_epoch, connection_id = message.connection_id,
            command_id = message.command_id, data = response,

        })
        if marker == 4 then
            skynet.send(gateway, "lua", "send_data",
            {
                gateway_epoch = message.gateway_epoch, connection_id = 0,
                command_id = message.command_id, data = { result = 1, map_id = 400 },

            })
        elseif marker == 601 then
            skynet.send(gateway, "lua", "close",
            {
                gateway_epoch = message.gateway_epoch, connection_id = message.connection_id,
            })
        end
    end)
    do
        gateway = skynet.newservice("flywow_gateway")
        -- FlyWow Gateway 只使用宿主显式传入的完整配置；测试从第一课 profile 复制协议产物，
        -- 再覆盖本测试的 handler、transport、端口、读取/握手期限和连接配额，不维护第二份 descriptor/Registry。
        local gateway_config = {}
        for key, value in pairs(gateway_base_config) do
            gateway_config[key] = value
        end
        gateway_config.handler_service = handler_name
        gateway_config.transport = transport
        gateway_config.port = transport == "tcp" and 19021 or 19022
        gateway_config.read_timeout_ms = 1000
        gateway_config.idle_timeout_ms = 2000
        gateway_config.max_clients = 8
        gateway_config.handshake_timeout_ms = 1000
        local start_result = skynet.call(gateway, "lua", "start", gateway_config)
        assert(start_result.ok, start_result.message)
    end
end)
