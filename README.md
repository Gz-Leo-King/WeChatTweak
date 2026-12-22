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

## 本地适配：微信 4.2.1（270627 / Apple Silicon）

本仓库已增加该构建的防撤回、多开和可选撤回提示。补丁目标是
`Contents/Resources/wechat.dylib`，不是启动器 `Contents/MacOS/WeChat`。
Homebrew 上游目前没有这份配置，必须使用本仓库编译的工具与本地配置。

```bash
swift build -c release

# 查看版本；只读检查（可以在微信运行时执行）
.build/release/wechattweak versions --config "$PWD/config.json"
.build/release/wechattweak patch --revoke-tip --dry-run --config "$PWD/config.json"

# 先用 ⌘Q 退出所有微信实例，并备份原应用
BACKUP_DIR=$(mktemp -d "$HOME/WeChat-backup-270627.XXXXXX")
ditto /Applications/WeChat.app "$BACKUP_DIR/WeChat.app"

# 防撤回 + 微信原生撤回提示 + 多开
sudo .build/release/wechattweak patch --revoke-tip --config "$PWD/config.json"

# 打开第一个实例，再打开第二个实例
open /Applications/WeChat.app
open -n /Applications/WeChat.app
```

- `--revoke-tip` 保留原消息并保留微信自带的撤回系统提示，不改写原消息正文。
- 不加 `--revoke-tip` 为旧版的静默防撤回；两种模式互斥，可以重新打补丁切换。
- 多开随该构建的补丁一起应用，不需要另外的菜单；新窗口中登录另一账号。
- 当前仅适配 **arm64**；不要在 Intel / Rosetta 模式套用。该构建未适配阻止自动更新。
- 微信更新会覆盖补丁；升级后必须重新确认构建号，不能盲用旧地址。
- 自动化/字节验证不能代替真实聊天测试。安装后请分别测试私聊、群聊撤回及第二个实例登录。

定位证据、验证方法与限制见 [270627 适配说明](docs/wechat-270627.md)。

## 参考

- [微信 macOS 客户端无限多开功能实践](https://blog.sunnyyoung.net/wei-xin-macos-ke-hu-duan-wu-xian-duo-kai-gong-neng-shi-jian/)
- [微信 macOS 客户端拦截撤回功能实践](https://blog.sunnyyoung.net/wei-xin-macos-ke-hu-duan-lan-jie-che-hui-gong-neng-shi-jian/)
- [让微信 macOS 客户端支持 Alfred](https://blog.sunnyyoung.net/rang-wei-xin-macos-ke-hu-duan-zhi-chi-alfred/)

## 贡献者

This project exists thanks to all the people who contribute.

[![Contributors](https://contrib.rocks/image?repo=sunnyyoung/WeChatTweak)](https://github.com/sunnyyoung/WeChatTweak/graphs/contributors)

## License

The [AGPL-3.0](LICENSE).
