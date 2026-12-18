# mpv.config（自定义版）

本项目复刻自 [akFace/mpv.config](https://github.com/akFace/mpv.config)，项目详情、完整功能说明与使用教程请见原项目及其[文档](https://mpvconfig.github.io/docs/)。

本仓库在原模板基础上仅做以下自定义改动：

- **窗口固定为 1280×720**：任意分辨率的视频（含超宽屏）均等比缩放居中显示，不裁剪、不拉伸，多余部分为黑边。
  - 新增 `src/common/custom-opts.conf`，写入 `geometry=1280x720`、`keepaspect=yes`
  - `src/mpv.conf` 启用 `include = "~~/custom-opts.conf"`，并注释掉 `autofit=60%`（位于 include 之后，不注释会覆盖固定窗口）
- **视频画面鼠标操作**（同步修改 `src/input.conf` 及 `src/input_zh-TW.conf`、`src/input_en.conf`）：
  - 左键单击：播放 / 暂停
  - 左键双击：无操作（`MBTN_LEFT_DBL ignore`，覆盖 mpv 内置的双击全屏）
  - 鼠标中键：全屏 / 退出全屏
  - 原 `set autofit` 窗口大小菜单项保留未动，固定窗口方案下请勿使用
- **关闭 celebi 的 autofit 记忆**：`src/common/script-opts/celebi.conf` 中 `autofit=no`，避免启动时从运行态 `celebi.txt` 恢复旧窗口尺寸
- `.gitignore` 追加运行态文件排除项：`cache/`、`watch_later/`、`recent.json`、`danmaku-history.json`、`celebi.txt`、`switch-opts-backup.json`、`backup-*/`、`*.bak`

ModernZ / uosc 皮肤文件未作修改。

## 构建

压缩包通过仓库自带 `build.js` 流水线构建：

```bash
npm install
npm run build
```

产物位于 `dist/`，共 9 个 zip（3 套皮肤 × 3 种语言：中文、繁体中文、英文）。
