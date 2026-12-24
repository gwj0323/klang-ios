# Klang for iOS

iPhone 音乐播放器，移植自 [Klang for Android](https://github.com/gwj0323/klang-android)。Swift + SwiftUI 原生实现，界面和交互与安卓版保持一致。

## 功能

- 网易云音乐、QQ 音乐、哔哩哔哩：登录、歌单、搜索；网易云支持每日推荐和私人 FM
- 播放页：逐字歌词、翻译和罗马音、隔空播放、睡眠定时、倍速
- 本地音乐、本地歌单、下载，在线歌曲边听边缓存
- 均衡器等音效、听歌统计、音质分析
- 歌词卡片、锁屏歌词
- Siri、快捷指令和桌面图标快捷菜单

和安卓版相比，受 iOS 限制的地方：

- 没有 USB 独占输出
- 不能扫描整台手机的音乐：在曲库里导入文件或文件夹，或在“文件”App 里把歌放进“我的 iPhone › Klang”
- 没有桌面小组件和 CarPlay（自签安装拿不到相应权限）；锁屏、控制中心和灵动岛的播放控制由系统提供
- 返回使用系统的右滑手势

## 安装

需要 iOS 17 或更高版本，iOS 26 上有液态玻璃标签栏。

到 [Releases](https://github.com/gwj0323/klang-ios/releases) 下载 `Klang-iOS-<版本>-unsigned.ipa`。安装包没有签名，需要用自己的 Apple ID 签名后安装，常用工具：

- [Sideloadly](https://sideloadly.io/)（Windows / macOS）
- [AltStore](https://altstore.io/)

用免费 Apple ID 签名的应用 7 天后会失效，需要重新签名；付费开发者账号签名可用一年。

## 从源码构建

需要 macOS 和 Xcode 26，工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 生成。

```sh
brew install xcodegen librsvg
rsvg-convert -w 1024 -h 1024 Resources/AppIcon.svg -o Klang/Assets.xcassets/AppIcon.appiconset/icon.png
xcodegen generate
open Klang.xcodeproj
```

没有 Mac 也可以 fork 本仓库，GitHub Actions 会自动编译出未签名的 IPA。

## 隐私

Klang 没有自己的服务器，不收集数据，没有统计和广告。登录凭据保存在系统钥匙串里。在线功能会由手机直接向各音乐平台发送请求。详见[隐私声明](PRIVACY.md)（[English](PRIVACY.en.md)）。

## 用到的项目

| 项目 | 许可证 | 用途 |
| :--- | :--- | :--- |
| PyNCM（greats3an / mos9527，原仓库已下架） | Apache-2.0 | 网易云请求加密方式 |
| [Melodia](https://github.com/rinchao0721/Melodia) | MIT | 界面和交互参考 |
| [LRCLIB](https://lrclib.net) | — | 歌词库 |

## 贡献者

<table>
  <tr>
    <td align="center" width="160">
      <a href="https://github.com/gwj0323"><img src="https://github.com/gwj0323.png?size=200" width="96" height="96" alt="gwj0323"></a>
      <br>
      <a href="https://github.com/gwj0323"><b>gwj0323</b></a>
      <br>
      <sub>开发和维护</sub>
    </td>
    <td align="center" width="160">
      <a href="https://github.com/gwj0323/klang-ios/pulls"><img src="docs/contributor-you.svg" width="96" height="96" alt="加入贡献者"></a>
      <br>
      <a href="https://github.com/gwj0323/klang-ios/pulls"><b>下一位</b></a>
      <br>
      <sub>等你来</sub>
    </td>
  </tr>
</table>

想参与的话：

- **遇到问题**：提 [Issue](https://github.com/gwj0323/klang-ios/issues/new)，写上 iOS 版本、Klang 版本和操作步骤，有录屏更好
- **想要新功能**：同样提 Issue，说说在什么情况下会用到
- **改代码**：fork 后提交 [Pull Request](https://github.com/gwj0323/klang-ios/pulls)，GitHub Actions 会自动检查能不能编译

[查看全部提交者](https://github.com/gwj0323/klang-ios/graphs/contributors)

## 许可证和声明

代码以 [GPL-3.0](LICENSE) 发布。

这是第三方客户端，与网易云音乐、QQ 音乐、哔哩哔哩没有关系，也没有得到它们的授权。音乐、封面和歌词的版权归原权利人所有，请遵守各平台的用户协议，仅供个人学习和使用。
