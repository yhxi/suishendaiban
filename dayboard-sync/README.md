# 随身待办同步服务

Windows 和 HarmonyOS 登录同一账号后共享待办，每个账号有独立的 SQLite 工作区。生产服务由 VPS 上的 suishen-tasks.service 提供，经 https://todo.20350720.xyz 访问。

从 v1.1.5 起，两端会为到期日和备注的修改提供编辑前的值。服务端在同一个事务内比较基线与当前记录，只有同一字段产生冲突时才返回 409 并附上该字段的云端值。旧版客户端仍可按原方式提交，启用冲突处理需要更新同步服务。

读取或修改成功后，客户端应用返回的待办版本，再确认版本。服务器分别记录 Windows 和鸿蒙最后确认的版本。只有两条确认都等于当前服务器版本时，两端才显示「两端数据已同步」。

生产环境将 todo_service:create_application 作为 WSGI 应用工厂运行，STATE_DIRECTORY 指向服务可写的数据目录。升级时保留旧 tasks.sqlite3 备份。已配置的旧授权证明仅用于将旧工作区导入登录账号，任务接口要求账号会话。

在本地运行 python -B smoke_todo.py 并指定一个空的临时目录，可以在隔离数据库中验证账号隔离、新增、勾选、会话退出、旧数据导入和两端确认。

鸿蒙 v0.2.5 新增账户授权的 `DELETE /v1/tasks/{id}` 和 `POST /v1/tasks/{id}/restore`，成功返回完整清单。删除标记不出现在旧客户端的清单中；旧客户端补传同 ID 的编辑或导入不会复活任务。部署新版服务前备份数据库及原服务文件，并先运行 `python smoke_todo.py`。请先升级服务再分发新版 HAP。

## 自定义清单与重复待办（0.2.8 / 1.0.14）

- `GET /v1/tasks` 返回自定义 `lists`；`POST /v1/lists` 创建，`PATCH /v1/lists/{id}` 改名，`DELETE /v1/lists/{id}` 解散清单，不删除待办。
- 待办支持 `listId` 和 `repeat`（`none`、`daily`、`weekly`、`monthly`）。完成当期后服务端在同一事务创建下一期；重复请求不多建，重新打开已完成的当期也不会删除下一期。每月按原日期计算，短月用最后一天。
- 清单与重复设置保存在独立的新表中，不改旧待办表结构。自建同步服务须替换服务端代码并检查 `/healthz` 的 `customLists` 和 `recurringTasks`。
- 回归测试：`python -B test_organizer.py` 和 `python -B smoke_todo.py <空临时目录>`。

## 系统日历只读同步

登录用户可以从鸿蒙上传自己明确选中的日历快照。服务只保存标题、时间和全天日期，不读取系统日历账号凭据，不存地点、备注或参与者。Windows 仅获取快照显示，不写回系统日历或待办。
接口：GET /v1/calendar-events；鸿蒙的 PUT 替换整份快照，DELETE 清空云端副本。数据按随身待办账号隔离，不改变待办版本。Windows 的标准设备标识不能写入；设备标识不是独立鉴权边界，授权使用账号会话。
自建升级后在 /healthz 检查 systemCalendar；可用 python -B test_system_calendar.py 验证隔离、只读与清空。

## 多标签与清单重名保护

- 待办支持可选 `tags` 字符串数组（最多 8 个标签，每个去除首尾空格后 1–20 个字符；名称忽略英文大小写去重）。读取每条待办始终返回 `tags` 数组，旧待办默认空数组。旧客户端编辑时未提供 `tags`，保留已有标签；显式传入空数组才清除。重复待办的下一期继承标签，备份合并为新任务保留标签且不覆盖已存在任务。
- 标签保存在独立的 `task_tags` 表中，保留原 `tasks` 表结构，服务升级自动创建新表。同步快照标明 `tagsSupported: true`。
- 自定义清单的创建和改名在同一 SQLite 写事务内检查去除首尾空格、忽略大小写后的名称；若与其他清单重名返回 409 和 `field: "listName"`。已经存在的历史重名清单不自动修改，重试同一 ID 的创建与不变更名称的编辑仍然幂等。
- 升级前备份服务代码及所有账号数据库（应使用 SQLite 在线备份或停服务后复制），安装后核对 `/healthz` 的 `tagsSupported`、`uniqueListNames`。测试：`python -B test_organizer.py`。
