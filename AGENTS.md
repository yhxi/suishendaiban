# 随身待办维护规则

- Windows 与 HarmonyOS 独立版本；不改另一个平台的版本号，除非需求明确涉及两端。
- 用户说 publish / pub 意味着：完成当前指定修改、测试通过后正式发布 GitHub Release。不要仅上传源码或仅触发构建就说发布成功。
- 编辑前确认本地工作树并同步 main，保留用户已有修改。Windows 正式发布前递增 dayboard-windows/release-version.txt；HarmonyOS 正式发布前递增 dayboard-harmony/AppScope/app.json5 的 versionName 和 versionCode。
- 正式发布优先使用 GitHub Actions：见 .github/BUILD.md。先提交经过测试的源码到 main，再按平台执行对应的 workflow_dispatch publish=true，并验证工作流成功、Release 可下载且附件校验一致。未明确发布不创建 Release。
- HarmonyOS 云端构建仅使用官方授权的 SDK；若下载配置未好或失效，明确说明并继续使用已验证的本地正式编译作为备用。禁止使用未知 SDK 镜像或将 SDK、证书、密码、私钥、用户待办及配置上传公开仓库。
- 保留现有 windows-vX.Y.Z / harmony-vX.Y.Z 标签和安装包名；测试失败不得正式发布。区分自动回归、正式编译与真实设备验证。
