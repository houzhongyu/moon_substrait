// Runnable CLI demonstration of moon_substrait:
// Builds an analytical Join + Filter + Aggregate + Sort + Limit query plan,
// validates its schema, optimizes it, verifies Protobuf & JSON wire roundtrips,
// and proves semantic equivalence on an in-memory dataset.

///|
fn main {
  let b = @sub.PlanBuilder::new(producer="moon_substrait_demo")
  let orders_schema = @sub.NamedStruct::new(
    ["order_id", "cust_id", "amount", "status"],
    [@sub.t_i64(), @sub.t_i64(), @sub.t_fp64(), @sub.t_string()],
  )
  let customers_schema = @sub.NamedStruct::new(["id", "name", "region"], [
    @sub.t_i64(),
    @sub.t_string(),
    @sub.t_string(),
  ])

  // Deliberately unoptimized plan: CrossJoin -> Filter(join + left + right + const) -> Agg -> Sort -> Fetch
  let orders = @sub.rel_scan(["orders"], orders_schema)
  let customers = @sub.rel_scan(["customers"], customers_schema)
  let crossed = @sub.rel_cross(orders, customers)
  let cond = b.and_(
    b.and_(
      b.eq(@sub.col(1), @sub.col(4)),
      b.eq(@sub.col(3), @sub.lit_str("PAID")),
    ),
    b.and_(
      b.gt(
        @sub.col(2),
        b.add(
          @sub.lit_fp64(50.0),
          @sub.lit_fp64(50.0),
          output_type=@sub.t_fp64(),
        ),
      ),
      b.eq(@sub.col(6), @sub.lit_str("APAC")),
    ),
  )
  let filtered = @sub.rel_filter(crossed, cond)
  let agg = @sub.rel_aggregate(filtered, [@sub.col(5)], [
    b.sum(@sub.col(2)),
    b.count(@sub.col(0)),
  ])
  let sorted = @sub.rel_sort(agg, [
    { expr: @sub.col(1), direction: DescNullsLast, },
  ])
  let limited = @sub.rel_fetch(sorted, count=Some(2L))
  let plan = b.build(limited, ["customer_name", "total_spend", "order_count"])

  println("=== 1. Original Substrait Plan ===")
  println(@sub.explain_plan(plan))

  let val_res = @sub.validate_plan(plan)
  println(
    "Static validation passed: \{val_res.is_ok()} (diagnostics: \{val_res.diagnostics.length()})",
  )

  let opt_res = @sub.optimize_plan(plan)
  println("\n=== 2. Optimized Substrait Plan ===")
  println(@sub.explain_plan(opt_res.plan))
  println(
    "Optimizer stats: constants_folded=\{opt_res.stats.constants_folded}, predicates_pushed=\{opt_res.stats.predicates_pushed}, cross_to_join=\{opt_res.stats.cross_to_join}, top_n_fused=\{opt_res.stats.top_n_fused}, rounds=\{opt_res.stats.rounds}",
  )

  let encoded = @sub.encode_plan(opt_res.plan)
  let json_str = @sub.plan_to_json_string(opt_res.plan)
  println("\n=== 3. Wire Serialization ===")
  println("Protobuf binary size: \{encoded.length()} bytes")
  println("Canonical JSON size:  \{json_str.length()} chars")

  let db = @sub.Database::new()
  db.register(
    "orders",
    @sub.Table::new(["order_id", "cust_id", "amount", "status"], [
      [VInt(1L), VInt(10L), VFloat(250.0), VStr("PAID")],
      [VInt(2L), VInt(10L), VFloat(180.0), VStr("PAID")],
      [VInt(3L), VInt(10L), VFloat(50.0), VStr("PAID")],
      [VInt(4L), VInt(20L), VFloat(600.0), VStr("PAID")],
      [VInt(5L), VInt(30L), VFloat(320.0), VStr("PAID")],
      [VInt(6L), VInt(20L), VFloat(900.0), VStr("CANCELLED")],
      [VInt(7L), VInt(40L), VFloat(500.0), VStr("PAID")],
    ]),
  )
  db.register(
    "customers",
    @sub.Table::new(["id", "name", "region"], [
      [VInt(10L), VStr("Alice"), VStr("APAC")],
      [VInt(20L), VStr("Bob"), VStr("APAC")],
      [VInt(30L), VStr("Cara"), VStr("APAC")],
      [VInt(40L), VStr("Dan"), VStr("EMEA")],
    ]),
  )

  try {
    let decoded = @sub.decode_plan(encoded)
    let from_json = @sub.plan_from_json_string(json_str)
    let t_orig = @sub.eval_plan(plan, db)
    let t_opt = @sub.eval_plan(opt_res.plan, db)
    let t_pb = @sub.eval_plan(decoded, db)
    let t_json = @sub.eval_plan(from_json, db)
    println("\n=== 4. Reference Evaluator Output ===")
    println(t_opt.pretty_print())
    println(
      "Equivalence check (orig == opt == pb_roundtrip == json_roundtrip): \{t_orig == t_opt && t_opt == t_pb && t_pb == t_json}",
    )
  } catch {
    err => println("Error: \{err}")
  }
}
