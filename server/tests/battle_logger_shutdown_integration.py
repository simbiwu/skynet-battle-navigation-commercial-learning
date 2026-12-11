# 职责：真实 Skynet 调度下验证 Battle 关闭进行中与刷新失败后的重复请求。
# 从任意目录调用；仓库由脚本自身位置定位，全部配置/测试服务由临时目录持有。
import json
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[2]
server = root / "server"
skynet = server / "third_party/skynet"
fw = server / "third_party/skynet-flywow"
with tempfile.TemporaryDirectory(prefix="battle_logger_shutdown_") as directory:
    path = Path(directory)
    (path / "coordinator.lua").write_text(
        'local skynet = require "skynet"\n'
        'local result = require "flywow_result"\n'
        'package.loaded["skynet.cluster"] = {register = function() end}\n'
        'package.loaded.flywow_logger = {flush = function()\n'
        '    skynet.send(tonumber(skynet.getenv("driver")), "lua", "flushing")\n'
        '    skynet.sleep(30)\n'
        '    return result.failure("LOGGER_FLUSH_FAILED", "injected disk failure")\n'
        'end}\n'
        + 'dofile(' + json.dumps(str(server / "service/battle/shutdown_coordinator.lua")) + ')\n'
    )
    (path / "worker.lua").write_text(
        'local skynet = require "skynet"\n'
        'skynet.start(function() skynet.dispatch("lua", function() skynet.retpack(true) end) end)\n'
    )
    (path / "driver.lua").write_text("""
local skynet = require "skynet.manager"
skynet.start(function()
    skynet.setenv("driver", tostring(skynet.self()))
    local coordinator = skynet.newservice("coordinator")
    local worker = skynet.newservice("worker")
    assert(skynet.call(coordinator, "lua", "configure",
        {dispatcher = worker, battle_mgr = worker, query_service = worker}))
    local waiting = coroutine.running()
    skynet.dispatch("lua", function(_, _, command)
        assert(command == "flushing")
        skynet.wakeup(waiting)
    end)
    local first
    skynet.fork(function()
        first = skynet.call(coordinator, "lua", "shutdown")
    end)
    skynet.wait()
    local during = skynet.call(coordinator, "lua", "shutdown")
    assert(not during.ok and during.code == "BATTLE_SHUTDOWN_IN_PROGRESS")
    while first == nil do skynet.sleep(1) end
    assert(not first.ok and first.code == "LOGGER_FLUSH_FAILED")
    local repeated = skynet.call(coordinator, "lua", "shutdown")
    assert(not repeated.ok and repeated.code == first.code)
    print("BATTLE_LOGGER_SHUTDOWN_INTEGRATION_OK")
    skynet.abort()
end)
""")
    config = {
        "thread": 2, "harbor": 0, "bootstrap": "snlua bootstrap", "start": "driver",
        "luaservice": str(path / "?.lua") + ";" + str(skynet / "service/?.lua"),
        "lualoader": str(skynet / "lualib/loader.lua"),
        "lua_path": str(skynet / "lualib/?.lua") + ";" +
            str(skynet / "lualib/?/init.lua") + ";" + str(fw / "common/lualib/?.lua"),
        "lua_cpath": str(skynet / "luaclib/?.so"),
        "cpath": str(skynet / "cservice/?.so"),
    }
    (path / "config.lua").write_text("\n".join(
        key + " = " + json.dumps(value) for key, value in config.items()) + "\n")
    run = subprocess.run([str(skynet / "skynet"), str(path / "config.lua")],
        cwd=path, capture_output=True, text=True, timeout=15)
    assert run.returncode == 0, run.stderr
    assert "BATTLE_LOGGER_SHUTDOWN_INTEGRATION_OK" in run.stdout, run.stdout + run.stderr
    print("BATTLE_LOGGER_SHUTDOWN_INTEGRATION_OK")
