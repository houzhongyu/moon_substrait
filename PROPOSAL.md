# `houzhongyu/substrait` 项目申报书

## 基本信息
- **项目名称**：`houzhongyu/substrait` —— 纯 MoonBit 实现的 Substrait 跨语言查询计划 IR、Protobuf/JSON 编解码器、静态类型校验器与逻辑优化器
- **参赛者 GitHub ID**：`houzhongyu`
- **GitHub 仓库链接**：`https://github.com/houzhongyu/moon_substrait`
- **项目方向**：数据处理与数据库基础设施（对应章程附录一“数据处理与数据库”）
- **项目类型**：基于公开协议规范的原创实现（参考协议：[substrait-io/substrait](https://github.com/substrait-io/substrait)，Apache-2.0，本项目亦采用 Apache-2.0）

## 1. 项目价值与生态定位
- **生态缺口核查**：截至 2026 年 12 月 20 日，`mooncakes.io` 已收录 4,602 个模块，已有 DataFrame（`moondata`）、Parquet（`parquet`）、嵌入式分析引擎（`moonlake`）等组件，但**尚无任何 Substrait 实现（0 个模块）**。
- **为什么必须补齐**：Substrait 是 DuckDB、Apache DataFusion、Arrow Acero、Velox、Spark 与 Ibis 共同采用的跨语言关系代数计划标准。缺少 Substrait 层时，MoonBit 数据工具既无法接收 Python/Rust/SQL 前端发出的标准化执行计划，也无法将自身生成的查询计划下发给外部高性能执行引擎，更无法复用通用的静态校验与逻辑优化能力。

## 2. 预期使用场景
1. **跨语言查询计划互操作**：在浏览器 Wasm 或服务端 Native 环境下，直接反序列化 DuckDB / DataFusion / Ibis 导出的 Substrait 二进制 Protobuf 或 JSON 计划，完成静态校验与 `EXPLAIN` 展示。
2. **嵌入式 SQL/DataFrame 逻辑优化中台**：上层查询前端通过 `PlanBuilder` 构造标准逻辑计划，调用 `optimize_plan` 完成常量折叠、谓词下推（穿透 `Sort`/`Project+Emit`/`Inner Join`/`Cross Join`）、`Cross->Inner Join` 提升与 `Sort+Fetch->TopN` 融合，再输出优化后的标准计划。
3. **无外部依赖的测试与教学执行沙箱**：利用内置 `eval_plan` 内存参考求值器，在纯 MoonBit 中直接对 Substrait 计划做端到端回归测试与优化器等价性验证。

## 3. 交付范围与工程边界
**拟交付核心能力**：
- 覆盖 Substrait v0.65 核心规范的 17 种数据类型、6 类核心表达式、10 类关系算子（`Read`/`Filter`/`Project`/`Join` 8 种连接/`Cross`/`Aggregate`/`Sort`/`Fetch`/`TopN`/`Set`）与 `RelCommon.Direct/Emit`。
- **零 FFI 纯 MoonBit Protobuf3 二进制编解码器** + **标准 JSON 编解码器**，严格对齐官方 `.proto` 字段编号，支持未知字段跳过与 v0.44–0.60 旧字段（`extension_uris`、标量 `FetchRel`、非 packed `Emit`）向下兼容。
- **静态 Schema/类型校验器**（精确实现 Substrait `Project` 追加列后 `Emit` 与 `Join` 各类输出列宽规则，输出带节点路径的结构化错误码）。
- **不动点逻辑优化器**（常量折叠、布尔化简、过滤合并、谓词下推与字段索引重映射、`Cross->Join` 提升、`Sort+Fetch->TopN` 融合）。
- **参考求值器与自动化验证闭环**：支持 SQL 三值 `NULL` 逻辑、40 组随机多算子计划的优化前后语义等价与幂等性验证，以及 Python 独立 Protobuf 编码器字节级差分校验（204 字节逐位一致），四后端（`wasm`/`wasm-gc`/`js`/`native`）+ GitHub Actions CI 全通过并发布至 `mooncakes.io`。

**明确不做的边界**：
- 不做物理存储 I/O（如 Parquet/S3/Iceberg 文件读取，仅保留 `LocalFiles` 元数据编解码），避免与生态已有 `parquet`/`moonlake` 重复。
- 不做 SQL 文本词法语法解析器（定位在 SQL 前端之下的标准 IR 层）。
- 不实现自定义 `google.protobuf.Any` 私有扩展载荷的执行，但保证在线协议层完整跳过与透传。

## 4. 实现路径与技术取舍
- **无代码生成器、手写精简 Protobuf3 编解码层**：MoonBit 生态尚无成熟 `protoc` 插件链；手写 `ProtoWriter`/`ProtoReader` 仅需标准库 `Buffer` 与 `encoding/utf8`，零外部依赖即可四后端编译，且可精确处理 proto3 `oneof` 零值强制编码、packed/unpacked 兼容与历史版本字段回退。
- **优化器正确性优先于激进重写**：Substrait 采用位置索引（ordinal）而非列名，谓词下推穿透 `Project(Emit)` 或 `Join` 右侧时极易出现列号错位。本项目显式实现字段重映射 `remap_expr_fields` 与 `Emit` 复合 `compose_common`，并以“原计划 vs 优化计划 vs Protobuf 往返 vs JSON 往返”四路执行结果全等作为回归门禁，从机制上拦截列号错位 Bug。
