# 随身待办同步服务

Windows 和 HarmonyOS 登录同一账号后共享待办，每个账号有独立的 SQLite 工作区。生产服务由 VPS 上的 suishen-tasks.service 提供，经 https://todo.20350720.xyz 访问。

读取或修改成功后，客户端应用返回的待办版本，再确认版本。服务器分别记录 Windows 和鸿蒙最后确认的版本。只有两条确认都等于当前服务器版本时，两端才显示「两端数据已同步」。

生产环境将 todo_service:create_application 作为 WSGI 应用工厂运行，STATE_DIRECTORY 指向服务可写的数据目录。升级时保留旧 tasks.sqlite3 备份。已配置的旧授权证明仅用于将旧工作区导入登录账号，任务接口要求账号会话。

在本地运行 python -B smoke_todo.py 并指定一个空的临时目录，可以在隔离数据库中验证账号隔离、新增、勾选、会话退出、旧数据导入和两端确认。
