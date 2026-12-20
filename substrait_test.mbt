// Comprehensive blackbox test suite for houzhongyu/substrait:
// - All 17 Substrait types & literals Protobuf + JSON roundtrips
// - All 10 relational operators (Read, Filter, Project, Join [8 types], Cross, Aggregate, Sort, Fetch, TopN, Set)
// - Static schema/type validator positive & negative diagnostics
// - Relational algebra optimizer passes + 40-plan semantic equivalence & idempotence harness
// - Cross-language golden Protobuf wire compatibility vector

///|
test "all 17 Substrait types roundtrip via Protobuf" {
  let all_types : Array[@substrait.Type] = [
    @substrait.Type::Bool(Required),
    @substrait.Type::I8(Nullable),
    @substrait.Type::I16(Required),
    @substrait.Type::I32(Nullable),
    @substrait.Type::I64(Required),
    @substrait.Type::Fp32(Nullable),
    @substrait.Type::Fp64(Required),
    @substrait.Type::Str(Nullable),
    @substrait.Type::Binary(Required),
    @substrait.Type::Date(Nullable),
    @substrait.Type::Decimal(18, 4, Required),
    @substrait.Type::Timestamp(6, Nullable),
    @substrait.Type::TimestampTz(9, Required),
    @substrait.Type::Struct(
      [@substrait.t_i32(), @substrait.t_string(nullability=Nullable)],
      Required,
    ),
    @substrait.Type::List(@substrait.t_fp64(), Nullable),
    @substrait.Type::Map(
      @substrait.t_string(),
      @substrait.t_i64(nullability=Nullable),
      Required,
    ),
    @substrait.Type::UserDefined(7U, Nullable),
  ]
  for ty in all_types {
    let encoded = @substrait.encode_type(ty)
    let decoded = @substrait.decode_type(encoded)
    assert_eq(decoded, ty)
  }
}

///|
test "all literal & expression variants roundtrip via Protobuf" {
  let exprs : Array[@substrait.Expression] = [
    @substrait.lit_bool(false),
    @substrait.lit_bool(true),
    @substrait.Literal(@substrait.Literal::new(I8(-42))),
    @substrait.Literal(@substrait.Literal::new(I16(1024))),
    @substrait.lit_i32(-999),
    @substrait.lit_i64(0L),
    @substrait.lit_i64(-1234567890123L),
    @substrait.Literal(@substrait.Literal::new(Fp32(Float::from_double(1.5)))),
    @substrait.lit_fp64(-3.141592653589793),
    @substrait.lit_str(""),
    @substrait.lit_str("hello Substrait 世界"),
    @substrait.Literal(@substrait.Literal::new(Binary(b"\xde\xad\xbe\xef"))),
    @substrait.Literal(@substrait.Literal::new(Date(20442))),
    @substrait.Literal(@substrait.Literal::new(Timestamp(6, 1734652800000000L))),
    @substrait.Literal(@substrait.Literal::new(TimestampTz(3, 1734652800000L))),
    @substrait.lit_null(@substrait.t_string(nullability=Nullable)),
    @substrait.Literal(@substrait.Literal::new(EmptyList(@substrait.t_i32()))),
    @substrait.Literal(
      @substrait.Literal::new(
        List([@substrait.Literal::new(I32(1)), @substrait.Literal::new(I32(2))]),
      ),
    ),
    @substrait.Literal(
      @substrait.Literal::new(
        Struct([
          @substrait.Literal::new(I64(7L)),
          @substrait.Literal::new(Str("ok")),
        ]),
      ),
    ),
    @substrait.Selection({
      segment: StructField(1, Some(ListElement(0, None))),
      root: RootReference,
    }),
    @substrait.Selection({
      segment: StructField(0, None),
      root: OuterReference(2U),
    }),
    @substrait.IfThen({
      ifs: [
        {
          if_expr: @substrait.lit_bool(true),
          then_expr: @substrait.lit_i64(1L),
        },
      ],
      else_expr: @substrait.lit_i64(0L),
    }),
    @substrait.Cast({
      target_type: @substrait.t_fp64(),
      input: @substrait.col(0),
      failure_behavior: ReturnNull,
    }),
    @substrait.SingularOrList({
      value: @substrait.col(0),
      options: [@substrait.lit_str("A"), @substrait.lit_str("B")],
    }),
  ]
  for e in exprs {
    let encoded = @substrait.encode_expr(e)
    let decoded = @substrait.decode_expr(encoded)
    assert_eq(decoded, e)
  }
}

