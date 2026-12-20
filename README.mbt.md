# houzhongyu/substrait

Pure MoonBit implementation of the **[Substrait](https://substrait.io)** cross-language query plan Intermediate Representation (v0.65.0), with zero FFI and full support across `wasm`, `wasm-gc`, `js`, and `native` targets.

Substrait is the standard binary/JSON relational algebra exchange format shared by DuckDB, Apache DataFusion, Apache Arrow Acero, Velox, Apache Spark, and Ibis. `houzhongyu/substrait` brings Substrait plan construction, wire interoperability, static schema/type validation, logical optimization, and reference execution into the MoonBit data ecosystem.

## Key Capabilities

- **Core Substrait v0.65 IR (`types.mbt`, `expr.mbt`, `rel.mbt`)**:
  - 17 typed data types (`Bool`, `I8..I64`, `Fp32/Fp64`, `Str`, `Binary`, `Date`, `Decimal`, `Timestamp`, `TimestampTz`, `Struct`, `List`, `Map`, `UserDefined`) with `Nullability` and DFS `NamedStruct` schemas.
  - Expressions (`Literal`, `FieldReference` with nested segments/outer refs, `ScalarFunction`, `IfThen`, `Cast`, `SingularOrList`, `SortField`, `AggregateFunction`).
  - 10 relational operators (`Read` [NamedTable / VirtualTable / LocalFiles], `Filter`, `Project`, `Join` [Inner/Left/Right/Outer/Semi/Anti/Single], `Cross`, `Aggregate`, `Sort`, `Fetch`, `TopN`, `Set`) with full `RelCommon.Direct` and `RelCommon.Emit` output remapping.
- **Pure-MoonBit Protobuf3 Wire Codec (`proto.mbt`)**:
  - Exact field numbers verified against upstream [`substrait-io/substrait`](https://github.com/substrait-io/substrait) (`plan.proto`, `type.proto`, `algebra.proto`, `extensions/extensions.proto`).
  - Forward-compatible unknown-field skipping, packed & unpacked repeated varint decoding, and backwards-compatible decoding for Substrait v0.44–0.60 (`extension_uris`, scalar `FetchRel.offset/count`, legacy `Grouping.grouping_expressions`).
  - Bit-exact 204-byte wire parity verified against an independent Python Protobuf encoder (`scripts/diff_proto_verify.py`).
- **Canonical Substrait JSON Codec (`json_codec.mbt`)** & **SQL-style `EXPLAIN` (`explain.mbt`)**.
- **Static Schema & Type Validator (`validate.mbt`)**:
  - Bottom-up schema inference enforcing Substrait's `ProjectRel` append-then-emit and `JoinRel` left/right/semi/anti column indexing semantics, emitting structured diagnostics (`E_FIELD_OUT_OF_RANGE`, `E_UNKNOWN_FUNC`, `E_NON_BOOL_FILTER`, `E_EMIT_OUT_OF_RANGE`, `E_ROOT_NAME_COUNT`, `E_SET_COL_COUNT`, etc.).
- **Fixed-Point Logical Query Optimizer (`optimize.mbt`)**:
  - Constant folding & boolean simplification, trivial filter elimination & filter merging, predicate pushdown through `Sort`/`Project` (including `Emit` remapping)/`Inner Join`/`Cross Join`/`Read`, `CrossJoin + Filter -> Inner Join` promotion, and `Sort + Fetch -> TopN` fusion.
- **Reference In-Memory Evaluator (`eval.mbt`)**:
  - SQL three-valued `NULL` logic, all join types, `FILTER(WHERE ...)` and `DISTINCT` aggregates, `NULLS FIRST/LAST` sorting, `TopN WITH TIES`, and set operators — used to verify optimizer semantic equivalence across 40 generated multi-operator query plans.

## Quick Start

Add the module to your project:

```bash
moon add houzhongyu/substrait
```

Run the end-to-end CLI demo (builds an analytical Join + Filter + Aggregate + Sort + Limit query, validates, optimizes, roundtrips via Protobuf & JSON, and checks execution equivalence):

```bash
moon run cmd/main
```

### Usage Example

```mbt check
///|
test "readme quickstart: build, validate, optimize, serialize, evaluate" {
  let b = @substrait.PlanBuilder::new()
  let schema = @substrait.NamedStruct::new(["id", "amount", "active"], [
    @substrait.t_i64(),
    @substrait.t_fp64(),
    @substrait.t_bool(),
  ])
  let scan = @substrait.rel_scan(["tx"], schema)
  let flt = @substrait.rel_filter(
    scan,
    b.and_(
      b.gt(
        @substrait.col(1),
        b.add(
          @substrait.lit_fp64(40.0),
          @substrait.lit_fp64(60.0),
          output_type=@substrait.t_fp64(),
        ),
      ),
      @substrait.col(2),
    ),
  )
  let sorted = @substrait.rel_sort(flt, [
    { expr: @substrait.col(1), direction: DescNullsLast, },
  ])
  let top1 = @substrait.rel_fetch(sorted, count=Some(1L))
  let plan = b.build(top1, ["id", "amount", "active"])

  assert_true(@substrait.validate_plan(plan).is_ok())

  let opt = @substrait.optimize_plan(plan)
  assert_eq(opt.stats.constants_folded, 1)
  assert_eq(opt.stats.top_n_fused, 1)
  assert_eq(opt.stats.predicates_pushed, 1)

  let wire = @substrait.encode_plan(opt.plan)
  let decoded = @substrait.decode_plan(wire)
  assert_eq(decoded, opt.plan)

  let db = @substrait.Database::new()
  db.register(
    "tx",
    @substrait.Table::new(["id", "amount", "active"], [
      [VInt(1L), VFloat(80.0), VBool(true)],
      [VInt(2L), VFloat(150.0), VBool(true)],
      [VInt(3L), VFloat(300.0), VBool(false)],
      [VInt(4L), VFloat(220.0), VBool(true)],
    ]),
  )
  let res_orig = @substrait.eval_plan(plan, db)
  let res_opt = @substrait.eval_plan(decoded, db)
  assert_eq(res_orig, res_opt)
  assert_eq(res_opt.rows, [[VInt(4L), VFloat(220.0), VBool(true)]])
}
```

## Verification & Testing

```bash
# Strict check with zero warnings
moon check --deny-warn

# Full test suite across all 4 targets (wasm, wasm-gc, js, native)
moon test --target all
moon test --target all --release

# Independent Python Protobuf3 wire-format reference generator
python3 scripts/diff_proto_verify.py
```

## Specification Reference & License

- Wire format and IR semantics follow [Substrait](https://github.com/substrait-io/substrait) (Apache-2.0).
- This library is an original pure-MoonBit implementation licensed under **Apache-2.0**.
