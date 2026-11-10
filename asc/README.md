# App Store 截图上传脚本

用 [asc](https://github.com/rorkai/App-Store-Connect-CLI)（App Store Connect CLI）批量上传 App Store 截图，并检查 Apple 端的处理状态。

| 脚本 | 作用 |
|---|---|
| `upload-screenshots.sh` | 按目录结构上传所有语言、所有设备的截图 |
| `check-screenshots.sh` | 检查某个版本下所有截图的处理状态 |

## 准备

- 安装 `asc` 和 `jq`：`brew install asc jq`
- 配置好 asc 的 App Store Connect API 认证（`asc auth`）
- App Store 版本和各语言的本地化已在 App Store Connect 中创建好；脚本不会新建语言

## 目录结构

```text
screenshots/
├── en-US/
│   ├── IPHONE_69/
│   │   ├── 01.png
│   │   └── 02.png
│   └── IPAD_PRO_3GEN_129/
└── zh-Hans/
    ├── IPHONE_69/
    └── DESKTOP/
```

- 第一层是语言代码，必须和 App Store Connect 中的 locale 一致（如 `en-US`、`zh-Hans`、`ja`）。版本中不存在的语言会被跳过。
- 第二层是设备类型，即 asc 的 device type 去掉 `APP_` 前缀，例如 `IPHONE_69`、`IPAD_PRO_3GEN_129`、`DESKTOP`。不支持的目录名会被跳过。
- 截图支持 `.png`、`.jpg`、`.jpeg`，按文件名排序后上传，排序即 App Store 中的显示顺序。
- 每组最多上传前 `MAX_SCREENSHOTS` 张（默认 10，App Store 上限也是 10）。

## 上传截图

```bash
APP_ID="6832185752" \
VERSION="1.0.0" \
SCREENSHOTS_DIR="/path/to/screenshots" \
./upload-screenshots.sh
```

先用 `DRY_RUN=1` 预览要执行的命令，不会删除或上传任何内容：

```bash
APP_ID="6832185752" VERSION="1.0.0" SCREENSHOTS_DIR="/path/to/screenshots" DRY_RUN=1 ./upload-screenshots.sh
```

### 参数

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `APP_ID` | （必填） | App Store Connect 中的 App ID |
| `VERSION` | （必填） | 版本号，如 `1.0.0` |
| `SCREENSHOTS_DIR` | `./screenshots` | 截图根目录 |
| `DRY_RUN` | `0` | `1` = 只打印命令，不上传 |
| `MAX_SCREENSHOTS` | `10` | 每组最多上传几张，`0` = 不限制 |
| `SET_TIMEOUT_SECONDS` | `300` | 每组从开始到全部提交的时间上限（秒），超时按失败处理；`0` = 不设上限 |
| `MAX_ATTEMPTS` | `3` | 每组最多尝试几次（含第一次） |
| `POLL_INTERVAL` | `5` | 每隔几秒查询一次 Apple 端状态 |

### 工作方式

一组 = 一个语言 × 一种设备。每组依次执行：

1. 用 `asc screenshots upload --replace --confirm` 上传。**`--replace` 会先删除这一组在 App Store Connect 中已有的全部截图。**
2. 脚本每隔 `POLL_INTERVAL` 秒查询 Apple 端，状态有变化时打印一行，例如：
   ```text
   [20:52:59]  13s  01.png=UPLOAD_COMPLETE 02.png=COMPLETE 03.png=UPLOAD_COMPLETE
   ```
3. 本次新传的截图全部变成 `UPLOAD_COMPLETE` 或 `COMPLETE`，就结束 asc，开始下一组。**脚本不等 Apple 处理完成。**
4. 如果截图顺序不是按文件名排的，自动调用 `asc screenshots reorder` 修正。
5. 超过 `SET_TIMEOUT_SECONDS` 仍未全部提交，或 asc 报错，就重新上传这一组，最多 `MAX_ATTEMPTS` 次。用法错误和认证错误不重试。

结束时会打印成功、跳过、失败的组数。有失败时退出码为 1，并列出失败的组。

### 截图状态

| 状态 | 含义 |
|---|---|
| `AWAITING_UPLOAD` | 已占位，文件还没传完 |
| `UPLOAD_COMPLETE` | 文件已传到 Apple 并提交，Apple 正在处理 |
| `COMPLETE` | Apple 处理完成，截图可用 |
| `FAILED` | Apple 处理失败（如尺寸不符） |

`UPLOAD_COMPLETE` 之后的处理在 Apple 服务器上进行，可能几秒，也可能很久，客户端等不等都不影响结果。因此上传脚本到 `UPLOAD_COMPLETE` 就继续，处理结果用 `check-screenshots.sh` 另外检查。

## 检查处理状态

```bash
# 检查一次
APP_ID="6832185752" VERSION="1.0.0" ./check-screenshots.sh

# 每 60 秒检查一次，直到没有处理中的截图
APP_ID="6832185752" VERSION="1.0.0" WATCH_INTERVAL=60 ./check-screenshots.sh
```

输出示例：

```text
  de-DE     APP_DESKTOP  5/5 COMPLETE
  en-US     APP_DESKTOP  3/5 COMPLETE  processing: 02.png 05.png
  ja        no screenshots

COMPLETE: 8   processing: 2   FAILED: 0   errors: 0
```

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `APP_ID` | （必填） | App Store Connect 中的 App ID |
| `VERSION` | （必填） | 版本号 |
| `WATCH_INTERVAL` | `0` | 大于 0 时每隔这么多秒重新检查；`0` = 只检查一次 |

退出码：`0` = 全部 `COMPLETE`；`1` = 有 `FAILED` 或查询出错；`2` = 仍在处理中。

该脚本检查版本下的所有语言，语言多时一轮需要一分钟左右。处理失败（`FAILED`）的截图需要修正图片后重新上传那一组。

## 注意事项

- **不要中途重跑同一组。** 每次上传都会 `--replace`，已提交、正在处理的截图会被删掉重来。
- **Ctrl+C** 会立即停止整个脚本，不再处理后续的组。被中断的那一组可能不完整，重新运行脚本即可。
- **同一台机器同时只能有一个 asc 上传。** asc 6.5.3 起加入了跨进程上传锁，另一个上传在运行时会打印 `Waiting for another asc upload to finish` 并等待最多 30 分钟；设置 `ASC_UPLOAD_LOCK=0` 可跳过等待，但并行上传容易触发 Apple 的限流（HTTP 429）。
- **为什么用 `SIGKILL` 结束 asc：** asc 收到中断信号（INT/TERM）时会删除还没处理完的截图。截图全部提交后，脚本用 `SIGKILL` 结束它，保留已提交的截图；上传锁由系统在进程退出时自动释放。超时未提交时仍用 TERM，让 asc 清理并写出失败报告。
- **失败报告**写在 `.asc/reports/screenshots-upload/` 下，可用 `asc screenshots upload --resume <报告路径>` 续传。
- 如果以后的 asc 版本提供了 `--no-wait`（上游 [PR #3401](https://github.com/rorkai/App-Store-Connect-CLI/pull/3401)），可以改用该参数代替脚本里的提前结束逻辑。