///|
fn make_sample_db() -> @substrait.Database {
  let db = @substrait.Database::new()
  db.register(
    "orders",
    @substrait.Table::new(["order_id", "cust_id", "amount", "status"], [
      [VInt(1L), VInt(10L), VFloat(250.0), VStr("PAID")],
      [VInt(2L), VInt(10L), VFloat(180.0), VStr("PAID")],
      [VInt(3L), VInt(10L), VFloat(50.0), VStr("PAID")],
      [VInt(4L), VInt(20L), VFloat(600.0), VStr("PAID")],
      [VInt(5L), VInt(30L), VFloat(320.0), VStr("PAID")],
      [VInt(6L), VInt(20L), VFloat(900.0), VStr("CANCELLED")],
      [VInt(7L), VInt(40L), VFloat(500.0), VStr("PAID")],
      [VInt(8L), VInt(50L), VNull, VStr("PAID")],
    ]),
  )
  db.register(
    "customers",
    @substrait.Table::new(["id", "name", "region"], [
      [VInt(10L), VStr("Alice"), VStr("APAC")],
      [VInt(20L), VStr("Bob"), VStr("APAC")],
      [VInt(30L), VStr("Cara"), VStr("APAC")],
      [VInt(40L), VStr("Dan"), VStr("EMEA")],
      [VInt(99L), VStr("Eve"), VStr("US")],
    ]),
  )
  db
}

///|
fn orders_schema() -> @substrait.NamedStruct {
  @substrait.NamedStruct::new(["order_id", "cust_id", "amount", "status"], [
    @substrait.t_i64(),
    @substrait.t_i64(),
    @substrait.t_fp64(nullability=Nullable),
    @substrait.t_string(),
  ])
}

///|
fn customers_schema() -> @substrait.NamedStruct {
  @substrait.NamedStruct::new(["id", "name", "region"], [
    @substrait.t_i64(),
    @substrait.t_string(),
    @substrait.t_string(),
  ])
}

///|
test "end-to-end Join + Filter + Aggregate + Sort + Fetch + Protobuf + JSON + Optimizer" {
  let b = @substrait.PlanBuilder::new()
  let orders = @substrait.rel_scan(["orders"], orders_schema())
  let customers = @substrait.rel_scan(["customers"], customers_schema())
  let crossed = @substrait.rel_cross(orders, customers)
  let cond = b.and_(
    b.and_(
      b.eq(@substrait.col(1), @substrait.col(4)),
      b.eq(@substrait.col(3), @substrait.lit_str("PAID")),
    ),
    b.and_(
      b.gt(
        @substrait.col(2),
        b.add(
          @substrait.lit_fp64(50.0),
          @substrait.lit_fp64(50.0),
          output_type=@substrait.t_fp64(),
        ),
      ),
      b.eq(@substrait.col(6), @substrait.lit_str("APAC")),
    ),
  )
  let filtered = @substrait.rel_filter(crossed, cond)
  let agg = @substrait.rel_aggregate(filtered, [@substrait.col(5)], [
    b.sum(@substrait.col(2)),
    b.count(@substrait.col(0)),
  ])
  let sorted = @substrait.rel_sort(agg, [
    { expr: @substrait.col(1), direction: DescNullsLast, },
  ])
  let limited = @substrait.rel_fetch(sorted, count=Some(2L))
  let plan = b.build(limited, ["customer_name", "total_spend", "order_count"])

  // 1. Validate original
  let v1 = @substrait.validate_plan(plan)
  assert_true(v1.is_ok())

  // 2. Optimize & verify rewrites fired
  let opt = @substrait.optimize_plan(plan)
  assert_true(opt.stats.constants_folded >= 1)
  assert_true(opt.stats.predicates_pushed >= 2)
  assert_eq(opt.stats.cross_to_join, 1)
  assert_eq(opt.stats.top_n_fused, 1)

  // 3. Validate optimized
  let v2 = @substrait.validate_plan(opt.plan)
  assert_true(v2.is_ok())

  // 4. Idempotence
  let opt2 = @substrait.optimize_plan(opt.plan)
  assert_eq(opt2.plan, opt.plan)

  // 5. Protobuf & JSON exact structural roundtrip
  let pb_decoded = @substrait.decode_plan(@substrait.encode_plan(opt.plan))
  assert_eq(pb_decoded, opt.plan)
  let json_decoded = @substrait.plan_from_json_string(
    @substrait.plan_to_json_string(opt.plan),
  )
  assert_eq(json_decoded, opt.plan)

  // 6. Semantic equivalence on real data
  let db = make_sample_db()
  let r_orig = @substrait.eval_plan(plan, db)
  let r_opt = @substrait.eval_plan(opt.plan, db)
  let r_pb = @substrait.eval_plan(pb_decoded, db)
  let r_js = @substrait.eval_plan(json_decoded, db)
  assert_eq(r_orig, r_opt)
  assert_eq(r_opt, r_pb)
  assert_eq(r_pb, r_js)
  assert_eq(r_opt.rows.length(), 2)
  assert_eq(r_opt.rows[0], [VStr("Bob"), VFloat(600.0), VInt(1L)])
  assert_eq(r_opt.rows[1], [VStr("Alice"), VFloat(430.0), VInt(2L)])
}

