<p align="center">
  <img src="macos/Assets.xcassets/AppIconImage.imageset/macOS-AppIcon-256px-128pt@2x.png" alt="PaneJet" width="128">
</p>

<h1 align="center">PaneJet</h1>

<p align="center">
  <a href="#中文" lang="zh-CN">中文</a>
  ·
  <a href="#english" lang="en">English</a>
</p>

## 中文

<p align="center" lang="zh-CN">
  原生 macOS 终端，在同一窗口中浏览本地目录和管理 SSH 文件
</p>

<p align="center">
  <a href="https://vein-cyber.github.io/panejet/index.html">官网</a>
  ·
  <a href="https://github.com/vein-cyber/panejet/releases/latest">下载最新版</a>
  ·
  <a href="https://github.com/vein-cyber/panejet/releases">更新记录</a>
</p>

### 主要功能

- **终端工作区**支持多窗口、标签页和分屏，可自定义主题、字体、快捷键与窗口透明度。标签栏可在窗口顶部和左侧之间切换，支持就地重命名。标签标题被截断时，悬停可查看完整标题。
- **右侧文件侧栏**可跟随当前终端的工作目录，浏览和预览本地与远程文件，并支持新建文件夹、重命名和删除。通过 SSH 连接时，可在侧栏上传和下载文件。
- **可视化设置**按类别组织，可按设置名称或配置键跨类别搜索，也可显示高级设置。支持预览外观和恢复最近 7 份配置备份。
- **简体中文界面**覆盖菜单、设置、提示和命令面板，跟随 macOS 的应用语言设置。

### 下载与安装

PaneJet 支持 **macOS 13 及以上版本**。通用版安装包适用于 Apple Silicon 和 Intel Mac。

