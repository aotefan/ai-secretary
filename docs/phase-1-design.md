# Mac AI Business Copilot — Phase 1 设计草案

状态：用户已确认；Phase 1 代码、测试和本地应用构建已完成，真实跟随验收待辅助功能授权。详见 `verification.md`。调研日期：2026-09-22。

## 产品边界

原生 macOS 系统级上下文助手。微信是首个窗口来源。禁止进程注入、读取微信数据库、修改微信客户端。Phase 1 仅取得应用名称、Bundle ID、可用窗口标题与几何信息；标题不等于客户身份，不保证微信暴露聊天对象名称。

## 已核实环境与开源选型

当前工作目录为空，尚无 Git 仓库；本机有 Xcode 27.0、Swift 6.4、arm64 工具链。

| 项目 | 当前许可证 | 决策 |
| --- | --- | --- |
| Rectangle | MIT | 可选择性复用；提取前核对具体文件及依赖，保留版权与许可证 |
| Loop | GPL-3.0 | 按项目约束不复制或链接代码 |
| AltTab | GPL-3.0 | 按项目约束不复制或链接代码 |
| AXSwift | MIT | 优先作为 AX 属性访问和通知封装；先验证当前 Swift 编译兼容性并锁定版本 |

来源：

- https://raw.githubusercontent.com/rxhanson/Rectangle/main/LICENSE
- https://github.com/MrKai77/Loop
- https://github.com/lwouis/alt-tab-macos
- https://github.com/tmandry/AXSwift
- https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/nonactivatingpanel
- https://developer.apple.com/documentation/applicationservices/axobserver

以上许可证核验不等于稳定性验证。AXSwift 是否能在当前工具链通过编译、微信是否稳定发出 AX 通知，仍须实施阶段验证。

## 方案比较

1. 推荐：SwiftUI + NSPanel + AXSwift。复用系统窗口能力和现成 AX 封装，仅编写产品专属跟随与布局逻辑。依赖少，仍需处理 AX 生命周期和多屏坐标。
2. 提取 Rectangle 的相关模块。可复用现有逻辑，但需要审查与窗口操作、偏好设置及其他类型的耦合；不先整体 Fork。
3. 集成 Swindler 完整窗口状态层。抽象范围更大，当前编译兼容性、维护状态与依赖尚未充分核验；不作为首阶段默认方案。

## 推荐交互

- 菜单栏常驻；SwiftUI 内容托管在无边框、圆角、半透明的 nonactivating NSPanel 中。
- 面板默认约 320 × 220 pt，显示真实目标应用、连接状态、跟随开关和权限状态，不展示虚构 AI 分析。
- 默认跟随前台微信窗口；用户可切换为跟随当前应用。排除助手自身和系统权限窗口。
- 优先贴右侧，边距 0 pt（按用户最新要求紧贴微信）；右侧不足时贴左侧，两侧均不足时收为紧凑浮窗并约束在目标屏幕可见区域内。
- 面板使用浅色 NSVisualEffectView 背景磨砂、轻薄边框和深灰文字，不使用黑色实底；系统减少透明度设置可能改变材料表现。
- 拖动助手进入自由位置模式；点击“恢复跟随”重新吸附，避免手动拖动与自动布局互相争夺位置。
- 自动出现、移动和状态更新不激活助手、不夺取微信键盘焦点。未来编辑回复时，只有用户主动进入输入框才接受键盘焦点。
- 微信最小化、关闭或隐藏时隐藏跟随面板；切到其他应用时，默认微信模式隐藏。重新进入目标应用后恢复。
- 使用普通浮动窗口层级；不承诺覆盖系统安全界面。全屏及 Spaces 行为须实机验收，不以配置标志替代验证。

## 组件和事件

首阶段只实现 AISecretary/App、Window、Permission 和必要的 Context/WindowProvider；其他模块在对应阶段创建。

- PermissionManager：检查并引导用户授予辅助功能权限，撤权后停止观察并显示状态；不自动修改系统权限。
- WindowProvider：通过 NSWorkspace 应用事件和 AXSwift/AXObserver 读取应用与窗口元数据。
- WindowFollower：管理目标窗口生命周期；监听 moved、resized、focusedWindowChanged，并处理最小化、销毁、应用切换和退出。
- PanelPlacement：纯几何布局，统一 AX 与 AppKit 坐标，按窗口和屏幕交集选择目标屏幕，使用 visibleFrame 限制位置。
- FloatingPanelController：应用跟随状态与几何结果，承载 SwiftUI 面板。

事件路径：应用切换 → 获取目标窗口 → 注册通知 → 读取几何 → 计算面板位置 → 主线程更新面板。切换目标时解除旧观察，防止陈旧回调移动面板。

AX 调用应设置有限超时并避免阻塞界面。先实测通知完整性；仅在证实丢事件时增加有界、低频的几何校准，不默认用高频轮询代替通知。

## 验收条件

1. 能构建并启动真实 .app；权限未授予时有可操作提示，授权后重新检测可恢复。
2. 真实微信移动、缩放时面板跟随；持续输入过程中跟随不改变前台应用或中断键盘输入。
3. 单屏边缘与多屏不同排列下保持可见；几何计算覆盖负坐标、上下排列、屏幕移除及尺寸不足的单元测试。
4. 关闭、最小化、退出、重启和切换窗口后没有残留面板、崩溃或旧窗口跟随。
5. 手动拖动可脱离跟随，并能恢复。
6. 测量 AX 事件到面板更新的延迟，目标正常拖动时 p95 ≤ 100 ms；未测量前不声称达标。
7. 本阶段不截图、不联网分析、不读取聊天正文；代码检查确认无注入、数据库读取和客户端修改路径。

测试分为纯布局单元测试、构建验证和真实桌面验收。若缺少辅助功能授权或外接屏，明确标注相应项未验证。

## 后续阶段约束

- Phase 2：用户点击才用 ScreenCaptureKit 获取所选窗口图像，以 Vision 本地 OCR 生成 Context。保留来源、采集时间、OCR 置信信息；不能从窗口标题推断确定客户身份。截图默认不持久保存。
- Phase 3：DecisionProvider 与 LLMProvider 分开。Jev 实现结构化分类、评分和有限候选路由；开放式规划和回复交给生成模型。本地决策与可配置规则提供替代路径，Jev 不成为必需云依赖。模型路由受用户允许的供应商及成本上限约束，不因低置信度静默升级付费模型。
- Jev 官方依据：https://typesafe.ai/blog/introducing-system-one-models-and-jev 。其 early-access 状态及实际接口、中文效果、费用须在接入前重新验证。
- Local 是部署类别；Ollama 和 MLX 是不同运行适配器，避免把类别与供应商混为同级实现。OCR 使用 Vision，本地运行没有 API 按次费用，但仍消耗硬件资源。
- Phase 4：SQLite 保存确认过的客户、公司、交易、偏好与风险；LanceDB 保存摘要检索索引。实施前核实 Swift 接入方式，避免为向量存储提前引入后台 Python 服务。原始聊天不全量存储，记忆具备来源、纠错和删除能力。
- 外部模型调用须明确展示传出内容和目标供应商；回复先由用户审核，不自动发送。日报以有来源的已保存事项为依据。

## 实施顺序

确认本草案 → 验证 AXSwift 编译兼容性与锁定依赖 → 原生 App 和权限状态 → AX 窗口观察 → 先写布局行为测试再实现吸附 → 实机焦点与生命周期验收 → 记录通过项、失败项和未验证项。
