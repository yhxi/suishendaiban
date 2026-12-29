# 随身待办云端构建与发布

Windows 与 HarmonyOS 独立版本。GitHub → Actions → 选择对应工作流 → Run workflow（main）。
默认 publish=false，仅编译、测试并留存 7 天安装包，不发布。只有明确要求发布时选择 true。
Windows 先在源码中更新 dayboard-windows/release-version.txt；鸿蒙先更新 dayboard-harmony/AppScope/app.json5 的 versionName 和 versionCode（递增），提交并推送 main。两端版本号不必相同。发布流程保持 windows-vX.Y.Z / harmony-vX.Y.Z 与原有附件命名兼容，现有 Release 不会被覆盖。
发布任务单独获取 contents:write 权限；测试失败、附件缺失、SHA-256 校验失败、版本未递增都不会公开新版。校验不通过的草稿由维护者查看，不自动删除。真实手机及有交互的 Windows UI 测试仍需本机验收。

## 鸿蒙 SDK 一次性配置
当前 Work 使用华为官方 Command Line Tools 26.0.0.851 (API 26)。在华为官网下载同版 Linux x64 命令行工具并核对官方 SHA-256：
https://developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos
在 Settings → Secrets and variables → Actions：
- Repository secret HARMONY_SDK_URL：有授权的官方 HTTPS 下载 URL（链接过期需更新）。
- Repository variable HARMONY_SDK_SHA256：官方 ZIP SHA-256。
不能用未经验证的第三方镜像、不能上传 SDK 或账号、证书、密码、签名密钥到公开仓库/公开缓存。当前发布保持未签名 HAP。无合法稳定下载方式时，保留 Work 的正式编译作为备用，不声称云端鸿蒙已通过。

## 命令行
先仅验证：
gh workflow run windows.yml --ref main -f publish=false
gh workflow run harmony.yml --ref main -f publish=false

明确收到发布指令、源码版本已递增后：
gh workflow run windows.yml --ref main -f publish=true
gh workflow run harmony.yml --ref main -f publish=true

通过 gh run watch 或 Actions 页面查看状态；不要把启动任务等同于发布成功。仅在正式 Release 可下载且 digest 核实后报告发布成功。
