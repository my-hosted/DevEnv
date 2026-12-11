---
status: superseded
superseded-by: 0020-focus-on-local-service-hosting.md
---

# 按能力归并项目要求

> **已取代（Superseded）**：本决策已由 [ADR-0020：聚焦本地常驻开发服务托管核心定位](0020-focus-on-local-service-hosting.md) 取代。项目清单解析与项目要求比对模块已整体移除。

Project Component 继续保留各自的原始声明，但 Project Root 的展示、计数和匹配结论按 Machine Environment 能力归并。数据库裸版本声明取最低版本作为最低门槛，其他版本约束共同参与匹配；这样重复来源仍可追溯，同时用户只需判断一张能力卡片。