///|
test "all join types (Left, Right, Outer, LeftSemi, LeftAnti, RightSemi, RightAnti)" {
  let db = @substrait.Database::new()
  db.register(
    "l",
    @substrait.Table::new(["k", "lv"], [
      [VInt(1L), VStr("a")],
      [VInt(2L), VStr("b")],
    ]),
  )
  db.register(
    "r",
    @substrait.Table::new(["k", "rv"], [
      [VInt(2L), VStr("x")],
      [VInt(3L), VStr("y")],
    ]),
  )
  let ls = @substrait.NamedStruct::new(["k", "lv"], [
    @substrait.t_i64(),
    @substrait.t_string(),
  ])
  let rs = @substrait.NamedStruct::new(["k", "rv"], [
    @substrait.t_i64(),
    @substrait.t_string(),
  ])

  fn run_join(
    jt : @substrait.JoinType,
  ) -> @substrait.Table raise @substrait.EvalError {
    let b = @substrait.PlanBuilder::new()
    let j = @substrait.rel_join(
      @substrait.rel_scan(["l"], ls),
      @substrait.rel_scan(["r"], rs),
      jt,
      condition=Some(b.eq(@substrait.col(0), @substrait.col(2))),
    )
    let p = b.build(j, [])
    let v = @substrait.validate_plan(p)
    if !v.is_ok() {
      abort("validation failed")
    }
    @substrait.eval_plan(p, db)
  }

  assert_eq(run_join(Inner).rows, [[VInt(2L), VStr("b"), VInt(2L), VStr("x")]])
  assert_eq(run_join(Left).rows, [
    [VInt(1L), VStr("a"), VNull, VNull],
    [VInt(2L), VStr("b"), VInt(2L), VStr("x")],
  ])
  assert_eq(run_join(Right).rows, [
    [VInt(2L), VStr("b"), VInt(2L), VStr("x")],
    [VNull, VNull, VInt(3L), VStr("y")],
  ])
  assert_eq(run_join(Outer).rows.length(), 3)
  assert_eq(run_join(LeftSemi).rows, [[VInt(2L), VStr("b")]])
  assert_eq(run_join(LeftAnti).rows, [[VInt(1L), VStr("a")]])
  assert_eq(run_join(RightSemi).rows, [[VInt(2L), VStr("x")]])
  assert_eq(run_join(RightAnti).rows, [[VInt(3L), VStr("y")]])
}

