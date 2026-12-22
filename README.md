# MSvn

MSvn 是一款 macOS 图形化 SVN 客户端。可以在 Finder 右键菜单中签出、更新、提交和检查工作副本，也可以查看日志、浏览仓库并比较文件差异。应用提供英文和简体中文界面。

## 系统要求

Apple Silicon Mac，macOS 15.0 或更新版本。Finder 集成使用应用内置的扩展，可在 MSvn 的 **设置 → Finder 集成**查看启用引导。

## 下载与构建

每次推送到 `main` 后，GitHub Actions 会逐个构建本次推送中的新提交。每个构建成功的提交都会以 `build-<完整提交 SHA>` 标签发布为独立的预发行版，附带 `MSvn-macOS-arm64-<短提交号>.zip` 和对应的 `.zip.sha256` 校验文件。文件名使用提交 SHA 的前 7 位。构建包使用临时签名，适用于开发验证。[构建记录](https://github.com/stchysh/MSvn/actions) · [下载](https://github.com/stchysh/MSvn/releases)

也可以在 Actions 中手动运行 `main` 分支的工作流，为所选提交构建发布。重新运行会保留已经发布的完整构建包。

使用 Xcode 27.2，在项目目录执行以下命令可在本地生成同样的包。

```sh
bash scripts/package-macos.sh
```

首次构建会从 GitHub Container Registry 下载 Homebrew 的 macOS 15（arm64_sequoia）预编译依赖，按 `scripts/arm64-sequoia.json` 校验 SHA-256，并缓存到 `~/Library/Caches/MSvn/bottles`。运行 MSvn 无需安装 Homebrew。

脚本使用当前 Git 提交中的源码，默认输出到 `dist/<完整提交 SHA>/`。ZIP 内包含 `MSvn.app`、Finder 扩展和所需 SVN 运行库。仓库采用 [MIT 许可证](LICENSE)，随包分发的第三方许可位于应用与扩展各自的 `Contents/Resources/SubversionLicenses`。
