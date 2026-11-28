# AI秘书项目规则

- 涉及新增 macOS/Swift 集成时，优先检查相关 Apple 框架或已有开源实现。优先 Fork、复用或集成维护中的 MIT / Apache / BSD 项目；评估许可证、维护状态、macOS/Swift 适配、隐私、成本和测试。没有合适实现时，记录原因后只写必要的适配代码，不重复造轮子；也不要为小功能引入庞大依赖。许可证不明确的仓库只能借鉴公开思路，不能复制代码。
- 当前可参考 [UseChat](https://github.com/CosmosShadow/usechat) 的“可见窗口截图 + OCR/布局提示 + 结构化校验”流程；它的视觉模型、发送和监控能力不自动纳入本产品。[wechat-summary](https://github.com/jackwener/wechat-summary) 是 MIT 许可，可借鉴多点投票的布局定位与本地 Vision OCR，但其滚动截图和 Claude 上传不自动纳入。[wechat-backup-tools](https://github.com/hyjing/wechat-backup-tools) 可参考截图裁切与左右消息区分思路，但仓库未见明确许可证，不复制其代码。
- 坚持系统级 Context Agent 红线：不注入/Hook/修改微信，不读取微信数据库、缓存或内部协议，不从辅助功能树读取聊天正文。只处理用户授权的可见窗口与截图；不得为了复用项目突破此边界。
- 保持 Swift/SwiftUI 原生架构和本地 Vision OCR 默认路径。外部模型或服务必须通过可替换 Provider，且不得未经用户选择上传聊天截图或文字。