///|
test "SetRel operations (UnionAll, UnionDistinct, Intersect, Minus) and TopN WithTies" {
  let s = @substrait.NamedStruct::new(["k"], [@substrait.t_i64()])
  let t1 = @substrait.rel_virtual(s, [
    [@substrait.lit_i64(1L)],
    [@substrait.lit_i64(2L)],
    [@substrait.lit_i64(2L)],
  ])
  let t2 = @substrait.rel_virtual(s, [
    [@substrait.lit_i64(2L)],
    [@substrait.lit_i64(3L)],
  ])
  let db = @substrait.Database::new()

  let b1 = @substrait.PlanBuilder::new()
  let p_ua = b1.build(@substrait.rel_set(UnionAll, [t1, t2]), ["k"])
  assert_eq(@substrait.eval_plan(p_ua, db).rows.length(), 5)

  let p_ud = b1.build(@substrait.rel_set(UnionDistinct, [t1, t2]), ["k"])
  assert_eq(@substrait.eval_plan(p_ud, db).rows, [
    [VInt(1L)],
    [VInt(2L)],
    [VInt(3L)],
  ])

  let p_in = b1.build(@substrait.rel_set(IntersectionPrimary, [t1, t2]), ["k"])
  assert_eq(@substrait.eval_plan(p_in, db).rows, [[VInt(2L)]])

  let p_mi = b1.build(@substrait.rel_set(MinusPrimary, [t1, t2]), ["k"])
  assert_eq(@substrait.eval_plan(p_mi, db).rows, [[VInt(1L)]])

  // TopN WithTies: [30, 20, 20, 10] top 2 with ties returns 3 rows!
  let tv = @substrait.rel_virtual(s, [
    [@substrait.lit_i64(10L)],
    [@substrait.lit_i64(20L)],
    [@substrait.lit_i64(30L)],
    [@substrait.lit_i64(20L)],
  ])
  let p_ties = b1.build(
    @substrait.rel_top_n(
      tv,
      [{ expr: @substrait.col(0), direction: DescNullsLast, }],
      count=Some(2L),
      mode=WithTies,
    ),
    ["k"],
  )
  assert_eq(@substrait.eval_plan(p_ties, db).rows, [
    [VInt(30L)],
    [VInt(20L)],
    [VInt(20L)],
  ])
}

///|
test "Aggregate FILTER(WHERE), COUNT(DISTINCT), MIN/MAX/AVG and NULL sort ordering" {
  let db = make_sample_db()
  let b = @substrait.PlanBuilder::new()
  let scan = @substrait.rel_scan(["orders"], orders_schema())
  let agg = @substrait.rel_aggregate(scan, [], [
    b.count(@substrait.col(1), invocation=Distinct),
    b.sum(
      @substrait.col(2),
      filter=Some(b.eq(@substrait.col(3), @substrait.lit_str("PAID"))),
    ),
    b.avg(
      @substrait.col(2),
      filter=Some(b.eq(@substrait.col(3), @substrait.lit_str("PAID"))),
    ),
    b.min_(@substrait.col(2), @substrait.t_fp64()),
    b.max_(@substrait.col(2), @substrait.t_fp64()),
  ])
  let plan = b.build(agg, [
    "distinct_custs", "paid_sum", "paid_avg", "min_amt", "max_amt",
  ])
  assert_true(@substrait.validate_plan(plan).is_ok())
  let res = @substrait.eval_plan(plan, db)
  assert_eq(res.rows.length(), 1)
  assert_eq(res.rows[0][0], VInt(5L)) // 10,20,30,40,50
  assert_eq(res.rows[0][1], VFloat(1900.0)) // 250+180+50+600+320+500
  assert_eq(res.rows[0][3], VFloat(50.0))
  assert_eq(res.rows[0][4], VFloat(900.0))

  // NULLS FIRST vs NULLS LAST
  let s_nf = b.build(
    @substrait.rel_sort(scan, [
      { expr: @substrait.col(2), direction: AscNullsFirst, },
    ]),
    ["order_id", "cust_id", "amount", "status"],
  )
  let r_nf = @substrait.eval_plan(s_nf, db)
  assert_eq(r_nf.rows[0][2], VNull)

  let s_nl = b.build(
    @substrait.rel_sort(scan, [
      { expr: @substrait.col(2), direction: AscNullsLast, },
    ]),
    ["order_id", "cust_id", "amount", "status"],
  )
  let r_nl = @substrait.eval_plan(s_nl, db)
  assert_eq(r_nl.rows[r_nl.rows.length() - 1][2], VNull)
}