1. 从 [GitHub Releases](https://github.com/vein-cyber/panejet/releases/latest) 下载 macOS 通用版 ZIP 并解压。
2. 将 `PaneJet.app` 拖入“应用程序”文件夹，然后打开。手动更新时，先退出正在运行的应用，再替换应用文件。

安装包未经过 Apple 公证。首次打开时若被 macOS 拦截，可在“系统设置 → 隐私与安全性”中选择“仍要打开”。

后续可通过“PaneJet → 检查更新”升级。从 `v0.2.x` 升级时，需按上述步骤手动安装一次。

### 快速使用

- 按 `⌘,` 打开设置。可按类别浏览，或使用搜索框查找设置。勾选“显示高级设置”可显示更多选项。修改后点击“保存并重新加载”。也可在设置窗口的更多菜单中选择“打开配置文件”。
- 选择“显示 → 左侧栏”，可在顶部标签栏和左侧垂直标签栏之间切换。双击标签标题可就地重命名，按住 `⌘` 可查看标签页切换快捷键。
- 点击窗口右上角的侧栏按钮，或选择“显示 → 文件管理”，可打开或隐藏右侧文件侧栏。拖动分隔线可分别调整左侧垂直标签栏和右侧文件侧栏的宽度，应用会记住各自的宽度。双击对应分隔线可恢复默认宽度。
- 在终端中用 `ssh` 连接远程主机后，可在侧栏浏览远程文件。远程目录跟随依赖远程 shell 报告当前目录，自动设置支持 Bash 4 及以上版本和 Zsh。没有目录报告时，仍可在已连接的侧栏中手动浏览和传输文件。
- 在窗口工具栏或命令面板打开“快速连接”，可输入 `user@host`，或选择 OpenSSH 配置中的主机和已保存的连接。在“连接管理器”中可设置连接的名称、颜色、起始目录，以及身份文件和 SSH 证书路径。
- 在远程终端中使用“文件 → 新建远程标签页”或分屏，可重新连接同一主机并从已知的远程目录启动。派生连接要求主机密钥已受信任。普通新建标签页和“向右本地分屏”等命令启动本机 shell。由 PaneJet 启动的连接意外中断后可在终端中重连。
- 顶部和左侧标签都会显示主机及目录，有 shell 集成提供命令信息时会在命令运行期间显示命令名。手动重命名的标题优先显示。
- 如需单独为 PaneJet 选择简体中文，在“系统设置 → 通用 → 语言与地区 → 应用程序”中设置语言，然后重新启动 PaneJet。

### 许可证与署名

PaneJet 基于 [Ghostty](https://github.com/ghostty-org/ghostty) 开发，项目采用 [MIT 许可证](LICENSE)。

设置界面图标改编自 [Reicon](https://github.com/dqev/reicon)，详见[第三方授权与署名](macos/ThirdParty/reicon/Reicon-NOTICES.txt)。

## English

<p align="center" lang="en">
  A native macOS terminal for browsing local directories and managing files over SSH in the same window
</p>

<p align="center">
  <a href="https://vein-cyber.github.io/panejet/en.html">Website</a>
  ·
  <a href="https://github.com/vein-cyber/panejet/releases/latest">Download latest release</a>
  ·
  <a href="https://github.com/vein-cyber/panejet/releases">Release notes</a>
</p>

### Features

- **Terminal workspace** with multiple windows, tabs, and splits. Customize the theme, font, keyboard shortcuts, and window opacity. Move the tab bar between the top and left edge of the window, rename tabs in place, and hover over a truncated title to see it in full.
- **File sidebar** on the right can follow the active terminal’s working directory. Browse and preview local and remote files, create folders, rename items, and delete them. Upload and download files from the sidebar while connected over SSH.
- **Native settings** are grouped by category. Search across categories by setting name or configuration key, reveal advanced settings, preview appearance changes, and restore from the seven most recent configuration backups.
- **Simplified Chinese** is available for menus, settings, prompts, and the command palette. PaneJet follows the per-app language selected in macOS.

### Download and install

PaneJet requires **macOS 13 or later**. The universal package runs on Apple Silicon and Intel Macs.

1. Download the universal macOS ZIP from [GitHub Releases](https://github.com/vein-cyber/panejet/releases/latest) and unzip it.
2. Drag `PaneJet.app` into Applications, then open it. For a manual update, quit PaneJet before replacing the app.

Apple has not notarized the package. If macOS blocks it on first launch, choose **Open Anyway** in **System Settings → Privacy & Security**.

Use **PaneJet → Check for Updates** for future updates. If you’re upgrading from `v0.2.x`, follow the manual installation steps above once.

### Quick start

- Press `⌘,` to open Settings. Browse by category or search for a setting. Enable **Show Advanced Settings** to see more options. Select **Save and Reload** to apply changes. You can also select **Open Configuration File** from the More menu in Settings.
- Use **View → Left Sidebar** to switch between the top tab bar and the vertical list on the left. Double-click a tab title to rename it in place. Hold `⌘` to reveal shortcuts for switching tabs.
- Click the sidebar button in the upper-right corner or use **View → File Browser** to show or hide the file sidebar. Drag either divider to resize the vertical tabs or the file sidebar. PaneJet remembers each width. Double-click a divider to restore its default width.
- Connect to a remote host with `ssh` in the terminal to browse its files in the sidebar. Following the remote working directory requires the remote shell to report it. Automatic setup supports Bash 4 and later and Zsh. You can still browse and transfer files manually from the connected sidebar without directory reporting.
- Open **Quick Connect** from the window toolbar or command palette. Enter `user@host` or select a host from your OpenSSH configuration or saved connections. In **Connection Manager**, you can set a connection’s name, color, starting directory, identity file, and SSH certificate path.
- From a remote terminal, use **File → New Remote Tab** or split the pane to reconnect to the same host and start in the known remote directory. These connections require a trusted host key. Regular new tabs and commands such as **Split Right Locally** start a local shell. If a connection started by PaneJet drops unexpectedly, you can reconnect from the terminal.
- Tabs at the top and left show the host and directory. When shell integration reports a running command, its name appears in the tab. A manually assigned title takes precedence.
- To use Simplified Chinese specifically for PaneJet, select it in **System Settings → General → Language & Region → Applications**, then restart PaneJet.

### License and credits

PaneJet is based on [Ghostty](https://github.com/ghostty-org/ghostty) and is distributed under the [MIT License](LICENSE).

The settings icons are adapted from [Reicon](https://github.com/dqev/reicon). See the [third-party license and notices](macos/ThirdParty/reicon/Reicon-NOTICES.txt).
