# mpv.config（自定义版）

本项目复刻自 [akFace/mpv.config](https://github.com/akFace/mpv.config)，原项目详情、完整功能说明与使用教程请见原项目及其[文档](https://mpvconfig.github.io/docs/)。

## 下载与安装

- 下载地址：[本仓库 Releases](https://github.com/illlustionary/mpv.config/releases/latest)
- 每个压缩包已包含完整配置，解压后放到 mpv 配置目录（Windows 便携版为与 `mpv.exe` 同级的 `portable_config/`），重启播放器即可
- 压缩包命名：`<皮肤>_<语言>.zip`，皮肤可选 `modernz`、`uosc`、`modern_glass`，语言可选 `zh`、`zh-TW`、`en`，**中文用户建议下载 `_zh.zip`**

## 相对原版的改动

本仓库在原模板基础上仅做以下自定义改动：

- **窗口固定为 1280×720**：任意分辨率的视频（含超宽屏）均等比缩放居中显示，不裁剪、不拉伸，多余部分为黑边。
  - 新增 `src/common/custom-opts.conf`，写入 `geometry=1280x720`、`keepaspect=yes`
  - `src/mpv.conf` 启用 `include = "~~/custom-opts.conf"`，并注释掉 `autofit=60%`（位于 include 之后，不注释会覆盖固定窗口）
- **视频画面鼠标操作**（同步修改 `src/input.conf` 及 `src/input_zh-TW.conf`、`src/input_en.conf`）：
  - 左键单击：播放 / 暂停（点击底部控制栏区域时不触发，见下）
  - 左键双击：无操作（`MBTN_LEFT_DBL ignore`，覆盖 mpv 内置的双击全屏）
  - 鼠标中键：全屏 / 退出全屏
  - 原 `set autofit` 窗口大小菜单项保留未动，固定窗口方案下请勿使用
- **底部控制栏左键不触发暂停**：新增 `src/common/scripts/click-pause-guard.lua`，三份输入配置中的 `MBTN_LEFT` 改为 `script-message click-pause-toggle`。底部控制栏可见时，点击底栏区域不切换播放 / 暂停（播放 / 暂停仍作用于视频画面与底栏按钮本身）；底栏隐藏时照常在任意位置点击暂停。
- **左右半屏滚轮控制**：鼠标位于画面右半屏时，滚轮上下调节 mpv 自身音量（步进 ±2）；鼠标位于左半屏（仅 Windows 生效）时，滚轮上下调节系统 / 显示器亮度（步进 ±5）；鼠标不在窗口内时不响应。
  - 改造 `src/common/scripts/right-wheel-volume.lua`（脚本消息名 `wheel-control`，文件名保留），三套语言输入配置中的 `WHEEL_UP` / `WHEEL_DOWN` 改为调用该脚本；`UP` / `DOWN` 音量键同步改为 `no-osd add volume`
  - 亮度调节通过新增的 `src/common/scripts/brightness-helper.ps1` 常驻 PowerShell 子进程完成（使用 Windows 自带 PowerShell 5.1，脚本启动后约 1 秒后台预热、首次使用无需等待冷启动；预热失败或 helper 退出后会按需重启；mpv 退出时通知退出并清理临时文件）：优先 DDC/CI，读取或写入失败时回退 WMI，均不支持时提示“当前显示器不支持亮度调节”，不降级 Gamma
  - `src/mpv.conf` 中 `volume-max` 由 120 调整为 200
- **音量 / 亮度半透明 HUD**：新增 `src/common/scripts/volume-osd.lua`，使用 ASS 矢量图标自绘（不依赖图标字体）：音量 HUD 贴在画面右侧垂直居中靠边（喇叭图标 + 竖向音量条 + 百分比，进度条以 `volume-max`（当前 200）为满格并显示真实百分比，静音时显示静音图标与 0%），亮度 HUD 镜像贴在左侧（太阳图标 + 竖向亮度条 + 百分比）；约 1.2 秒无新变化后自动消失。脚本加载后与每次切换文件后 1 秒内的音量 / 静音变化不显示 HUD，避免启动恢复音量时闪现。
- **播放结束回到开头并暂停**：`src/common/custom-opts.conf` 增加 `keep-open=yes`，新增 `src/common/scripts/rewind-on-eof.lua`，播放完最后一个视频（或单个视频）后自动跳回开头并保持暂停，方便直接再次播放，无需重新打开文件；播放列表中还有下一个文件时仍会正常自动播放。
- **关闭 celebi 的 autofit 记忆**：`src/common/script-opts/celebi.conf` 中 `autofit=no`，避免启动时从运行态 `celebi.txt` 恢复旧窗口尺寸
- `.gitignore` 追加运行态文件排除项：`cache/`、`watch_later/`、`recent.json`、`danmaku-history.json`、`celebi.txt`、`switch-opts-backup.json`、`backup-*/`、`*.bak`

ModernZ / uosc 皮肤文件未作修改，其余模板内容保持原样。

## 构建与发布

- 推送到 `custom` 分支会自动触发 GitHub Actions（`.github/workflows/release.yml`）构建并发布 Release，包含 9 个 zip（3 套皮肤 × 3 种语言）
- 也可在本地构建：

```bash
npm install
npm run build
```

产物位于 `dist/`。也可在 Actions 页面手动触发 `Auto Build and Release`。
