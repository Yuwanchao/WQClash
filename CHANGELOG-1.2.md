# Meridian 1.2.0（14）

在“节点”页可以连续比较线路。用拼音或协议缩小范围，点星标收藏，点延迟单测。左上航线条、右侧面板和菜单栏使用同一个线路名称。地图上的地名说明出口位置，可能与线路名称中的城市不同。

[卡片视图](Screenshots/Nodes-Grid.png) · [紧凑列表](Screenshots/Nodes-List.png) · [菜单栏](Screenshots/Menu.png) · [通用与外观](Screenshots/Settings.png) · [内核与网络](Screenshots/Settings-Network.png)

## 八项改动与验收

表内代码文件按文件名列出。界面位于 `Meridian/App`、`Meridian/Views`、`Meridian/Map` 和 `Meridian/Design`，数据模型与测试位于 `Packages/MeridianCore`。

| 规范项 | 主要文件 | 验证结果 |
| --- | --- | --- |
| #1 连续切换 | `AppStore.swift`、`LiveIntegration.swift`、`NavigationPages.swift`、`NodeTile.swift`、`Overview.swift`、`Spotlight.swift` | 通过原生点击连续切换三条线路，每次读回 Mihomo 控制器核对选中项，始终留在节点页。切换期间阻止重入，模拟节点被移除后，待切换标志清除，原选择和最近记录保持不变。聚光灯直飞可返回视界。 |
| #2 查找、收藏、测速 | `NodePicker.swift`、`NodePickerBar.swift`、`NodeTile.swift`、`NavigationPages.swift`、`AppStore.swift` | [拼音与地区组合搜索](Screenshots/Nodes-Search.png)、协议别名、延迟排序、隐藏失败、[收藏](Screenshots/Nodes-Favorites.png)和[自动选路提示](Screenshots/Automatic.png)通过验证。点星和测一条均未切线。1120 × 760 pt 窗口完整显示 13 条 42 pt 行。[定位当前](Screenshots/Nodes-Reveal.png)可清除阻挡选择的筛选并跳至第 71 条。重新搜索会回到首条。右键可切换、单测、收藏和复制原名。 |
| #3 首页与菜单栏 | `NodePicker.swift`、`AppStore.swift`、`Overview.swift`、`MeridianApp.swift` | 按重试、收藏、最近 10 条、已测低延迟、未测和失败排序。[首页](Screenshots/Alternatives-End.png)和[菜单栏](Screenshots/Menu-End.png)都滚到并选中了第 82 条备选。菜单栏列表高 170 pt，首屏五条。实测规则与全局互切，快捷选路保留当前页面。 |
| #4 预估与出口定位 | `Domain.swift`、`NodeGeography.swift`、`ExitLocationCache.swift`、`ExitDetection.swift`、`LowerDeck.swift`、`RoutePlot.swift`、`FlightMap.swift` | [空心环](Screenshots/Map-Estimated.png)仅表示名称预估。测试验证预估不会进入出口缓存、历史定位或质量评分。[混合城市](Screenshots/Map-Verified.png)优先显示实心点，行内保留“预估”或“上次”。支持 43 个地区，名称无法识别时留空。实测只返回国家时不补造城市。 |
| #6 统一名称 | `Domain.swift`、`NodeGeography.swift`、`RouteSelection.swift`、`FlightMap.swift`、`Overview.swift`、`NodeTile.swift`、`MeridianApp.swift` | 左上、右卡、列表与菜单保留同一主名称，副行显示协议和地点。对比[第一条](Screenshots/Selected-CN2.png)与[另一条](Screenshots/Selected-Alternate.png)。仅同城且主名称前十个字符相同的线路在航线条和同城列表编号。测试确认显示名相同的两个原始控制器键仍可分别收藏、选择与记录。 |
| #7 恢复内核 | `ClientPreferences.swift`、`AppStore.swift`、`LiveIntegration.swift` | 在隔离目录停掉内核并重建应用状态，正常启动恢复原订阅、端口、收藏和最近记录，未接管系统代理。测试目录默认演示，显式选演示会记住选择。占用端口进入网络设置，损坏记录提示错误并回到演示，修复后可重新启动。 |
| #8 浮层焦点 | `FlightMap.swift`、`Controls.swift`、`Overview.swift`、`NodePickerBar.swift`、`ThroughputCard.swift`、`MeridianApp.swift` | 自定义按钮取消系统亮蓝外框，保留柔和焦点、悬停和辅助功能标签。核对了[同城线路](Screenshots/SanJose-Choices.png)、[长地区菜单](Screenshots/Regions.png)和菜单栏内容。50 条同城线路中，打开时可见排在末尾的当前项。 |
| #9 双页设置 | `PreferencesView.swift`、`AppStore.swift`、`Overview.swift` | 两页均为 520 × 536 pt，内容区 360 pt 起，不使用外层滚动条。实际点击切换两页，检查端口、系统代理、自动定位和底部按钮。内核状态入口与端口冲突会定位到“内核与网络”。 |

按规范跳过 #5。与 1.1 构建 13 对比，`NodeCatalogue.swift`、`PacketLayer.swift`、`BaseMapCache.swift`、系统代理看门狗、内核管理、端口检查和进程处理代码均未改动。

## 测试范围

- 在 macOS 27.0 的 Apple Silicon Mac 运行 `./Scripts/test.sh`。arm64 原生与 x86_64 Rosetta 各通过 8 个测试套件、76 项测试。选路回归集中在 `GeometryTests.swift` 和 `NodePickerTests.swift`，含 123 个节点的多种搜索方式、顺序稳定性、精确键、同城编号、预估缓存隔离和启动偏好。
- 使用独立数据目录、临时端口和本机 HTTP 响应器启动打包的 Mihomo。通过 AppKit 承载实际 SwiftUI 视图并发送点击，验证选路、测速、滚动、状态恢复和异常分支。另在 900 × 680 pt 下检查[暗色节点页](Screenshots/Nodes-Dark.png)和[暗色地图](Screenshots/Map-Dark.png)。菜单和弹窗截图取自真实视图内容，未包含 macOS 菜单栏外壳。
- 本目录截图采用隔离数据，示例 IP、延迟和质量分仅用于展示界面。两份既有订阅的离线检查与两条真实线路的出口测试单独进行。没有把订阅正文、控制凭据、实际 IP 或真实线路截图放进源码包。未在 Intel 实体机或 macOS 14、15、26 实机运行。
- 新增城市参考坐标取自 [Natural Earth 1:10m Populated Places](https://www.naturalearthdata.com/downloads/10m-cultural-vectors/10m-populated-places/)，保留两位小数。它们只提供城市级参考，无法证明机房位置。

## 构建与升级

`Build.xcconfig` 标记为 1.2.0（14）。执行 `./Scripts/build.sh` 生成通用应用与压缩包，构建零警告、零错误。应用、Mihomo 和辅助进程均含 arm64 与 x86_64。两个架构均通过非界面启动检查。通过严格签名验证和压缩包逐文件校验。构建采用本机临时签名，未做 Apple 公证。

如果旧版仍在运行，先用 ⌘Q 退出，再打开新版。首次升级请在 1.2 中启用一次订阅，以后启动会恢复上次启用的本机内核。系统代理仍需手动开启。