///|
test "static validator detects all structural and type errors with exact codes" {
  // 1. Empty plan
  let empty = @substrait.Plan::new([])
  let v_empty = @substrait.validate_plan(empty)
  assert_false(v_empty.is_ok())
  assert_eq(v_empty.diagnostics[0].code, "E_EMPTY_PLAN")

  // 2. Out-of-bounds field reference & non-bool filter & undeclared function & bad emit & root names mismatch
  let b = @substrait.PlanBuilder::new()
  let scan = @substrait.rel_scan(["orders"], orders_schema())
  let bad_filter = @substrait.rel_filter(scan, @substrait.lit_i64(42L)) // E_NON_BOOL_FILTER
  let bad_proj = @substrait.rel_project(
    bad_filter,
    [
      @substrait.col(99), // E_FIELD_OUT_OF_RANGE
      @substrait.ScalarFunction({
        function_reference: 777U, // E_UNKNOWN_FUNC
        arguments: [],
        options: [],
        output_type: @substrait.t_i64(),
      }),
    ],
    common=@substrait.RelCommon::emit([0, 50]), // E_EMIT_OUT_OF_RANGE
  )
  let bad_plan = b.build(bad_proj, ["only_one_name"]) // E_ROOT_NAME_COUNT
  let vr = @substrait.validate_plan(bad_plan)
  assert_false(vr.is_ok())
  let codes = vr.diagnostics.map(fn(d) { d.code })
  assert_true(codes.contains("E_NON_BOOL_FILTER"))
  assert_true(codes.contains("E_FIELD_OUT_OF_RANGE"))
  assert_true(codes.contains("E_UNKNOWN_FUNC"))
  assert_true(codes.contains("E_EMIT_OUT_OF_RANGE"))
  assert_true(codes.contains("E_ROOT_NAME_COUNT"))

  // 3. SetRel column count & type mismatch
  let s1 = @substrait.rel_scan(["orders"], orders_schema())
  let s2 = @substrait.rel_scan(["customers"], customers_schema())
  let bad_set = b.build(@substrait.rel_set(UnionAll, [s1, s2]), [])
  let vs = @substrait.validate_plan(bad_set)
  assert_false(vs.is_ok())
  assert_true(vs.diagnostics.map(fn(d) { d.code }).contains("E_SET_COL_COUNT"))
}

///|
test "optimizer soundness harness across 40 diverse generated query plans" {
  // Deterministic LCG generates 40 distinct plans combining:
  //   - constant arithmetic & boolean identities
  //   - redundant Filter(true, ...), stacked filters
  //   - Project with Emit remapping + pushed predicates
  //   - Sort + Filter pushdown + Sort + Fetch -> TopN fusion
  //   - Inner Join & Cross Join predicate splitting
  let db = make_sample_db()
  let mut seed = 1337UL
  fn next_u32() -> Int32 {
    seed = seed * 6364136223846793005UL + 1442695040888963407UL
    ((seed >> 33) & 0x7FFFFFFFUL).to_int()
  }

  let thresholds : Array[Double] = [50.0, 100.0, 200.0, 300.0, 450.0]
  let regions : Array[String] = ["APAC", "EMEA", "US"]

  for i = 0; i < 40; i = i + 1 {
    let b = @substrait.PlanBuilder::new()
    let orders = @substrait.rel_scan(["orders"], orders_schema())
    let customers = @substrait.rel_scan(["customers"], customers_schema())
    let th = thresholds[next_u32() % thresholds.length()]
    let reg = regions[next_u32() % regions.length()]
    let use_cross = next_u32() % 2 == 0
    let add_const_fold = next_u32() % 2 == 0
    let add_emit_proj = next_u32() % 2 == 0
    let add_top_n = next_u32() % 2 == 0
    let limit_k = (next_u32() % 4 + 1).to_int64()

    let base_join = if use_cross {
      @substrait.rel_cross(orders, customers)
    } else {
      @substrait.rel_join(
        orders,
        customers,
        Inner,
        condition=Some(b.eq(@substrait.col(1), @substrait.col(4))),
      )
    }

    let th_expr = if add_const_fold {
      b.add(
        @substrait.lit_fp64(th / 2.0),
        @substrait.lit_fp64(th / 2.0),
        output_type=@substrait.t_fp64(),
      )
    } else {
      @substrait.lit_fp64(th)
    }
    let left_pred = b.and_(
      b.gt(@substrait.col(2), th_expr),
      b.or_(
        @substrait.lit_bool(false),
        b.eq(@substrait.col(3), @substrait.lit_str("PAID")),
      ),
    )
    let right_pred = b.and_(
      @substrait.lit_bool(true),
      b.eq(@substrait.col(6), @substrait.lit_str(reg)),
    )
    let full_pred = if use_cross {
      b.and_(
        b.eq(@substrait.col(1), @substrait.col(4)),
        b.and_(left_pred, right_pred),
      )
    } else {
      b.and_(left_pred, right_pred)
    }

    let mut node = @substrait.rel_filter(base_join, full_pred)
    // Wrap in trivial true filter to test filter elimination
    node = @substrait.rel_filter(
      node,
      b.not_(b.not_(@substrait.lit_bool(true))),
    )

    // Optional Project with Emit reordering + filter above Project
    if add_emit_proj {
      node = @substrait.rel_project(
        node,
        [
          b.mul(
            @substrait.col(2),
            @substrait.lit_fp64(2.0),
            output_type=@substrait.t_fp64(nullability=Nullable),
          ),
        ],
        common=@substrait.RelCommon::emit([0, 5, 2, 7]),
      )
      // Push filter referencing col 0 (order_id) through Project Emit!
      node = @substrait.rel_filter(
        node,
        b.gte(@substrait.col(0), @substrait.lit_i64(1L)),
      )
      node = @substrait.rel_sort(node, [
        { expr: @substrait.col(0), direction: AscNullsLast, },
      ])
      if add_top_n {
        node = @substrait.rel_fetch(node, count=Some(limit_k))
      }
      let plan = b.build(node, ["order_id", "name", "amount", "double_amount"])
      let opt = @substrait.optimize_plan(plan)
      assert_true(@substrait.validate_plan(plan).is_ok())
      assert_true(@substrait.validate_plan(opt.plan).is_ok())
      // Exact semantic equivalence & codec invariance
      let expected = @substrait.eval_plan(plan, db)
      let actual = @substrait.eval_plan(opt.plan, db)
      assert_eq(actual, expected)
      let roundtrip = @substrait.decode_plan(@substrait.encode_plan(opt.plan))
      assert_eq(roundtrip, opt.plan)
      assert_eq(@substrait.optimize_plan(opt.plan).plan, opt.plan)
    } else {
      node = @substrait.rel_sort(node, [
        { expr: @substrait.col(0), direction: AscNullsLast, },
      ])
      if add_top_n {
        node = @substrait.rel_fetch(node, count=Some(limit_k))
      }
      let plan = b.build(node, [
        "order_id", "cust_id", "amount", "status", "id", "name", "region",
      ])
      let opt = @substrait.optimize_plan(plan)
      assert_true(@substrait.validate_plan(plan).is_ok())
      assert_true(@substrait.validate_plan(opt.plan).is_ok())
      assert_eq(
        @substrait.eval_plan(opt.plan, db),
        @substrait.eval_plan(plan, db),
      )
      assert_eq(
        @substrait.plan_from_json_string(
          @substrait.plan_to_json_string(opt.plan),
        ),
        opt.plan,
      )
      assert_eq(@substrait.optimize_plan(opt.plan).plan, opt.plan)
    }
  }
}

