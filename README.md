# MSvn

MSvn 是一款 macOS 图形化 SVN 客户端。可以在 Finder 右键菜单中签出、更新、提交和检查工作副本，也可以查看日志、浏览仓库并比较文件差异。应用提供英文和简体中文界面。

## 系统要求

Apple Silicon Mac，macOS 27.2 或更新版本。Finder 集成使用应用内置的扩展，可在 MSvn 的 **设置 → Finder 集成**查看启用引导。

## 构建产物

推送到 `main` 时，[GitHub Actions](https://github.com/stchysh/MSvn/actions) 为本次推送中的各个提交构建独立的 arm64 ZIP 和 SHA-256 校验文件。运行详情页的 **Artifacts** 中包含各提交对应的文件，包名含完整的提交 SHA。这些包使用临时签名，适用于开发验证。

使用 Xcode 27.2，在项目目录执行以下命令可在本地生成同样的包。

```sh
brew install subversion apr
bash scripts/package-macos.sh
```

脚本使用当前 Git 提交中的源码，默认输出到 `dist/`。ZIP 内包含 `MSvn.app`、Finder 扩展和所需 SVN 运行库。仓库采用 [MIT 许可证](LICENSE)，随包分发的第三方许可位于应用与扩展各自的 `Contents/Resources/SubversionLicenses`。
