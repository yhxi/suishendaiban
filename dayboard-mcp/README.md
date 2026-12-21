# 随身待办 MCP（Windows）

插件运行在 ChatGPT 电脑版的本地会话中。Windows 需要安装 Python 3.11 以上和 uv，并在随身待办中登录云端账号。MCP 会使用当前 Windows 用户保存的登录会话，配置文件无需填写 Key 或密码。在 Windows 随身待办的「设置 → ChatGPT / MCP」开启授权后，本机插件才可读写。退出时暂停访问，同一账号重新登录后恢复授权。切换账号时需要重新授权，也可以随时关闭开关撤销授权。

通过「插件 → 随身待办本地插件 → 随身待办」启用。命令行也可注册并安装本地插件。

```powershell
codex plugin marketplace add ./dayboard-mcp
codex plugin add suishendaiban@suishendaiban-local
```

新建本地聊天，选择「随身待办」，先说「查询今天到期的待办」。插件支持查询、新增、改期和完成。修改使用同步服务，同一账号在鸿蒙端拉取后即可看到结果。访客清单保存在 Windows 本机。

可以把课表发到聊天里，先核对课程名和日期，再按日期生成待办。上课时间和教室可写进备注。
