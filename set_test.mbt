///|
fn k_input(values : Array[Int64]) -> @substrait.Rel {
  @substrait.rel_virtual(
    @substrait.NamedStruct::new(["k"], [@substrait.t_i64()]),
    values.map(fn(n) { [@substrait.lit_i64(n)] }),
  )
}

///|
test "SetRel counts repeated rows across all secondary inputs" {
  let b = @substrait.PlanBuilder::new()
  let db = @substrait.Database::new()
  let primary = k_input([1L, 2L, 2L, 3L, 3L, 3L, 3L, 4L])
  let rhs = [k_input([1L, 2L, 3L, 3L, 5L]), k_input([2L, 3L, 3L, 4L])]
  let examples : Array[(@substrait.SetOp, Array[Int64])] = [
    (IntersectionPrimary, [1L, 2L, 3L, 4L]),
    (IntersectionMultiset, [2L, 3L]),
    (IntersectionMultisetAll, [2L, 3L, 3L]),
    (MinusMultiset, [1L, 4L]),
    (MinusPrimary, []),
    (MinusPrimaryAll, []),
  ]
  for (op, values) in examples {
    let p = b.build(@substrait.rel_set(op, [primary, rhs[0], rhs[1]]), ["k"])
    assert_eq(
      @substrait.eval_plan(p, db).rows,
      values.map(fn(n) { [@substrait.VInt(n)] }),
    )
  }
  let p = b.build(
    @substrait.rel_set(MinusPrimaryAll, [
      primary,
      k_input([1L, 2L, 3L, 4L]),
      k_input([3L]),
    ]),
    ["k"],
  )
  assert_eq(@substrait.eval_plan(p, db).rows, [
    [VInt(2L)],
    [VInt(3L)],
    [VInt(3L)],
  ])
}

///|
test "ALL counts typed nulls and missing keys without changing the source" {
  let schema = @substrait.NamedStruct::new(["k"], [
    @substrait.t_i64(nullability=Nullable),
  ])
  let n = @substrait.lit_null(@substrait.t_i64())
  let p = @substrait.rel_virtual(schema, [[n], [n], [n]])
  let q = @substrait.rel_virtual(schema, [[n], [n]])
  let empty = @substrait.rel_virtual(schema, [])
  let db = @substrait.Database::new()
  let b = @substrait.PlanBuilder::new()
  let inter = b.build(@substrait.rel_set(IntersectionMultisetAll, [p, q]), ["k"])
  assert_eq(@substrait.eval_plan(inter, db).rows, [[VNull], [VNull]])
  let diff = b.build(@substrait.rel_set(MinusPrimaryAll, [p, q, empty]), ["k"])
  assert_eq(@substrait.eval_plan(diff, db).rows, [[VNull]])
  let miss = b.build(
    @substrait.rel_set(IntersectionMultisetAll, [p, q, empty]),
    ["k"],
  )
  assert_eq(@substrait.eval_plan(miss, db).rows.length(), 0)
}
