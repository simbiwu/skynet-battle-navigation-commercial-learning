-- 职责：组装 Lesson 2 Battle Process 的 Query、Manager 与跨进程分发入口。
-- 边界：Server Runtime Composition Root；只注入 handle，不持有网络 fd。
-- 输入/输出：进程配置与已构建 Service -> READY 的 battle/battle_dispatch cluster 入口。
-- 生命周期：启动完成后本入口退出，子 Service 和 cluster listener 长驻。
-- 不负责：不解析 Protobuf、不执行 AI/A*、不保存客户端连接。
local cluster = require "skynet.cluster"
local skynet = require "skynet"
local sharedata = require "skynet.sharedata"
local battle_nav = require "flywow_navigation"
local battle_process_config = require "config.battle"

-- 先等待地图和 Worker Pool 就绪，再向 Gateway 发布 cluster 入口。
-- 无参数/返回；会创建 Service、执行本地 call/cluster I/O 并 yield。
skynet.start(function()
    sharedata.new("battle.unit_profiles", battle_process_config.unit_profiles)
    -- 保存 load_navigation_profiles 的执行结果；失败码保留给当前调用流程处理。
    local profiles_loaded_result = battle_nav.load_navigation_profiles(battle_process_config.navigation_profiles)
    local profiles_loaded, profiles_error = profiles_loaded_result.value, not profiles_loaded_result.ok and profiles_loaded_result or nil
    assert(profiles_loaded,
           profiles_error and (profiles_error.code .. ": " .. profiles_error.message) or
               "load_navigation_profiles failed")

    local query_service = skynet.newservice("battle/navigation_query")
    assert(skynet.call(query_service, "lua", "ready"))
    local mgr = skynet.newservice("battle/battle_mgr")
    assert(skynet.call(mgr, "lua", "ready"))
    local dispatcher = skynet.newservice("battle/battle_dispatch")
    assert(skynet.call(dispatcher, "lua", "configure", {
        query_service = query_service,
        battle_mgr = mgr,
    }))
    assert(skynet.call(dispatcher, "lua", "ready"))

    cluster.reload({
        [battle_process_config.cluster.gateway_node] = battle_process_config.cluster.gateway_address,
    })
    cluster.open(battle_process_config.cluster.local_listen, battle_process_config.cluster.max_clients)
    cluster.register(battle_process_config.cluster.service_name, dispatcher)
    local shutdown_coordinator =
        skynet.newservice("battle/shutdown_coordinator")
    assert(skynet.call(shutdown_coordinator, "lua", "configure", {
        query_service = query_service,
        battle_mgr = mgr,
        dispatcher = dispatcher,
    }))
    assert(skynet.call(shutdown_coordinator, "lua", "ready"))
    skynet.error("LESSON2_BATTLE_PROCESS_READY node=", battle_process_config.cluster.service_name,
                 " query=", skynet.address(query_service),
                 " manager=", skynet.address(mgr),
                 " dispatch=", skynet.address(dispatcher),
                 " shutdown=", skynet.address(shutdown_coordinator))
    skynet.exit()
end)