///|
test "cross-language bit-exact Protobuf wire parity with Python reference encoder" {
  let py_ref_hex = "320e10412a0a707974686f6e5f726566422f0801122b657874656e73696f6e3a696f2e7375627374726169743a66756e6374696f6e735f636f6d70617269736f6e120a1a0810011a02677420011a7d127b0a6e1a6c0a020a001260125e0a020a00122f0a2d0a020a00121b0a0269640a057072696365120e0a043a0210020a045a02100218023a0a0a0870726f64756374731a271a2508011a040a021001220c1a0a12080a04120208012200220d1a0b0a09590000000000e0584032040a0238051202696412057072696365"
  let b = @substrait.PlanBuilder::new(producer="python_ref")
  let schema = @substrait.NamedStruct::new(["id", "price"], [
    @substrait.t_i64(),
    @substrait.t_fp64(),
  ])
  let scan = @substrait.rel_scan(["products"], schema)
  let flt = @substrait.rel_filter(
    scan,
    b.gt(@substrait.col(1), @substrait.lit_fp64(99.5)),
  )
  let lim = @substrait.rel_fetch(flt, count=Some(5L))
  let plan = b.build(lim, ["id", "price"])

  // 1. Exact byte-for-byte wire identity (204 bytes)
  let mbt_bytes = @substrait.encode_plan(plan)
  assert_eq(mbt_bytes.length(), 204)
  assert_eq(@substrait.bytes_to_hex(mbt_bytes), py_ref_hex)

  // 2. Decode Python-generated wire bytes in MoonBit and execute
  let decoded = @substrait.decode_plan(@substrait.hex_to_bytes(py_ref_hex))
  assert_eq(decoded, plan)
  assert_true(@substrait.validate_plan(decoded).is_ok())

  let db = @substrait.Database::new()
  db.register(
    "products",
    @substrait.Table::new(["id", "price"], [
      [VInt(1L), VFloat(50.0)],
      [VInt(2L), VFloat(120.0)],
      [VInt(3L), VFloat(250.0)],
    ]),
  )
  let out = @substrait.eval_plan(decoded, db)
  assert_eq(out.rows, [[VInt(2L), VFloat(120.0)], [VInt(3L), VFloat(250.0)]])
}
