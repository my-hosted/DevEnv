---
status: superseded
superseded-by: 0020-focus-on-local-service-hosting.md
---

# Environment Scan 保持本地观察

> **已取代（Superseded）**：本决策已由 [ADR-0020：聚焦本地常驻开发服务托管核心定位](0020-focus-on-local-service-hosting.md) 取代。全机 Environment Scan 与 GitHub 认证配置观察模块已整体移除；当前仅保留基于 `/usr/sbin/lsof` 的轻量本地端口扫描（不发起网络请求），应用内联网更新检查由 [ADR-0017](0017-check-and-download-updates-from-github-releases.md) 约束。

Environment Scan 只观察当前 App 运行用户可见的本地状态，不发起网络请求验证远程认证、查询在线版本或同步数据，以保持扫描时长可预期、离线可用并避免隐式暴露凭据。本地存在的远程认证配置只能记录为“已配置”，不能表述为“已登录”；如需联网验证，应由未来的独立显式操作触发。Environment Scan 可以记录凭据来源是否存在及其非敏感类型，但不读取、展示或持久化 token、密码、私钥或自定义凭据命令正文。
