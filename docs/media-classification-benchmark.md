# 离线媒体分类基准

2026-09-23：**证据不足**。当前人工确认样本数为 0，所有类别缺少真实支持数据。没有准确率或分类安全性的结论。

开发者工具已完成合成指标与 FIFO 隐私测试。固定的 llama.cpp `b10976` 在真实合成图片 FIFO 测试中返回非零，诊断为 `Failed to get file size`，无法消费非可寻址的管道输入。因此当前固定运行时的私人基准被阻塞；不得回退为解密图片临时文件。此问题不同于 Task 5 中成功运行后输出格式不合规的 `unknown` 回退。

## Stage 1 验证与交接状态

2026-09-23 Task 7 在 `d7b28f0` 上重新验证：Swift 全量 317 项、0 失败；下载、分类、指标与 FIFO 四项离线 shell suite 通过；Release 构建通过。原海报/链接合成复现适配分类边界后额外 2 项通过，临时副本随后移除，原忽略文件未变。未增加生产行为。精确命令、测试范围和环境限制见 [整体验证记录](verification.md)。

| 证据 | 已知结果 | 不能据此推出 |
| --- | --- | --- |
| Task 5 普通文件合成图的真实 VLM 冒烟 | 已执行推理；不合规 JSON 字符串被严格解析为 unknown | 标签正确、准确率可用、支持 FIFO |
| Task 6 合成图的真实 FIFO 冒烟 | 固定 b10976 无法取得 FIFO 文件大小，非零退出 | 私人基准已运行、可改用明文临时图 |
| Task 7 假运行时和合成测试 | 分类放行、聚合指标与隐私传输代码路径通过 | 真实模型质量、真实 UI/微信验收 |
| 人工确认样本 | 0；所有类别均为证据不足 | non_text_as_text_count 为 0 意味着安全或零误放行 |

Task 5/6 的真实模型结果为同日已记录证据，Task 7 未重跑真实模型或读取私人样本。未对任一真实类别报告 precision/recall，未确定正文放行阈值。Stage 1 的成果是基准工具和默认拒绝正文 OCR 的边界，不是生产分类器准确率或已完成的 24 小时同步。告知弹窗、实际标签选择/保存/重开/删除、裁切手势、焦点交接及真实微信均仍待实机验收。

Stage 2 尚未启动。分类契约已扩为十二类，其中十一类是明确类别、`unknown` 用于拒识。先解决不产生明文临时图片的真实运行时输入问题，再收集十一种明确类别和 unknown 拒绝样本；只有基准证据支持可辩护的正文放行阈值后，才单独制定训练、按会话/主题隔离留出集、校准、Core ML 转换、10–20 MB 包体验证与生产启用计划。

## 当前聚合结果

sample_count: 0
unknown_rate: 证据不足
non_text_as_text_count: 0

| kind | support | precision | recall |
| --- | ---: | ---: | ---: |
| text_message | 0 | 证据不足 | 证据不足 |
| image | 0 | 证据不足 | 证据不足 |
| video | 0 | 证据不足 | 证据不足 |
| file | 0 | 证据不足 | 证据不足 |
| link_card | 0 | 证据不足 | 证据不足 |
| mini_program | 0 | 证据不足 | 证据不足 |
| sticker | 0 | 证据不足 | 证据不足 |
| voice | 0 | 证据不足 | 证据不足 |
| system_message | 0 | 证据不足 | 证据不足 |
| merged_chat_record | 0 | 证据不足 | 证据不足 |
| quoted_message | 0 | 证据不足 | 证据不足 |
| unknown | 0 | 证据不足 | 证据不足 |

| truth / prediction | text_message | image | video | file | link_card | mini_program | sticker | voice | system_message | merged_chat_record | quoted_message | unknown |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| text_message | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| image | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| video | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| file | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| link_card | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| mini_program | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| sticker | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| voice | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| system_message | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| merged_chat_record | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| quoted_message | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| unknown | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |

## 指标定义与使用

`support` 为人工真值样本数；precision = TP / 预测该类的数量，recall = TP / support。分母为零或类别无支持样本时显示“证据不足”。unknown_rate 为所有预测为 unknown 的数量 / 样本总数（包括真值为 unknown 的样本）；non_text_as_text_count 为真值不是 text_message、预测却是 text_message 的数量。矩阵行是真值、列是预测，顺序来自 `MessageKind.allCases`。存在无样本类别时整份报告也标记证据不足，不用 100% 填补缺失证据。

从仓库根目录运行：

```sh
swift run MediaBenchmark evaluate synthetic.jsonl
swift run MediaBenchmark run
bash Tests/MediaBenchmark/evaluate-tests.sh
bash Tests/MediaBenchmark/fifo-tests.sh
```

`evaluate` 的 JSONL 每行仅允许 `sample_id`（UUID）、`truth` 和 `prediction` 三个字符串字段。重复 UUID、旧别名和其他无效标签均导致非零退出；不会输出部分指标或原始输入。只应保存聚合 Markdown，不保存私人逐样本 JSONL。

`run` 逐张读取人工确认的加密样本，图片只在内存和 FIFO 中经过。FIFO 为 0600，唯一临时目录为 0700；成功、错误、超时和可捕获的中断均清理目录。SIGKILL 或断电无法执行任何程序的清理逻辑，但残留 FIFO 不含文件中的图片字节。标准错误与模型解释不进入报告；输出只包含计数、比例与矩阵。运行失败中止整次报告，先前已经完成的样本可保留建议字段。只有成功运行后的严格有效预测或格式回退 `unknown` 才写入建议，不改人工标签和 PNG。

`fifo-smoke <classifier> <seconds> [synthetic-PNG]` 只用于开发测试，默认在内存创建合成 PNG。真实模型兼容性验证应先使用合成图片；当前固定版本已确认失败，私人图片传输不可用。生产 `AISecretary` 目标不依赖也不启动 `MediaBenchmark`。

## 复用选择

复用既有 SQLCipher 存档、Task 5 固定并校验的 llama.cpp 工具，以及系统 Foundation / Darwin 的管道与进程接口。聚合计算只用 Foundation，没有新增依赖或上传路径。[Apple Pipe 文档](https://developer.apple.com/documentation/foundation/pipe)描述了内核缓冲的进程通信；命名 FIFO 及独立进程组采用系统 POSIX 接口。现有 llama.cpp 工具已承担模型调用，不引入另一套评测框架来处理十二个标签的计数。
