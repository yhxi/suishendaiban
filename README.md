# 随身待办

随身待办是 Windows 和 HarmonyOS 上的待办应用。两端登录同一个账号后，会自动同步该账号的待办、完成状态、到期日期、优先级和备注。Windows 保留本机缓存，恢复联网后会继续上传离线修改。

- [Windows](dayboard-windows) 提供清单、搜索、桌面卡片和便携 EXE 构建。
- [HarmonyOS](dayboard-harmony) 是 ArkTS 原生应用，支持新增、完成和重新打开待办。
- [同步服务](dayboard-sync) 提供账号、SQLite 存储和版本确认。

已有 Windows 本地账号的用户，升级后先在 Windows 用原用户名和密码登录一次，再在鸿蒙端使用同一组账号信息。应用显示「两端数据已同步」时，表示两端均已确认服务器的当前清单版本。
