# Gateway 阅读路线图

本文件解决的问题：让读者可以沿一条真实调用链阅读 Gateway、Proxy 和 Battle Dispatch，而不需要在多个 Service 之间猜测下一跳。

## 先看哪几个文件

```text
server/service/gateway/gateway_main.lua
  -> server/service/gateway/gateway_proxy.lua
  -> server/third_party/skynet-flywow/gateway/service/flywow_gateway.lua
  -> server/third_party/skynet-flywow/gateway/lualib/flywow_gateway_handshake.lua
  -> server/third_party/skynet-flywow/gateway/lualib/flywow_gateway_codec.lua
  -> server/service/battle/battle_dispatch.lua
  -> server/service/battle/navigation_query.lua / battle_mgr.lua
```

## 启动链

```text
battle_main
  -> navigation_query.ready
  -> battle_mgr.ready
  -> battle_dispatch.configure/ready
  -> cluster.register("battle_dispatch")

gateway_main
  -> gateway_proxy.start
  -> cluster.call(battle_dispatch, "ready")
  -> gateway_proxy.bind_gateway
  -> flywow_gateway.start
  -> socket.listen/socket.start
```

## 客户端连接链

```text
accept_client
  -> create_connection
  -> handshake.accept
  -> run_tcp 或 websocket.accept
  -> process_handshake
  -> handshake.confirm
  -> ready
```

## ready 后的业务链

```text
read_exact
  -> dispatch_payload
  -> codec.decode_envelope
  -> module_state.registry.commands[command_id]
  -> codec.decode_request
  -> skynet.send(handler, "gateway_dispatch", payload)
  -> gateway_proxy.dispatch_remote
  -> cluster.send(battle_dispatch, "gateway_dispatch", payload)
  -> battle_dispatch.forward_result
  -> cluster.send(gateway_proxy, "battle_result", token, result)
  -> endpoint.context:reply
  -> flywow_gateway.deliver_outbound_message
  -> codec.encode_response
  -> socket.write/websocket.write
```

## Result 与错误边界

Gateway 内部和 Service 的 start/stop、配置及同步操作统一以 FlyWowResult<T> 报告可预期失败；调用方先检查 ok，再读取 value 或稳定 code。ready、expired 等谓词继续返回 boolean，生成表的 commands[command_id] 未命中仍是正常的 nil。Native Lua Binding 保留 nil, {code, message} 原生合同，由握手模块转换为 FlyWowResult。生产实现不以 assert 或 error 表示普通输入/运行失败；测试断言仍可使用 assert。

## 读代码时先回答的四个问题

1. 当前对象归哪个 Service、Lua State 或 Native userdata 所有？
2. 当前调用是否可能 yield？yield 返回后重新验证了什么身份？
3. 失败是回业务错误、丢弃迟到结果，还是摘除并关闭连接？
4. 当前字段是 fd、connection_id 还是 request_id？它们不能互换：fd 属于传输层，connection_id 标识 Gateway 连接，request_id 关联一次请求与响应。

## 验证入口

```text
server/third_party/skynet-flywow/gateway/tests/gateway_handshake_test.lua
server/tests/gateway_proxy_test.lua
server/tests/gateway_async_integration.py
```

先运行握手状态机和 Proxy 合同测试，再运行真实 TCP/WS 集成测试。聚焦测试不能替代容量、长期 soak 或 IL2CPP 验证。

## 多 Worker 收发接入

FlyWow Worker 以 `send_data` 直接投递本地 Handler／Proxy，来源 handle 不用于判断业务方向。所有回复、Push、广播与关闭统一发给 Gateway handle，Gateway 维护连接到 Worker 的路由。远端 Battle 向本地 Proxy 回包使用 `send_response`，Proxy 再以 `send_data` 投递 Gateway。断开仍使用 `gateway_disconnect`，Proxy 转发给 Battle 的命令仍为 `disconnect`。Gateway Proxy 与 Battle 的内部回包命令需一起部署，客户端 Envelope 和业务协议字段保持原合同。
