///|
test "stable lexicographic ordering keeps ties across a TopN boundary" {
  let s = @substrait.NamedStruct::new(["a", "b", "id"], [
    @substrait.t_i64(nullability=Nullable),
    @substrait.t_i64(),
    @substrait.t_i64(),
  ])
  let null_key = @substrait.lit_null(@substrait.t_i64())
  let one = @substrait.lit_i64(1L)
  let two = @substrait.lit_i64(2L)
  let data = @substrait.rel_virtual(s, [
    [one, one, one],
    [one, two, two],
    [null_key, one, @substrait.lit_i64(3L)],
    [one, two, @substrait.lit_i64(4L)],
    [two, two, @substrait.lit_i64(5L)],
  ])
  let sorts : Array[@substrait.SortField] = [
    { expr: @substrait.col(0), direction: AscNullsFirst, },
    { expr: @substrait.col(1), direction: DescNullsLast, },
  ]
  let b = @substrait.PlanBuilder::new()
  let db = @substrait.Database::new()
  let full = b.build(@substrait.rel_sort(data, sorts), ["a", "b", "id"])
  assert_eq(@substrait.eval_plan(full, db).rows.map(fn(row) { row[2] }), [
    VInt(3L),
    VInt(2L),
    VInt(4L),
    VInt(1L),
    VInt(5L),
  ])
  let page = b.build(
    @substrait.rel_top_n(
      data,
      sorts,
      offset=Some(1L),
      count=Some(1L),
      mode=WithTies,
    ),
    ["a", "b", "id"],
  )
  assert_eq(@substrait.eval_plan(page, db).rows.map(fn(row) { row[2] }), [
    VInt(2L),
    VInt(4L),
  ])
}

///|
test "even a single row must evaluate its sort keys" {
  let input = @substrait.rel_virtual(
    @substrait.NamedStruct::new(["k"], [@substrait.t_i64()]),
    [[@substrait.lit_i64(2L)]],
  )
  let sorted = @substrait.rel_sort(input, [
    { expr: @substrait.col(5), direction: AscNullsLast, },
  ])
  let plan = @substrait.PlanBuilder::new().build(sorted, ["k"])
  let result = Some(@substrait.eval_plan(plan, @substrait.Database::new())) catch {
    _ => None
  }
  assert_true(result is None)
}
