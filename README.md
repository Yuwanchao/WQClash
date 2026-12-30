# WQClash 1.6.2

原生 macOS 空间航图与 Mihomo 代理客户端，专为 **Apple Silicon（`arm64`，macOS 14+）** 打造，在 macOS 26+ 原生启用 Liquid Glass 液态玻璃折射。界面规范详见 [`DESIGN.md`](DESIGN.md)。

## 核心特性

- **无框全窗沉浸舱**：`100%` 全幅晨昏/午夜墨卡托矢量航图铺底，左侧 `50pt` 竖向毛玻璃导航轨（`⌘1`–`⌘7`、`⌘K` 聚光灯、`⌘,` 设置），配合 `326pt` IATA 航空登机牌左视察舱（`HFE ✈ SJC`）与固定骨架右下角实时速率胶囊。
- **实测出口定位与双表盘纯度核验**：切换线路后仅采用实测出口 IP 落点绘制大圆航线，点击登机牌纯度徽章可按需展开 **IPPure + Net.Coffee** 双 `270°` 表盘与三方地理位置分歧核验浮层。
- **底图柔焦工作台与拼音秒搜**：切入节点、订阅、连接、规则、日志、解锁子页面时，底层航图自动暂停高频动画并施加 `radius: 10` 柔焦；节点选路支持原名、全拼/首字母拼音、协议与地区瞬时过滤，点击延迟胶囊仅单独测速不切线。
- **零打扰后台静默更新（Ed25519 验签 + 不断网热替换）**：客户端后台自动通过本机代理或直连拉取 GitHub Releases 的 `appcast.json`，下载新版压缩包后离线完成 **Ed25519 数字签名 + SHA-256 + `codesign`** 三重校验，就绪后于右上角浮现「`✦ 新版本已就绪 · 重启切换`」胶囊；点击切换时先归还 macOS 系统代理并优雅停机，毫秒级原子替换后自动恢复节点接管。
- **本地沙盒与系统代理安全保护**：所有订阅链接与 YAML 覆写均以 `0600` 权限保存在 `~/Library/Application Support/local.meridian.client/`，绝不上传云端；系统代理接管具备连通性预检、网络切换自动续接与异常退出守护恢复。

---

## 快速开始与本地构建

环境要求：Apple Silicon Mac、macOS 14.0+、完整 Xcode（Swift 6.0+）。

```bash
# 1. 准备并校验 arm64 运行时内核（Mihomo v1.19.31）与离线地理库
./Scripts/prepare-core.sh

# 2. 运行全部 MeridianCore 自动化单元测试（130+ 项隔离测试，不触碰宿主机代理）
./Scripts/test.sh arm64

# 3. 编译并签名 Release 正式包（输出 WQClash.app 与 WQClash-macOS.zip）
./Scripts/build.sh Release
```

首次运行在没有预置二进制的新克隆目录中执行 `./Scripts/prepare-core.sh` 时，脚本会自动从本仓库固定的 `deps-v1.19.31` Release 下载 `arm64` 运行时依赖包并逐文件校验 SHA-256。

---

## 云端自动发版与客户端更新推送

仓库已配置两条 GitHub Actions 流水线（位于 [`.github/workflows/`](.github/workflows/)）：

1. **[`ci.yml`](.github/workflows/ci.yml)（PR / 主分支守门员）**：每次推送到 `main` 或由 **Google Stitch Loop** 自动发起 Pull Request 时，在云端 Apple Silicon Runner 上自动执行全部 `MeridianCoreTests` 单测与 Swift 6 `-Werror` 编译验签。
2. **[`release.yml`](.github/workflows/release.yml)（一键签名发版 & 客户端推送）**：
   - **方式一（GitHub 网页 / 手机一键发版）**：合并 PR 后，进入 GitHub 仓库 **Actions → Release WQClash → Run workflow**，填入新版本号（如 `1.6.3`）与可选更新说明，流水线会自动递增构建号、跑完单测并打包 `WQClash-macOS.zip`、使用仓库密钥 `WQCLASH_UPDATE_PRIVATE_KEY` 生成 Ed25519 签名的 `appcast.json` 并发布到 GitHub Releases。
   - **方式二（本地打 Tag 推送）**：修改 [`Build.xcconfig`](Build.xcconfig) 中的 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION` 后推送 `v1.6.3` 标签，自动触发云端签名发版。

发版完成后，已安装的 `WQClash.app` 客户端会在后台静默下载并完成验签，随后在视界右上角提示一键重启切换。

---

## 目录结构

| 目录 / 文件 | 职责 |
| :--- | :--- |
| [`DESIGN.md`](DESIGN.md) | 空间毛玻璃层级、晨昏/午夜色板、几何骨架与交互不变量规范（供 Stitch Loop 与本地 Agent 对齐） |
| `Meridian/App` | 无框主窗、全局状态 `AppStore`、菜单栏速览、聚光灯 `⌘K`、系统代理联动与后台静默更新集成 |
| `Meridian/Design` | 双主题色彩令牌、6 级毛玻璃修饰器 `MeridianGlassModifier` 与通用交互原语 |
| `Meridian/Map` | Natural Earth 50m 离线矢量海岸渲染、左视察舱避让墨卡托视口、SLERP 大圆航线与脉冲粒子着色器 |
| `Meridian/Views` | 视界登机牌左视察舱、固定骨架速率胶囊、双表盘纯度浮层及六个功能工作台页面 |
| `Packages/MeridianCore` | 核心领域模型、拼音检索、YAML 安全编译、系统代理状态机、`AppUpdate` Ed25519 更新器与测试集 |
| `Helpers/MeridianRunner.c` | 轻量父进程生命周期守护器，确保主进程退出时干净回收 `mihomo` 子进程 |
| `Scripts` | 内核资源准备、`arm64` 测试与打包验签、`sign-release.swift` Ed25519 清单签名工具 |

开源许可与第三方组件声明详见 [`LICENSE`](LICENSE) 与 [`NOTICE.md`](NOTICE.md)。
