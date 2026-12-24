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
  - 左键单击：播放 / 暂停
  - 左键双击：无操作（`MBTN_LEFT_DBL ignore`，覆盖 mpv 内置的双击全屏）
  - 鼠标中键：全屏 / 退出全屏
  - 原 `set autofit` 窗口大小菜单项保留未动，固定窗口方案下请勿使用
- **右半屏滚轮调节音量**：仅鼠标位于画面右半屏时，滚轮上下调节 mpv 自身音量（步进 ±2，显示 OSD 提示），左半屏不响应。
  - 新增 `src/common/scripts/right-wheel-volume.lua`，三套语言输入配置中的 `WHEEL_UP` / `WHEEL_DOWN` 改为调用该脚本
  - `src/mpv.conf` 中 `volume-max` 由 120 调整为 200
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
