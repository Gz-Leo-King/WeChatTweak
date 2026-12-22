# WeChatTweak

[![README](https://img.shields.io/badge/GitHub-black?logo=github&logoColor=white)](https://github.com/sunnyyoung/WeChatTweak)
[![README](https://img.shields.io/badge/Telegram-black?logo=telegram&logoColor=white)](https://t.me/wechattweak)
[![README](https://img.shields.io/badge/FAQ-black?logo=googledocs&logoColor=white)](https://github.com/sunnyyoung/WeChatTweak/wiki/FAQ)

A command-line tool for tweaking WeChat.

## 功能

- 阻止消息撤回
- 阻止自动更新
- 客户端多开

## 安装&使用

```bash
# 安装
brew install sunnyyoung/tap/wechattweak

# 更新
brew upgrade wechattweak

# 执行 Patch
wechattweak patch

# 查看所有支持的 WeChat 版本
wechattweak versions
```

## 自动备份（本仓库源码版本）

实际修改应用前，工具会自动执行：**补丁预校验 → 完整应用备份及校验 → 写入补丁 → 重签名**。
不需要手动备份，也没有跳过备份的选项。备份失败或校验不通过时，不写补丁、不重签名。

- 备份整个应用包，包括主程序、动态库、嵌套应用、资源和签名信息，不备份或修改聊天数据库。
- 默认保存在应用所在目录的 `.wechattweak-backups` 下；每次运行创建独立目录，不覆盖已有备份。
- 完整备份路径会打印到终端，备份目录附带原应用路径、构建号和时间记录。
- 写入或重签名失败时，错误信息会给出本次修改前的完整备份路径；目前不会自动恢复。
- `--dry-run` 只读检查，不创建备份、不修改应用。被禁用的构建也不会进入实际修改流程。

此功能属于本仓库编译的工具，不代表 Homebrew 上游版本也包含。

## 本地适配：微信 4.2.1（270627 / Apple Silicon）

> **实验性适配（2026-12-22）。** 默认 ad-hoc 签名曾导致微信启动被 DYLD 拒绝，
> 因此本构建默认仍拒绝实际安装。明确指定 `--allow-ad-hoc-libraries` 才会启用
> 针对修改后微信的应用级库签名校验例外；这不是 macOS 系统设置里的普通开关。
> 它会降低该应用的库加载保护，不改变全局安全设置、SIP、沙盒或可执行内存权限。
> 测试副本已完成补丁及静态签名验证，用户报告能打开窗口；尚未取得稳定启动的完整报告，
> 也未在重新安装的官方微信上完成安装和真实聊天验收。

补丁目标是 `Contents/Resources/wechat.dylib`，不是启动器
`Contents/MacOS/WeChat`。在仓库根目录编译并执行只读检查：

```bash
swift build -c release
.build/release/wechattweak versions --config "$PWD/config.json"
.build/release/wechattweak patch --revoke-tip --dry-run --config "$PWD/config.json"
```

实际安装必须先在应用副本上完成启动验证，再正常退出全部微信。
`tools/verify_wechat_launch.swift` 的成功标准是同一进程存活至少 30 秒、
有效窗口连续可见至少 10 秒，并以退出码 0 输出 JSON；仅出现窗口不算完成验证。
此启动检查也不证明登录、防撤回或多开可用。

- 补丁的目标是在**微信原聊天窗口**保留原消息和微信自带的撤回系统提示，以及客户端多开。
- 两种撤回模式互斥：`--revoke-tip` 为原生提示模式，不加为静默模式。
- `--allow-ad-hoc-libraries` 是默认关闭的显式兼容选项；CLI 不会自行核验启动报告，不能用该选项代替副本验证。
- 实际运行仍强制先自动创建并验证完整应用备份；备份失败立即停止，无需用户手动备份。
- 当前仅有 **arm64** 的字节级适配；不要在 Intel / Rosetta 模式套用。该构建未适配阻止自动更新。
- 稳定启动报告、重新安装的官方版打补丁后启动、真实私聊/群聊撤回、两个已登录实例同时运行仍待验证。
- 微信更新会覆盖补丁；升级后必须重新确认构建号，不能盲用旧地址。

定位证据、验证方法与失败记录见 [270627 适配说明](docs/wechat-270627.md)。

## 参考

- [微信 macOS 客户端无限多开功能实践](https://blog.sunnyyoung.net/wei-xin-macos-ke-hu-duan-wu-xian-duo-kai-gong-neng-shi-jian/)
- [微信 macOS 客户端拦截撤回功能实践](https://blog.sunnyyoung.net/wei-xin-macos-ke-hu-duan-lan-jie-che-hui-gong-neng-shi-jian/)
- [让微信 macOS 客户端支持 Alfred](https://blog.sunnyyoung.net/rang-wei-xin-macos-ke-hu-duan-zhi-chi-alfred/)

## 贡献者

This project exists thanks to all the people who contribute.

[![Contributors](https://contrib.rocks/image?repo=sunnyyoung/WeChatTweak)](https://github.com/sunnyyoung/WeChatTweak/graphs/contributors)

## License

The [AGPL-3.0](LICENSE).
