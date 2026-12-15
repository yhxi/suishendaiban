# 随身待办 · HarmonyOS

原生 ArkTS / ArkUI 工程，面向 HarmonyOS NEXT 5.0（API 12）及以上手机版。登录后可以新增、完成和重新打开待办，查看到期日、优先级和备注，也可以手动刷新。

## 使用

用 DevEco Studio 打开本目录。为连接的设备配置调试签名，再构建并运行 entry 模块。打开应用后，使用 Windows 上同一个随身待办用户名和密码登录。

同步地址是 https://todo.20350720.xyz。清单或日历顶部下拉可立即拉取云端待办。鸿蒙端确认版本后，Windows 端会在下次自动同步时更新确认状态。

应用启动和回到前台时会自动拉取，前台运行时每 15 秒检查一次。鸿蒙版需要联网才能新增或修改待办。点任务内容可以编辑标题、备注、优先级和到期日，这些字段和勾选状态会同步给 Windows。日历按到期日期浏览待办，从某一天新建任务会预填所选日期。

## 版本更新

点「账号 → 检查版本更新」查询 GitHub Releases 中的鸿蒙正式版本。发现新版后可以下载安装包，界面显示下载进度。安装包通过文件大小和 SHA-256 校验后，可保存到手机文件或通过系统分享发送到电脑，再用华为 hap-sign-tool 签名。

发布鸿蒙更新时，在 GitHub 创建 `harmony-vX.Y.Z` 正式 Release，并上传名为 `suishendaiban-harmony-vX.Y.Z-unsigned.hap` 的未签名 HAP。版本号应与 HAP 的 versionName 一致，并递增 versionCode。
