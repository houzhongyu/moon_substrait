///|
fn window_data() -> @substrait.Rel {
  @substrait.rel_virtual(
    @substrait.NamedStruct::new(["k"], [@substrait.t_i64()]),
    [
      [@substrait.lit_i64(1L)],
      [@substrait.lit_i64(2L)],
      [@substrait.lit_i64(3L)],
    ],
  )
}

///|
test "Fetch and TopN clamp Int64 windows before narrowing or adding" {
  let b = @substrait.PlanBuilder::new()
  let db = @substrait.Database::new()
  let input = window_data()
  let sorts : Array[@substrait.SortField] = [
    { expr: @substrait.col(0), direction: AscNullsLast, },
  ]
  for
    (off, n, expected) in [
      (4294967296L, 1L, []),
      (1L, 2147483647L, [[@substrait.VInt(2L)], [@substrait.VInt(3L)]]),
      (
        0L,
        9223372036854775807L,
        [[@substrait.VInt(1L)], [@substrait.VInt(2L)], [@substrait.VInt(3L)]],
      ),
      (1L, 0L, []),
    ] {
    for
      rel in [
        @substrait.rel_fetch(input, offset=Some(off), count=Some(n)),
        @substrait.rel_top_n(
          input,
          sorts,
          offset=Some(off),
          count=Some(n),
          mode=WithTies,
        ),
      ] {
      assert_eq(@substrait.eval_plan(b.build(rel, ["k"]), db).rows, expected)
    }
  }
}

///|
test "window expressions use a scalar scope in both Fetch and TopN" {
  let b = @substrait.PlanBuilder::new()
  let input = window_data()
  let common = @substrait.RelCommon::direct()
  let sorts : Array[@substrait.SortField] = [
    { expr: @substrait.col(0), direction: AscNullsLast, },
  ]
  for
    (expr, expected) in [
      (@substrait.lit_str("two"), "E_WINDOW_TYPE"),
      (@substrait.lit_i64(-1L), "E_WINDOW_NEGATIVE"),
      (@substrait.lit_i32(-2), "E_WINDOW_NEGATIVE"),
      (@substrait.col(0), "E_FIELD_OUT_OF_RANGE"),
    ] {
    for
      rel in [
        @substrait.Fetch({
          input,
          common,
          offset_expr: Some(expr),
          count_expr: None,
        }),
        @substrait.TopN({
          input,
          common,
          sorts,
          offset: None,
          count: Some(expr),
          mode: RowsOnly,
        }),
      ] {
      let p = b.build(rel, ["k"])
      let issues = @substrait.validate_plan(p).diagnostics
      assert_eq(issues.map(fn(d) { d.code }), [expected])
      let rows = Some(@substrait.eval_plan(p, @substrait.Database::new())) catch {
        _ => None
      }
      assert_true(rows is None)
    }
  }
  let null_bound = Some(@substrait.lit_null(@substrait.t_i64()))
  let p = b.build(
    @substrait.Fetch({
      input,
      common,
      offset_expr: null_bound,
      count_expr: null_bound,
    }),
    ["k"],
  )
  assert_true(@substrait.validate_plan(p).is_ok())
  assert_eq(
    @substrait.eval_plan(p, @substrait.Database::new()).rows.length(),
    3,
  )
}
