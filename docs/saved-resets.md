# 重置次数与到期时间

右上角显示账户已存的重置次数。点开有下拉箭头的次数，可以查看每次重置的获得时间和到期时间。下方的倒计时对应周额度按计划恢复的时间。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="saved-resets-dark.png">
  <img width="485" src="saved-resets.png" alt="本周剩余 78%，已存 2 次重置，距离周额度恢复还有 3 天 12 小时">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="reset-dates-dark.png">
  <img width="368" src="reset-dates.png" alt="两次重置的获得时间和到期时间，先到期的排在前面">
</picture>

图中为模拟读数。日期按电脑的本地时区显示。是否可以立即使用，取决于计划和使用情况。[查看官方使用条件](https://help.openai.com/en/articles/20001498-how-resets-work-in-codex)

## 如何读取

- 定时刷新沿用 `account/rateLimits/read`，设置 `excludeResetCreditDetails=true`。面板和菜单直接使用同一份 `availableCount`。明确返回零就显示零，缺少次数、同步失败或读数过期时隐藏。
- 点开次数才请求明细。关闭弹窗会取消读取。登录变化、账户或次数不匹配时放弃这次明细。时钟没有兑换操作。
- 明细按到期时间排列，明确没有到期日的排在最后。过期、已用、类型未知、标识重复或日期异常的行会被过滤。明细少于总数时分开显示两者，避免把部分列表的首行当作全账户最早到期的一次。已知明细中有一条到期，或读取后已过五分钟，弹窗就会收起旧明细，并提供刷新入口。
- 共享快照只增加次数。明细中的标识、标题、描述、获得和到期时间均不写入快照、用量历史或命令行输出。

## 在脚本里使用

在原有 `--quota-json` 命令后加 `--include-resets`，可与 `--window both`、`--live` 或 `--stdin` 配合。下面展示双窗口响应增加的字段。

```json
{"savedResets":{"availableCount":2}}
```

计数放在顶层，周额度和五小时额度共用一份。至少有一个选中的窗口有效、账户核对通过且有明确的次数，才会返回该字段。两窗口中有一个有效时仍保留原来的 `partial` 状态和退出码 69。未传新选项时，原有字段、阈值判断和退出码保持不变。

## 离线复测

在 macOS 上准备 Python 3.10 或更新版本、Swift 和 macOS SDK。在源码目录或独立实验包内运行以下命令。

```sh
python3 -IB tests/reset_replay.py --output ../resets-preview
```

实验在临时目录启动本地模拟进程。它只接收初始化与读取额度的请求。预览采用模拟账户，渲染测试在当前进程的屏幕外窗口运行。已有辅助功能权限时还会核对系统读出的标签，没有权限时会跳过这一步。

| 检查 | 结果 |
| --- | --- |
| 连续 360 次定时读取的模拟请求 | 每次都跳过详情 |
| 三次主动查看 | 一次读回，一次取消，一次在登录变化后丢弃 |
| 日期、账户、旧缓存和取消等断言 | 832 项通过，含前述轮询 |
| 深浅色原生视图 | 12 个状态，已核对辅助功能中的次数及日期配对 |
| 命令行 | 84 项，覆盖旧格式、零与缺失、数值边界、双窗口和过期缓存 |

要核对已经构建的程序，可用 `python3 -IB tests/reset_replay.py --binary "$clock"`。其中 `clock` 指向应用内的 `Contents/MacOS/QuotaClock`，测试只发送模拟快照。
