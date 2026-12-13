# 腕上 QQ

面向 Apple Watch Series 11 46 mm 的非官方 SwiftUI QQ 客户端。Watch App 运行于 watchOS 27.0 及以上，GitHub Actions 使用 Xcode 27.2 为真机编译，并生成 WatchBridge 可选取的双 App IPA。

## 目前可以使用

- 用手机 QQ 扫描手表显示的二维码，或在手表上体验无需账号的演示。
- 浏览最近会话、未读、好友和群，按名字或号码搜索联系人，在手表本地置顶会话。
- 收发私聊和群聊文字，用系统听写或键盘输入，选择快捷回复和 Unicode 表情。
- 引用与尝试撤回消息。撤回结果取决于上游实现和 QQ 的时间限制。图片、语音、文件和视频显示类型占位。

真实帐号使用自托管 Waylay 和随项目提供的消息网关。会话和未读基于网关启动后收到的消息事件。登录前的手机聊天历史、后台通知、语音视频通话、媒体收发、空间和群管理尚未实现。Waylay 的非官方接入可能遇到 QQ 的扫码验证、踢下线或账号限制。

## 在 GitHub 编译

1. 把项目根目录推送到你的 GitHub 仓库，带上隐藏目录 `.github`。
2. 打开 **Actions → Build WatchBridge IPA → Run workflow**。推送到 `main` 或 `master` 也会自动触发。
3. 打开成功的构建记录，下载 **WristQQ-WatchBridge** artifact 并解压，得到 `WristQQ-WatchBridge.ipa`。

IPA 中的路径为 `Payload/WristQQ.app/Watch/WristQQWatch.app`。构建脚本会检查宿主关联、真机架构和包结构。IPA 由 WatchBridge 签名，GitHub 构建无需 Apple ID 或证书。

## 用 WatchBridge 安装

1. 用 USB 接上已与手表配对的 iPhone，在 WatchBridge 选择设备。
2. 在 WatchBridge 请求手表的开发者模式开关，按手表提示启用、重启和确认，再回到 WatchBridge 检查状态。
3. 在 WatchBridge 登录 Apple ID，选择解压得到的 IPA 并执行安装。
4. 在手表上打开 **腕上 QQ**。只想验证界面时，点 **体验演示** 就能进入。

安装流程参见 [WatchBridge 中文文档](https://github.com/AdminZachary/WatchBridge/blob/main/README.zh-CN.md)。

## 配置真实 QQ

以下命令在部署网关的机器上运行，需要 Node.js 24 或更新版本、能运行 Linux 容器的 Docker，以及给 iPhone 和 Apple Watch 可访问的 HTTPS 地址。

1. 进入项目的 `bridge` 目录。将 `.env.example` 复制为 `.env`，把两个令牌换成独立的随机值。可用 `openssl rand -hex 32` 分别生成两次。
2. 启动 Waylay。下方使用上游文档中的容器镜像，把扫码控制台和 OneBot 端口绑定到本机回环地址。请将命令里的 `YOUR_ONEBOT_TOKEN` 换成 `.env` 中的 `ONEBOT_TOKEN`。

   ```sh
   docker run -d --name wristqq-waylay --restart unless-stopped \
     -p 127.0.0.1:13000:13000 -p 127.0.0.1:3001:3001 \
     -e WAYLAY_MODE=standalone -e ONEBOT_WS_PORT=3001 \
     -e ONEBOT_TOKEN=YOUR_ONEBOT_TOKEN \
     -v wristqq-waylay:/home/node/.config/QQ micuks/waylay:latest
   ```

3. 在 `bridge` 目录启动网关。

   ```sh
   node --env-file=.env server.mjs
   ```

4. 用现有 HTTPS 反向代理转发到 `127.0.0.1:8765`。手机和手表需要能解析并访问该域名，证书须受两台设备信任。若已经有可解析的域名和运行在同机的 Caddy，可用以下配置。

   ```caddyfile
   qq.example.com {
       reverse_proxy 127.0.0.1:8765
   }
   ```

5. 在 iPhone 打开 **腕上 QQ**，填 HTTPS 地址和 `WRISTQQ_TOKEN`，点 **测试并同步到手表**。在手表上打开 App，必要时点 **换一个码**。用手机 QQ 的 **扫一扫** 扫描表盘上的二维码并确认。
6. 首次登录时，从 **联系人** 打开好友或群，或者等网关收到第一条新消息。暂未收发消息的联系人会出现在通讯录。

网关把收到的消息存入本机的 `bridge/data/wristqq.sqlite`。建议将 Waylay 控制台和 OneBot 保留在回环或私有网络内，HTTPS 代理只转发本项目的网关。账号退登操作在自托管 Waylay 上完成。iPhone 上的 **移除手表连接** 用于移除这两台设备的网关配置。

上游部署与登录细节参见 [Waylay 文档](https://github.com/Micuks/waylay-qq-bridge)。
