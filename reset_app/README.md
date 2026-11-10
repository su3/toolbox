# reset_app

按 bundle ID 重置当前用户下的 macOS App 设置和权限，主要用于未启用 App Sandbox 的应用。

仅作用于 Mac，不影响 iOS Simulator 中的 App，即使它们使用相同的 bundle ID。

## 使用

先手动退出目标 App，再在本目录执行：

```sh
./reset_app.sh com.example.MyApp
```

参数为 App 的 bundle ID。脚本只提示退出 App，不会自动结束进程；缺少或传入非法参数时会退出。

查看帮助：

```sh
./reset_app.sh --help
```

## 清理内容

- 通过 `defaults delete` 删除该 bundle ID 的 UserDefaults。
- 删除 `~/Library/Caches/APP_ID`、`~/Library/HTTPStorages/APP_ID` 和 `~/Library/Saved Application State/APP_ID.savedState`。
- 通过 `tccutil reset All` 重置该 App 的隐私授权。
- 注销 LaunchServices 中相同 bundle ID 的 App 副本，避免系统重新打开旧构建。

脚本不会删除 `.app` 文件、沙盒容器、钥匙串或自定义数据目录。旧构建文件需手动删除，否则可能被系统重新登记；从 Xcode 再次运行 App 时会重新登记当前构建。
