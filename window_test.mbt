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
