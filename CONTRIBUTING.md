# 参与 LumiShot 开发

## 本地运行

在 macOS 14 或更高版本上使用支持 macOS 15 及以上 SDK 的 Xcode。执行 `swift run LumiShot` 从源码启动，不会替换「应用程序」中的现有应用。若已有实例运行，请先从菜单栏退出。

## 变更与验证

- 截图、窗口、菜单与系统权限放在 `Sources/LumiShot/`。可以独立测试的几何、媒体处理和存储逻辑放在 `Sources/LumiShotCore/`。界面文字沿用 `L10n.tr` 提供中英文。
- 在 `Tests/LumiShotTests/` 添加核心自检，在 `Tests/LumiShotAppTests/` 添加应用集成测试。使用合成图片、临时目录和独立偏好，避免改写真实历史、剪贴板和用户文件。
- 提交合并请求时说明使用场景、复现方式、测试结果和未验证的系统版本。界面调整需检查中英文，录屏改动需说明是否验证了真实音轨和暂停恢复。

```bash
swift run LumiShotSelfTest
swift test
swift build -c release --product LumiShot
git diff --check
```

没有图形会话时部分窗口测试会跳过。发布前请在真实桌面完成[计划](docs/plans/2026-12-28-lumishot.md)中的真机验收。

## 发布检查

1. 确认 `VERSION` 是三段数字，标签为同版本的 `v主版本.次版本.修订号`，并把 `CHANGELOG.md` 的未发布内容移到对应的二级标题，例如 `## [v1.2.2]`。
2. 执行 `./scripts/bundle.sh --universal --dmg`。在 `dist/` 下核对镜像和同名校验文件，运行 `lipo LumiShot.app/Contents/MacOS/LumiShot -verify_arch arm64 x86_64`。
3. 检查安装、首次启动、权限提示和更新入口。确认发布版本及发布授权后再推送标签。修订已发布内容时使用新版本号。
